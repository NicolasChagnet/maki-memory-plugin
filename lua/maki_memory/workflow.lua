local client = require("maki_memory.client")
local config = require("maki_memory.config")

local M = {}

local counters = {}

local CATEGORIES = {
  read = "read",
  grep = "read",
  glob = "read",
  list = "read",
  index = "read",
  edit = "edit",
  write = "edit",
  multiedit = "edit",
  bash = "exec",
  run = "exec",
  code_execution = "exec",
  websearch = "web",
  webfetch = "web",
  task = "delegate",
}

local function classify(tool)
  return CATEGORIES[tool] or "other"
end

local function dominant(counter)
  local best, best_count = "other", 0
  for category, count in pairs(counter.categories) do
    if count > best_count then
      best, best_count = category, count
    end
  end
  return best, best_count
end

local function match_workflow(workflows, counter)
  local category = dominant(counter)
  for _, workflow in ipairs(workflows) do
    if workflow.name == "repository-exploration" then
      if (counter.categories.read or 0) >= 6 and (counter.categories.edit or 0) <= 2 then
        return workflow
      end
    elseif workflow.name == "test-and-fix" then
      if (counter.categories.exec or 0) >= 3 and counter.test_commands >= 2 then
        return workflow
      end
    end
  end
  for _, workflow in ipairs(workflows) do
    for _, tag in ipairs(workflow.tags or {}) do
      if tag == category then
        return workflow
      end
    end
  end
  return nil
end

local function notify_suggestion(session_id, workflow, counter)
  local category = dominant(counter)
  local text = string.format(
    "[Workflow suggestion]\n\nYou have made %d consecutive tool calls (%s-heavy).\nAn existing workflow may make this faster.\n\nConsider using: %s\n%s",
    counter.total,
    category,
    workflow.name,
    workflow.description or ""
  )
  local ok, result, err = pcall(maki.session.notify, text, { session = session_id })
  if not ok or not result then
    maki.log.warn("[maki-memory] workflow notification failed: " .. tostring(ok and err or result))
    return false
  end
  return true
end

function M.check(session_id, counter)
  local result, err = client.call("workflows")
  if not result then
    maki.log.warn("[maki-memory] could not read workflows: " .. tostring(err))
    return
  end
  local workflow = match_workflow(result.workflows or {}, counter)
  if not workflow or counter.suggested == workflow.name then
    return
  end
  if notify_suggestion(session_id, workflow, counter) then
    counter.suggested = workflow.name
  end
end

function M.reset(session_id)
  if session_id then
    counters[session_id] = nil
  else
    counters = {}
  end
end

function M.observe(data)
  if not config.opts.workflow_suggest or not data or not data.session_id then
    return
  end

  local session_id = data.session_id
  local counter = counters[session_id]
  if not counter then
    counter = {
      count = 0,
      total = 0,
      categories = {},
      tools = {},
      test_commands = 0,
      checked = false,
      suggested = nil,
    }
    counters[session_id] = counter
  end

  counter.count = counter.count + 1
  counter.total = counter.total + 1
  local category = classify(data.tool)
  counter.categories[category] = (counter.categories[category] or 0) + 1
  counter.tools[data.tool] = (counter.tools[data.tool] or 0) + 1

  if data.tool == "bash" and type(data.input) == "table" then
    local command = tostring(data.input.command or ""):lower()
    if
      command:find("test", 1, true)
      or command:find("build", 1, true)
      or command:find("lint", 1, true)
    then
      counter.test_commands = counter.test_commands + 1
    end
  end

  if counter.checked or counter.count < config.opts.workflow_threshold then
    return
  end
  counter.checked = true
  counter.count = 0

  local ok = pcall(function()
    maki.async.spawn(function()
      local check_ok, check_err = pcall(M.check, session_id, counter)
      if not check_ok then
        maki.log.warn("[maki-memory] workflow check failed: " .. tostring(check_err))
      end
    end)
  end)
  if not ok then
    maki.log.warn("[maki-memory] could not start workflow check")
  end
end

function M.list()
  local result, err = client.call("workflows")
  if not result then
    return nil, err
  end
  local workflows = result.workflows or {}
  table.sort(workflows, function(left, right)
    return left.name < right.name
  end)
  return workflows
end

return M
