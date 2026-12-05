local client = require("maki_memory.client")
local commands = require("maki_memory.commands")
local config = require("maki_memory.config")
local learn = require("maki_memory.learn")
local recall = require("maki_memory.recall")
local tool = require("maki_memory.tool")
local workflow = require("maki_memory.workflow")

local M = {}

local function session_id(ctx)
  if ctx and ctx.session_id then
    local ok, value = pcall(function()
      return ctx:session_id()
    end)
    if ok and value then
      return value
    end
  end
  local ok, value = pcall(maki.session.current)
  if ok then
    return value
  end
  return nil
end

local function copy_message(message)
  local out = {}
  for key, value in pairs(message) do
    out[key] = value
  end
  return out
end

local function register_recall_hook()
  maki.api.set_slot("agent.user_message", function(prev, message, ctx)
    if not config.opts.auto_recall or type(message) ~= "table" then
      return prev(message, ctx)
    end
    if message.source == "plugin" then
      return prev(message, ctx)
    end

    local text = tostring(message.text or "")
    if #text < 3 or text:find("[Retrieved memory", 1, true) then
      return prev(message, ctx)
    end

    local sid = session_id(ctx)
    local ok, context = pcall(recall.recall, text, sid, nil)
    if not ok or not context then
      return prev(message, ctx)
    end

    local rewritten = copy_message(message)
    rewritten.text = text .. "\n\n" .. context
    return prev(rewritten, ctx)
  end)
end

local function register_learning_hooks()
  maki.api.set_slot("agent.stop", function(prev, stop, ctx)
    local result = prev(stop, ctx)
    local ok = pcall(function()
      if result and result.continue then
        return
      end
      learn.schedule(session_id(ctx), "stop")
    end)
    if not ok then
      maki.log.warn("[maki-memory] stop hook failed")
    end
    return result
  end)

  maki.api.set_slot("agent.compact.before", function(prev, request, ctx)
    local sid = session_id(ctx)
    local snapshot
    pcall(function()
      snapshot = learn.snapshot(sid)
    end)
    local result = prev(request, ctx)
    local ok = pcall(function()
      if result and result.skip then
        return
      end
      learn.schedule(sid, "compact", snapshot)
    end)
    if not ok then
      maki.log.warn("[maki-memory] compact hook failed")
    end
    return result
  end)
end

local function register_events()
  maki.api.create_autocmd("TurnStart", {
    callback = function(ev)
      workflow.reset(ev.data and ev.data.session_id)
    end,
  })

  maki.api.create_autocmd("ToolDone", {
    callback = function(ev)
      workflow.observe(ev.data)
    end,
  })

  maki.api.create_autocmd("CompactionDone", {
    callback = function(ev)
      if ev.data and ev.data.summary then
        pcall(learn.note_summary, ev.data.session_id, ev.data.summary)
      end
    end,
  })

  maki.api.create_autocmd("SessionFocusChanged", {
    callback = function(ev)
      workflow.reset(ev.data and ev.data.session_id)
      workflow.reset(ev.data and ev.data.previous_session_id)
    end,
  })
end

function M.setup(user)
  if M._started then
    return
  end
  config.setup(user)
  config.reset_paths()
  client.reset()

  local binary, binary_err = client.require_binary()
  if not binary then
    maki.log.error("[maki-memory] " .. tostring(binary_err))
    maki.notify("maki-memory: " .. tostring(binary_err), "error")
    return
  end
  local initialized, init_err = client.call("init")
  if not initialized then
    maki.log.error("[maki-memory] store unavailable: " .. tostring(init_err))
    maki.notify("maki-memory: store unavailable: " .. tostring(init_err), "error")
    return
  end

  tool.register()
  commands.register()
  register_recall_hook()
  register_learning_hooks()
  register_events()

  M._started = true
  maki.log.info("[maki-memory] ready at " .. config.paths().root .. " via " .. binary)
end

function M.recall(query, opts)
  opts = opts or {}
  local sid = opts.session_id or session_id()
  return recall.recall(query, sid, opts)
end

function M.remember(content, opts)
  opts = opts or {}
  local sid = opts.session_id or session_id()
  local context = {
    session_id = sid,
    scope_id = opts.scope_id,
  }
  if not context.scope_id and sid then
    context.scope_id = require("maki_memory.scope").for_session(sid).scope_id
  end
  local memory_type = opts.type or "fact"
  local memory_scope = opts.scope
  if not memory_scope then
    if memory_type == "convention" or memory_type == "decision" or memory_type == "workflow" then
      memory_scope = "project"
    elseif memory_type == "episode" then
      memory_scope = "session"
    else
      memory_scope = "user"
    end
  end

  local result, err = client.call("remember", {
    content = content,
    type = memory_type,
    scope = memory_scope,
    session_id = sid,
    scope_id = context.scope_id,
    confidence = opts.confidence,
    keywords = opts.keywords or {},
  })
  if not result then
    return nil, err
  end
  return result.memory, nil, result.duplicate
end

function M.client()
  return client
end

function M.config()
  return config
end

return M
