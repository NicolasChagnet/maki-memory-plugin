local config = require("maki_memory.config")
local util = require("maki_memory.util")

local M = {}

local cached_binary

local function executable(name)
  local ok, result = pcall(maki.fn.executable, name)
  return ok and result == 1
end

function M.binary()
  if cached_binary ~= nil then
    return cached_binary or nil
  end

  local candidates = {}
  if config.opts.binary and config.opts.binary ~= "" then
    candidates[#candidates + 1] =
      config.opts.binary:gsub("^~/", (maki.uv.os_homedir() or "~") .. "/")
  end
  local env_binary
  local ok = pcall(function()
    env_binary = maki.uv.os_getenv("MAKI_MEMORY_BIN")
  end)
  if ok and env_binary and env_binary ~= "" then
    candidates[#candidates + 1] = env_binary
  end
  candidates[#candidates + 1] = "maki-memory"

  for _, candidate in ipairs(candidates) do
    if executable(candidate) then
      cached_binary = candidate
      return candidate
    end
  end
  cached_binary = false
  return nil
end

function M.require_binary()
  local binary = M.binary()
  if not binary then
    return nil, "maki-memory not found; install it and put it on PATH, or set MAKI_MEMORY_BIN"
  end
  return binary
end

function M.reset()
  cached_binary = nil
end

function M.call(command, payload, timeout_ms)
  local binary, missing = M.require_binary()
  if not binary then
    return nil, missing
  end

  config.paths()
  maki.fs.mkdir(config.paths().tmp, { parents = true })
  local seconds, micros = maki.uv.gettimeofday()
  local request = string.format("%s/request-%d-%d.json", config.paths().tmp, seconds, micros)
  local encoded = util.encode(payload or {})
  if not encoded then
    return nil, "could not encode request"
  end
  local wrote, write_err = maki.fs.atomic_write(request, encoded)
  if not wrote then
    return nil, "could not write request: " .. tostring(write_err)
  end

  local job, start_err = maki.fn.jobstart({
    binary,
    "--dir",
    config.paths().root,
    command,
    "--input",
    request,
  }, {
    tail = 1024,
    stderr = false,
    scope = "plugin",
  })
  if not job then
    maki.fs.rm(request)
    return nil, "could not start " .. binary .. ": " .. tostring(start_err)
  end

  local result, wait_err = maki.fn.jobwait(job, timeout_ms or 25000)
  maki.fs.rm(request)
  if not result then
    maki.fn.jobstop(job)
    return nil, "maki-memory timed out: " .. tostring(wait_err)
  end
  if result.exit_code ~= 0 then
    return nil,
      string.format(
        "maki-memory exited %d: %s",
        result.exit_code or -1,
        tostring(result.stderr or "")
      )
  end

  local stdout = result.stdout
  if type(stdout) == "table" then
    stdout = table.concat(stdout, "\n")
  end
  local decoded, decode_err = util.decode(stdout or "")
  if type(decoded) ~= "table" then
    return nil, "invalid maki-memory response: " .. tostring(decode_err)
  end
  if decoded.ok == false then
    return nil, decoded.error or "maki-memory reported an error"
  end
  return decoded
end

return M
