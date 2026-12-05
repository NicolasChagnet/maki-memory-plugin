local client = require("maki_memory.client")
local config = require("maki_memory.config")
local scope = require("maki_memory.scope")
local util = require("maki_memory.util")

local M = {}

local running = {}
local pending = {}
local cooling = {}
local summaries = {}

local SIGNALS = {
  "prefer",
  "always",
  "never",
  "don't",
  "do not",
  "instead",
  "remember",
  "convention",
  "decision",
  "decided",
  "from now on",
  "we use",
  "we should",
  "let's",
  "avoid",
  "must",
  "required",
  "agreed",
  "rejected",
  "approved",
  "actually",
  "wrong",
  "correct",
  "project",
  "repo",
  "codebase",
  "our ",
  "i want",
  "i need",
  "make sure",
  "correct way",
}

local function has_signal(text)
  local lower = text:lower()
  for _, pattern in ipairs(SIGNALS) do
    if lower:find(pattern, 1, true) then
      return true
    end
  end
  return false
end

local function collapse(text)
  return (text:gsub("%s+", " "))
end

-- A compaction summary restates earlier turns. Learning must not treat it as
-- first-hand evidence, or the store feeds the summary back into itself.
function M.note_summary(session_id, summary)
  if not session_id or type(summary) ~= "string" then
    return
  end
  local text = collapse(util.trim(summary))
  if #text < 120 then
    return
  end
  summaries[session_id] = text
end

local function is_summary(text, session_id)
  local summary = summaries[session_id]
  if not summary then
    return false
  end
  local collapsed = collapse(text)
  if #collapsed < 120 then
    return false
  end
  return collapsed == summary
    or summary:find(collapsed, 1, true) ~= nil
    or collapsed:find(summary, 1, true) ~= nil
end

local function message_text(message, session_id)
  if message.kind == "observation" or message.kind == "context_update" then
    return nil
  end
  if message.display_text == "" then
    return nil
  end
  local parts = {}
  for _, block in ipairs(message.content or {}) do
    if block.type == "text" and block.text and block.text ~= "" then
      parts[#parts + 1] = block.text
    end
  end
  local text = util.trim(table.concat(parts, "\n"))
  if text == "" or is_summary(text, session_id) then
    return nil
  end
  if #text > 2000 then
    text = text:sub(1, 2000) .. "..."
  end
  return text
end

function M.transcript(messages, from_index, to_index, session_id)
  local lines = {}
  local used = 0
  local last = from_index - 1
  for index = from_index, to_index do
    local message = messages[index]
    if message and (message.role == "user" or message.role == "assistant") then
      local text = message_text(message, session_id)
      if text then
        local label = message.role == "user" and "USER" or "ASSISTANT"
        local line = label .. ": " .. text
        if used + #line > config.opts.learning_max_chars then
          break
        end
        used = used + #line
        lines[#lines + 1] = line
      end
    end
    last = index
  end
  if #lines == 0 and from_index <= to_index then
    last = from_index
  end
  return table.concat(lines, "\n\n"), last
end

function M.snapshot(session_id)
  local messages = maki.session.messages({ session = session_id })
  if not messages then
    return nil
  end
  local window = "current"
  local windows = maki.session.windows({ session = session_id })
  if windows and windows[1] then
    window = tostring(windows[1].created_at or windows[1].id or "current")
  end
  return { window = window, messages = messages }
end

local function model_options(session_id, name, system)
  local options = {
    session = session_id,
    name = name,
    system = system,
  }
  if config.opts.learning_model then
    options.model_spec = config.opts.learning_model
  elseif config.opts.learning_model_tier then
    local ok, model = pcall(maki.model.tier, config.opts.learning_model_tier)
    if ok and type(model) == "table" and model.spec then
      options.model_spec = model.spec
    else
      maki.log.warn(
        "[maki-memory] could not resolve the "
          .. tostring(config.opts.learning_model_tier)
          .. " model tier; using the session default"
      )
    end
  end
  return options
end

local function fail(session_id, reason)
  maki.log.warn("[maki-memory] learning failed: " .. tostring(reason))
  cooling[session_id] = util.now() + config.opts.learning_cooldown_seconds
end

function M.run(session_id, reason, snapshot, force, runtime_session_id)
  if not session_id or session_id == "" then
    return
  end
  if not force and not config.opts.auto_learn then
    return
  end
  if not force and cooling[session_id] and util.now() < cooling[session_id] then
    return
  end

  local state, state_err = client.call("state")
  if not state then
    fail(session_id, "could not read learning state: " .. tostring(state_err))
    return
  end
  local session = (state.sessions or {})[session_id] or {}

  snapshot = snapshot or M.snapshot(session_id)
  if not snapshot then
    fail(session_id, "session transcript unavailable")
    return
  end

  local messages = snapshot.messages or {}
  local cursor = tonumber(session.cursor) or 0
  local window = session.window
  if window ~= nil and window ~= snapshot.window then
    cursor = 0
  end
  if #messages < cursor then
    cursor = 0
  end
  if #messages <= cursor then
    return
  end

  local from_cursor = cursor
  local start_index = cursor + 1
  local end_index = math.min(#messages, start_index + config.opts.learning_max_messages - 1)
  local transcript, last_index = M.transcript(messages, start_index, end_index, session_id)
  local cursor_after = math.max(cursor, last_index)

  if #transcript < 40 or not has_signal(transcript) then
    return
  end

  local ctx = scope.for_session(session_id)
  local prepared, prepare_err = client.call("prepare-learning", {
    session_id = session_id,
    window = snapshot.window,
    cursor = cursor_after,
    from_cursor = from_cursor,
    scope_id = ctx.scope_id,
    transcript = transcript,
  })
  if not prepared or not prepared.system or not prepared.prompt then
    fail(session_id, "could not prepare learning: " .. tostring(prepare_err))
    return
  end

  local runtime = runtime_session_id or session_id
  local options = model_options(runtime, "memory-learn", prepared.system)
  local learning_session, open_err = maki.agent.session(options)
  if not learning_session and options.model_spec then
    maki.log.warn(
      "[maki-memory] could not open a learning session with "
        .. tostring(options.model_spec)
        .. "; using the session default"
    )
    options.model_spec = nil
    learning_session, open_err = maki.agent.session(options)
  end
  if not learning_session then
    fail(session_id, "could not open learning session: " .. tostring(open_err))
    return
  end

  local reply, prompt_err = learning_session:prompt(prepared.prompt)
  learning_session:close()
  if prompt_err then
    fail(session_id, "learning prompt failed: " .. tostring(prompt_err))
    return
  end

  local text = reply and reply.text or ""
  local response, parse_err = util.extract_json(text)
  if not response then
    fail(session_id, "invalid learning response: " .. tostring(parse_err))
    return
  end
  if type(response.observations) ~= "table" then
    response.observations = {}
  end
  if type(response.operations) ~= "table" then
    response.operations = {}
  end

  local applied, apply_err = client.call("apply-learning", {
    session_id = session_id,
    window = snapshot.window,
    cursor = cursor_after,
    from_cursor = from_cursor,
    scope_id = ctx.scope_id,
    response = response,
  })
  if not applied then
    fail(session_id, "could not apply learning: " .. tostring(apply_err))
    return
  end
  cooling[session_id] = nil

  maki.log.info(
    string.format(
      "[maki-memory] learned %s reason=%s messages=%d..%d iteration=%d applied=%d errors=%d",
      session_id,
      tostring(reason),
      start_index,
      end_index,
      applied.iteration or 0,
      #(applied.applied or {}),
      #(applied.errors or {})
    )
  )
end

function M.schedule(session_id, reason, snapshot, force, runtime_session_id)
  if not session_id or session_id == "" then
    return
  end
  if not force and not config.opts.auto_learn then
    return
  end
  if running[session_id] then
    pending[session_id] = {
      reason = reason,
      snapshot = snapshot,
      force = force,
      runtime_session_id = runtime_session_id,
    }
    return
  end

  running[session_id] = true
  local started = pcall(function()
    maki.async.spawn(function()
      local args = {
        reason = reason,
        snapshot = snapshot,
        force = force,
        runtime_session_id = runtime_session_id,
      }
      while args do
        local ok, err =
          pcall(M.run, session_id, args.reason, args.snapshot, args.force, args.runtime_session_id)
        if not ok then
          maki.log.warn("[maki-memory] learning task failed: " .. tostring(err))
        end
        args = pending[session_id]
        pending[session_id] = nil
      end
      running[session_id] = nil
    end)
  end)
  if not started then
    running[session_id] = nil
    maki.log.warn("[maki-memory] could not start learning task")
  end
end

function M.force(session_id)
  M.schedule(session_id, "manual", nil, true)
end

return M
