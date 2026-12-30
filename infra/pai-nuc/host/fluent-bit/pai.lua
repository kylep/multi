-- Keep useful journal fields, map priority to level, mask credential values.
local LEVELS = { ["0"]="emergency", ["1"]="alert", ["2"]="critical", ["3"]="error",
                 ["4"]="warning", ["5"]="notice", ["6"]="info", ["7"]="debug" }
local KEEP = { "message", "hostname", "systemd_unit", "syslog_identifier", "transport", "pid" }

local function ci(word)
  return (word:gsub("%a", function(c) return "[" .. c:upper() .. c:lower() .. "]" end))
end

local PATTERNS = {}
for _, w in ipairs({ "password", "passwd", "token", "secret", "api_key", "api%-key", "apikey" }) do
  PATTERNS[#PATTERNS + 1] = "(" .. ci(w) .. "[\"']?[=:]%s*[\"']?)[^%s&\"',]+"
end
PATTERNS[#PATTERNS + 1] = "(" .. ci("bearer") .. "%s+)%S+"
PATTERNS[#PATTERNS + 1] = "(" .. ci("authorization") .. "[\"']?:%s*)[^\r\n]+"

function shape(tag, ts, record)
  local out = { logtype = "journald" }
  for _, k in ipairs(KEEP) do out[k] = record[k] end
  out.level = LEVELS[tostring(record.priority)]
  if type(out.message) == "string" then
    for _, p in ipairs(PATTERNS) do
      out.message = out.message:gsub(p, "%1<redacted>")
    end
  end
  return 2, ts, out
end
