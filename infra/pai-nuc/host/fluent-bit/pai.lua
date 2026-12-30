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
}

-- Where a value starting at `from` ends. Quoted values run to the closing quote.
local function value_range(msg, from)
  local _, quote_end = msg:find("^\\*[\"']", from)
  if not quote_end then
    local _, stop = msg:find("^%S+", from)
    return from, stop
  end
  local quote, search = msg:sub(from, quote_end), quote_end + 1
  while true do
    local close = msg:find(quote, search, true)
    if not close then return quote_end + 1, #msg end
    if msg:sub(close - 1, close - 1) ~= "\\" then return quote_end + 1, close - 1 end
    search = close + 1
  end
end

-- Masks `name=value`, `name: value` and `--name value` for names containing `word`.
local function mask_word(msg, word)
  local lower, out, pos = msg:lower(), {}, 1
  while true do
    local s, e = lower:find(word, pos, true)
    if not s then break end
    local _, name_end = lower:find("^[%w_%-]*", e + 1)
    local _, sep = lower:find("^\\*[\"']?%s*[=:]+%s*", name_end + 1)
    if not sep and lower:sub(pos, s - 1):match("[%w_%-]*$"):sub(1, 1) == "-" then
      _, sep = lower:find("^%s+", name_end + 1)
    end
    local from, to
    if sep then from, to = value_range(msg, sep + 1) end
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
  local lower = msg:lower()
  for _, word in ipairs(SECRET_WORDS) do
    if lower:find(word, 1, true) then msg = mask_word(msg, word) end
  end
  msg = msg:gsub("(://[^%s/:@]*:)[^%s/]+@", "%1" .. MASK .. "@")
  msg = msg:gsub("([Bb][Ee][Aa][Rr][Ee][Rr]%s+)%S+", "%1" .. MASK)
  -- The rest of the line goes too: credential schemes vary too much to parse.
  msg = msg:gsub("([Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn]\\*[\"']?%s*[=:]%s*)[^\r\n]+", "%1" .. MASK)
  return msg
end

-- Byte budget. The refill rates add up to about 72 GB per 31 days, under New
-- Relic's 100 GB free tier. Separate budgets stop one noisy source crowding out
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
  local facility = tostring(record.syslog_facility)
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
  for _, k in ipairs(KEEP) do out[k] = record[k] end
  out.level = LEVELS[tostring(record.priority)]
  if type(out.message) == "string" then out.message = mask(out.message) end

  local source, now = source_of(record), os.time()
  local budget = BUDGETS[source]
  if admit(budget, #tostring(out.message or "") + OVERHEAD, now) then return 2, ts, out end

  budget.dropped = (budget.dropped or 0) + 1
  if now - (budget.noticed or 0) < NOTICE_INTERVAL then return -1, ts, record end
  budget.noticed = now
  return 2, ts, {
    logtype = "journald", level = "warning", hostname = record.hostname,
    syslog_identifier = "log-budget",
    message = "Log budget reached: " .. budget.dropped .. " " .. source
      .. " lines dropped since Fluent Bit started",
  }
end
