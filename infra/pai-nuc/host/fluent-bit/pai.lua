-- Shapes journal and pod records for New Relic: keep useful fields, work out a
-- level, mask credentials (best effort), withhold private text, and enforce a
-- byte budget. Everything sent is readable by the persona agents.
local LEVELS = { ["0"]="emergency", ["1"]="alert", ["2"]="critical", ["3"]="error",
                 ["4"]="warning", ["5"]="notice", ["6"]="info", ["7"]="debug" }
local KEEP = { "message", "hostname", "systemd_unit", "syslog_identifier", "transport", "pid" }

local MASK = "<redacted>"
local SECRET_WORDS = {
  "password", "passwd", "passphrase", "token", "secret", "psk",
  "api_key", "api-key", "apikey", "access_key", "access-key",
  "license_key", "license-key", "private_key", "private-key",
  "_pwd", "_pass", "-pass",
}
local SCHEMES = { bearer = true, basic = true, digest = true, token = true }

-- Content range of the quoted string whose (possibly escaped) quote is at `from`.
local function quoted_range(msg, from)
  local _, open_end = msg:find("^\\*[\"']", from)
  if not open_end then return nil end
  -- Absurdly deep escaping: hide the rest instead of searching for its match.
  if open_end - from > 8 then return open_end + 1, #msg end
  local quote, search = msg:sub(from, open_end), open_end + 1
  while true do
    local close = msg:find(quote, search, true)
    if not close then return open_end + 1, #msg end
    if msg:sub(close - 1, close - 1) ~= "\\" then return open_end + 1, close - 1 end
    search = close + 1
  end
end

-- Range of the value starting at `from`. An unquoted value runs to whitespace,
-- or to the next JSON delimiter if its name was quoted. Quoted parts inside it
-- are skipped whole, so masking one value never cuts another in half.
local function value_range(msg, from, json)
  local first, last = quoted_range(msg, from)
  if first then return first, last end
  if msg:find("^[%[{]", from) then return from, #msg end -- a list or object: hide it all
  local i = from
  local scheme, rest = msg:match("^(%a+)%s+()", from)
  if scheme and SCHEMES[scheme:lower()] then i = rest end
  local stops = json and "[%s,}%]\"']" or "[%s\"']"
  local start = i
  while i <= #msg do
    local stop = msg:find(stops, i)
    if not stop then break end
    if not msg:find("^[\"']", stop) then return from, stop - 1 end
    local quote = stop
    while quote > start and msg:sub(quote - 1, quote - 1) == "\\" do quote = quote - 1 end
    if quote == start or msg:find("^[=:]", quote - 1) then
      local _, inner_end = quoted_range(msg, quote)
      i = inner_end + 1 + (stop - quote + 1)
    else
      i = stop + 1
    end
  end
  return from, #msg
end

-- Masks `name=value`, `name: value` and `--name value` for names containing `word`.
local function mask_word(msg, word)
  local lower, out, pos = msg:lower(), {}, 1
  while true do
    local s, e = lower:find(word, pos, true)
    if not s then break end
    local name_start = s
    while name_start > pos and lower:find("^[%w_%-]", name_start - 1) do name_start = name_start - 1 end
    local _, name_end = lower:find("^[%w_%-]*", e + 1)
    local _, sep = lower:find("^\\*[\"']?%s*[=:]+>?%s*", name_end + 1)
    if sep and word == "passwd" and lower:sub(math.max(1, name_start - 20), name_start - 1):find("pam_%w+%($") then
      sep = nil -- "pam_unix(passwd:chauthtok)" names a service, not a password
    elseif not sep and lower:sub(name_start, name_start) == "-" then
      _, sep = lower:find("^%s+", name_end + 1)
    end
    local from, to
    if sep then
      from, to = value_range(msg, sep + 1, lower:sub(name_end + 1, sep):find("[\"']"))
    end
    if to and to >= from then
      out[#out + 1] = msg:sub(pos, from - 1) .. MASK
      pos = to + 1
    else
      out[#out + 1] = msg:sub(pos, name_end)
      pos = name_end + 1
    end
  end
  out[#out + 1] = msg:sub(pos)
  return table.concat(out)
end

local function mask(msg)
  -- The rest of the line goes too: credential schemes vary too much to parse.
  msg = msg:gsub("([Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn]\\*[\"']?%s*[=:]%s*)[^\r\n]+", "%1" .. MASK)
  msg = msg:gsub("([Bb][Ee][Aa][Rr][Ee][Rr]%s+\\*[\"'])[^\"'\\]+", "%1" .. MASK)
  msg = msg:gsub("([Bb][Ee][Aa][Rr][Ee][Rr]%s+)[^%s\"'\\]+", "%1" .. MASK)
  local lower = msg:lower()
  for _, word in ipairs(SECRET_WORDS) do
    if lower:find(word, 1, true) then msg = mask_word(msg, word) end
  end
  -- Last, so that it can't swallow a name the loop above needs to see.
  msg = msg:gsub("://[^%s/\"]+@", "://" .. MASK .. "@")
  return msg
end

-- Fluent Bit delivers a field that a journal entry repeats as an array.
local function flat(value)
  if type(value) ~= "table" then return value end
  local parts = {}
  for i, v in ipairs(value) do parts[i] = tostring(v) end
  return table.concat(parts, " ")
end

-- Byte budget. The refill rates add up to about 78 GB per 31 days, under New
-- Relic's 100 GB free tier. A restart refills the bursts. Separate budgets stop one noisy source crowding out
-- auth or kernel logs. OVERHEAD is the metadata billed per line (~225 measured).
local OVERHEAD = 300
local BURST = 50e6
local BUDGETS = {
  auth   = { rate = 5000 },
  kernel = { rate = 10000 },
  other  = { rate = 8000 },
  pods   = { rate = 6000 },
}
local NOTICE_INTERVAL = 60

local function source_of(record)
  if record.transport == "kernel" then return "kernel" end
  local facility = tostring(flat(record.syslog_facility))
  if facility == "4" or facility == "10" then return "auth" end
  return "other"
end

local function admit(budget, bytes, now)
  local earned = math.max(0, now - (budget.at or now)) * budget.rate
  budget.tokens = math.min(BURST, (budget.tokens or BURST) + earned)
  budget.at = now
  if budget.tokens < bytes then return false end
  budget.tokens = budget.tokens - bytes
  return true
end

-- Returns the filter result for a finished record: the record, a notice that
-- lines are being dropped, or nothing.
local function send(ts, out, source)
  local now, budget = os.time(), BUDGETS[source]
  if admit(budget, #tostring(out.message or "") + OVERHEAD, now) then return 2, ts, out end
  budget.dropped = (budget.dropped or 0) + 1
  if now - (budget.noticed or 0) < NOTICE_INTERVAL then return -1, ts, out end
  budget.noticed = now
  return 2, ts, {
    logtype = out.logtype, level = "warning", hostname = out.hostname,
    syslog_identifier = "log-budget",
    message = "Log budget reached: " .. budget.dropped .. " " .. source
      .. " lines dropped since Fluent Bit started",
  }
end

-- Noise --------------------------------------------------------------------------
-- Routine lines that are never sent. A rule matches plain text, and only applies
-- to lines that aren't warnings or errors unless it says `any = true`. Prefer to
-- quiet a program at its source; these are for ones we can't configure.

local JOURNAL_NOISE = {
  kernel = {
    { "change_profile unprivileged unconfined converted to stacking", any = true },
    { "kauditd_printk_skb:", any = true },
    { "entered disabled state", any = true }, { "entered blocking state", any = true },
    { "entered forwarding state", any = true }, { "entered allmulticast mode", any = true },
    { "entered promiscuous mode", any = true }, { "left allmulticast mode", any = true },
    { "left promiscuous mode", any = true }, { "renamed from tmp", any = true },
  },
  systemd = {
    { "cri-containerd-" }, { "containerd.runtime.v2.task" }, { "io.containerd.grpc" },
    { "Deactivated successfully." }, { "kubepods-" }, { "libcontainer container" },
  },
  ["systemd-networkd"] = { { "veth" } },
  networkctl = { { "veth", any = true } },
  k3s = { { "\"RemoveContainer\"" }, { "\"SyncLoop" }, { "MountVolume" }, { "UnmountVolume" }, { "reconciler_common" } },
}
local POD_NOISE = {
  ["spiffe-csi-driver"] = { { "Volume is healthy" }, { "Volume published" }, { "Volume unpublished" } },
  ["node-driver-registrar"] = { { "Received GetInfo call" } },
  ["spire-controller-manager"] = { { "Updated status" }, { "Created entry" }, { "Deleted entry" } },
  ["spire-agent"] = { { "X509-SVID" } },
  ollama = { { "HEAD     \"/\"" }, { "\"/api/tags\"" } },
  postgres = { { "checkpoint " } }, postgresql = { { "checkpoint " } },
  kafka = { { "[GroupCoordinator" }, { "[LogLoader" }, { "ProducerStateManager" }, { "SnapshotFile" }, { "LocalLog" } },
}
local SERIOUS = { warning = true, error = true, critical = true, alert = true, emergency = true }

local function is_noise(rules, msg, level)
  for _, rule in ipairs(rules or {}) do
    if (rule.any or not SERIOUS[level or ""]) and msg:find(rule[1], 1, true) then return true end
  end
  return false
end

function shape(tag, ts, record)
  local out = { logtype = "journald" }
  for _, k in ipairs(KEEP) do out[k] = flat(record[k]) end
  out.level = LEVELS[tostring(flat(record.priority))]
  if type(out.message) == "string" then
    local source = out.transport == "kernel" and "kernel" or out.syslog_identifier
    if is_noise(JOURNAL_NOISE[source], out.message, out.level) then return -1, ts, record end
    out.message = mask(out.message)
  end
  return send(ts, out, source_of(record))
end

-- Pods ------------------------------------------------------------------------

local LEVEL_WORDS = {
  fatal = "critical", panic = "critical", critical = "critical",
  error = "error", err = "error", traceback = "error",
  warning = "warning", warn = "warning", wrn = "warning", notice = "notice",
  info = "info", inf = "info", log = "info", statement = "info", detail = "info",
  debug = "debug", dbg = "debug",
}
local KLOG = { I = "info", W = "warning", E = "error", F = "critical" }

local function level_of(msg)
  local klog = msg:match("^([IWEF])%d%d%d%d ")
  if klog then return KLOG[klog] end
  -- Only the start of the line, and only words written the way levels are.
  local head = msg:sub(1, 100)
  local named = head:match("level=\\?\"?(%a+)") or head:match("\"level\":%s*\"(%a+)")
    or head:match("%[(%l+)%]") or head:match("^(Traceback)") or head:match("spiffe/(%l+):")
  if named and LEVEL_WORDS[named:lower()] then return LEVEL_WORDS[named:lower()] end
  for word in head:gmatch("%f[%w](%u%u%u+)%f[^%w]") do
    if LEVEL_WORDS[word:lower()] then return LEVEL_WORDS[word:lower()] end
  end
end

-- The controller behind a pod: drops generated suffixes so restarts group together.
local function workload_of(pod)
  if pod:find("^run%-%x+") then return "run" end
  return pod:match("^(.+)%-%x+%-%w%w%w%w%w$") or pod:match("^(.+)%-%d%d%d%d%d%d%d%d%-%w%w%w%w%w$")
    or pod:match("^(.+)%-%w%w%w%w%w$") or pod:match("^(.+)%-%d+$") or pod
end

-- Text that is private rather than secret. Containers listed here send only what
-- the function returns.
local PRIVATE = {
  -- Runner output can quote prompts and replies.
  runner = function(msg) return "(runner output withheld, " .. #msg .. " bytes)" end,
  -- A failed tool's output can quote what the agent asked for.
  ["tool-executor"] = function(msg) return (msg:gsub("(tool [%w_-]+ exited [%w-]+):.*", "%1: <withheld>")) end,
  -- Error details quote row values.
  postgresql = function(msg) return (msg:gsub("(DETAIL:).*", "%1 <withheld>")) end,
  postgres = function(msg) return (msg:gsub("(DETAIL:).*", "%1 <withheld>")) end,
}

function shape_pod(tag, ts, record)
  local pod, namespace, container = tag:match("containers%.([^_]+)_([^_]+)_(.+)%-%x+%.log$")
  local out = {
    logtype = "pod", hostname = "pai", cluster_name = "pai",
    namespace_name = namespace, pod_name = pod, container_name = container,
    workload = pod and workload_of(pod), stream = record.stream,
  }
  out.run_id = pod and pod:match("^run%-(%x+)%-")
  local msg = tostring(flat(record.log) or ""):gsub("\27%[[%d;]*m", ""):gsub("%s+$", "")
  if msg == "" then return -1, ts, record end
  out.level = level_of(msg)
  -- Without a source we can't tell which privacy rules apply, so send none of it.
  if not namespace then
    out.message = "(text withheld: could not identify the pod)"
    return send(ts, out, "pods")
  end

  if is_noise(POD_NOISE[container], msg, out.level) then return -1, ts, record end

  local private = PRIVATE[container]
  if private then msg = private(msg) end
  -- DNS names here would reveal what the family looks up.
  if namespace == "parental-controls" then msg = msg:gsub("[%w_%-]+%.[%w_%.%-]*%a[%w_%.%-]*", "<domain>") end
  -- Query strings carry search text.
  msg = msg:gsub("(/[^%s\"'?]*)%?[^%s\"']+", "%1?<query>")
  msg = msg:gsub("[%w%.%+_%-]+@[%w%-]+%.[%w%.%-]*%a", "<email>")
  out.message = mask(msg)

  local method, path, status = out.message:match("\"(%u+) ([^%s\"]+) HTTP/[%d%.]+\"? \"?(%d%d%d)")
  if not method then
    method, path, status = out.message:match("Request: (%u+) ([^%s\"]+) \"HTTP/[%d%.]+ (%d%d%d)")
  end
  if not method then -- ollama
    status, method, path = out.message:match("^%[GIN%].-|%s*(%d%d%d) |.-|.-|%s*(%u+)%s+\"([^\"]+)")
  end
  if method then
    out.http_method, out.http_status = method, tonumber(status)
    -- Successful health checks, from any program.
    if out.http_status < 400 and path:find("^/healthz") then return -1, ts, record end
    out.http_path = path:gsub("%?.*", ""):gsub("/%x%x%x%x%x%x%x%x%x%x%x%x+", "/:id"):gsub("/%d+%f[/%z]", "/:n")
    if out.http_status >= 500 then out.level = "error" else out.level = out.level or "info" end
  end
  return send(ts, out, "pods")
end
