local util = require("maki_memory.util")

local M = {}

-- learning_model: exact model spec for background learning.
-- Leave nil to resolve maki.model.tier(learning_model_tier), which defaults to "weak".
-- Override at runtime with MAKI_MEMORY_LEARNING_MODEL.
local defaults = {
  data_dir = nil,
  auto_recall = true,
  auto_learn = false,
  workflow_suggest = true,
  binary = nil,
  recall_limit = 8,
  recall_max_chars = 2200,
  learning_model = nil,
  learning_model_tier = "weak",
  learning_max_messages = 60,
  learning_max_chars = 16000,
  learning_cooldown_seconds = 60,
  workflow_threshold = 10,
}

M.opts = util.copy(defaults)

local paths

local function expand_home(value)
  if util.starts_with(value, "~/") then
    local home = maki.uv.os_homedir()
    if not home then
      return value
    end
    return home .. value:sub(2)
  end
  return value
end

local function getenv(name)
  local ok, value = pcall(maki.uv.os_getenv, name)
  if ok then
    return value
  end
  return nil
end

local function config_file()
  local override = getenv("MAKI_MEMORY_CONFIG")
  if override and override ~= "" then
    return expand_home(override)
  end
  local xdg = getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then
    return xdg .. "/maki-memory/config.json"
  end
  local home = maki.uv.os_homedir()
  if not home then
    return nil
  end
  return home .. "/.config/maki-memory/config.json"
end

local function read_file_config()
  local path = config_file()
  if not path then
    return nil
  end
  local text = maki.fs.read(path)
  if not text then
    return nil
  end
  local decoded = util.decode(text)
  if type(decoded) ~= "table" then
    maki.log.warn("[maki-memory] ignoring invalid config at " .. path)
    return nil
  end
  return decoded
end

function M.setup(user)
  local file = read_file_config()
  M.opts = util.merge(defaults, file or {})
  M.opts = util.merge(M.opts, user or {})
  local learning_model = getenv("MAKI_MEMORY_LEARNING_MODEL")
  if learning_model and learning_model ~= "" then
    M.opts.learning_model = learning_model
  end
  if M.opts.data_dir then
    M.opts.data_dir = expand_home(M.opts.data_dir)
  end
  paths = nil
end

function M.data_dir()
  if M.opts.data_dir then
    return expand_home(M.opts.data_dir)
  end

  local override = getenv("MAKI_MEMORY_DIR")
  if override and override ~= "" then
    return expand_home(override)
  end

  local xdg = getenv("XDG_DATA_HOME")
  if xdg and xdg ~= "" then
    return xdg .. "/maki-memory"
  end

  local home = maki.uv.os_homedir()
  if not home then
    return "/tmp/maki-memory"
  end
  return home .. "/.local/share/maki-memory"
end

function M.paths()
  if paths then
    return paths
  end

  local root = M.data_dir()
  paths = {
    root = root,
    state = root .. "/state.json",
    memories = root .. "/memories.jsonl",
    observations = root .. "/observations.jsonl",
    journal = root .. "/journal.jsonl",
    sessions = root .. "/sessions",
    workflows = root .. "/workflows",
    workflow_index = root .. "/workflows/index.jsonl",
    tmp = root .. "/tmp",
  }
  return paths
end

function M.reset_paths()
  paths = nil
end

return M
