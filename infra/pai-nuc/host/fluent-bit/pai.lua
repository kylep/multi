-- Shapes journal records for New Relic: keep useful fields, map priority to a
-- level, mask credentials (best effort), and enforce a byte budget.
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

-- Byte budget. The refill rates add up to about 72 GB per 31 days, under New
-- Relic's 100 GB free tier. A restart refills the bursts. Separate budgets stop one noisy source crowding out
-- auth or kernel logs. OVERHEAD is the metadata billed per line (~225 measured).
local OVERHEAD = 300
local BURST = 50e6
local BUDGETS = {
  auth   = { rate = 5000 },
  kernel = { rate = 10000 },
  other  = { rate = 12000 },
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

function shape(tag, ts, record)
  local out = { logtype = "journald" }
  for _, k in ipairs(KEEP) do out[k] = flat(record[k]) end
  out.level = LEVELS[tostring(flat(record.priority))]
  if type(out.message) == "string" then out.message = mask(out.message) end

  local source, now = source_of(record), os.time()
  local budget = BUDGETS[source]
  if admit(budget, #tostring(out.message or "") + OVERHEAD, now) then return 2, ts, out end

  budget.dropped = (budget.dropped or 0) + 1
  if now - (budget.noticed or 0) < NOTICE_INTERVAL then return -1, ts, record end
  budget.noticed = now
  return 2, ts, {
    logtype = "journald", level = "warning", hostname = out.hostname,
    syslog_identifier = "log-budget",
    message = "Log budget reached: " .. budget.dropped .. " " .. source
      .. " lines dropped since Fluent Bit started",
  }
end
