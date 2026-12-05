local M = {}

function M.now()
  local seconds = maki.uv.gettimeofday()
  return seconds
end

function M.trim(value)
  return (tostring(value):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.copy(value)
  return maki.deepcopy(value)
end

function M.merge(base, override)
  local result = M.copy(base)
  for key, value in pairs(override or {}) do
    if type(value) == "table" and type(result[key]) == "table" and not value[1] then
      result[key] = M.merge(result[key], value)
    else
      result[key] = value
    end
  end
  return result
end

function M.decode(text)
  return maki.json.decode(text, { luanil = { object = true, array = true } })
end

function M.encode(value)
  return maki.json.encode(value)
end

function M.extract_json(text)
  local value = tostring(text or "")
  value = value:gsub("```json", ""):gsub("```", "")
  local first = value:find("{", 1, true)
  local last
  local position = 1
  while true do
    local found = value:find("}", position, true)
    if not found then
      break
    end
    last = found
    position = found + 1
  end
  if not first or not last or last <= first then
    return nil, "no JSON object found"
  end
  local decoded, err = M.decode(value:sub(first, last))
  if not decoded then
    return nil, err
  end
  return decoded
end

function M.starts_with(value, prefix)
  return value:sub(1, #prefix) == prefix
end

return M
