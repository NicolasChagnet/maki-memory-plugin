local client = require("maki_memory.client")
local config = require("maki_memory.config")
local learn = require("maki_memory.learn")
local recall = require("maki_memory.recall")
local util = require("maki_memory.util")
local workflow = require("maki_memory.workflow")

local M = {}

local HELP = [[
/memory                     list active memories
/memory list [status]       list memories by status
/memory search <text>       rank memories against text
/memory show <id>           show one memory
/memory forget <id>         archive one memory
/memory stats               counts and store location
/memory workflows           list workflows
/memory learn               force a learning cycle for this session
/memory dir                 print the store directory
/memory edit                open memories.jsonl in $EDITOR
/memory help                show this help
]]

local function split_lines(text)
  local out = {}
  for line in text:gmatch("[^\n]+") do
    out[#out + 1] = line
  end
  return out
end

local function show(title, lines)
  local ok, win = pcall(function()
    local buf = maki.ui.buf({ scratch = true })
    buf:lines(lines)
    local handle = maki.ui.open_win(buf, {
      title = title,
      width = "70%",
      height = "60%",
      footer = { { "q", "close" }, { "Esc", "close" } },
    })
    maki.keymap.set("n", "q", function()
      handle:close()
    end, { buffer = buf })
    maki.keymap.set({ "n", "i" }, "<Esc>", function()
      handle:close()
    end, { buffer = buf })
    return handle
  end)
  if not ok or not win then
    maki.notify(table.concat(lines, "\n"), "info", { title = title })
  end
end

local function memory_lines(memories)
  local lines = {}
  for _, memory in ipairs(memories) do
    lines[#lines + 1] = string.format(
      "%s  %-10s %-8s conf %.2f  str %.2f  %s",
      memory.id,
      memory.status or "active",
      memory.type or "fact",
      memory.confidence or 0,
      memory.strength or 0,
      memory.content
    )
  end
  return lines
end

local function hit_lines(hits)
  local lines = {}
  for _, hit in ipairs(hits) do
    lines[#lines + 1] = string.format(
      "%s  %-10s %-8s conf %.2f  str %.2f  score %.2f  %s",
      hit.id,
      hit.type or "fact",
      hit.scope or "user",
      hit.confidence or 0,
      hit.strength or 0,
      hit.score or 0,
      hit.content
    )
  end
  return lines
end

local function current_session()
  local ok, session_id = pcall(maki.session.current)
  if ok then
    return session_id
  end
  return nil
end

local function run(args)
  local sub = args[1] or "list"
  local rest = {}
  for index = 2, #args do
    rest[#rest + 1] = args[index]
  end

  if sub == "help" then
    show("Memory", split_lines(HELP))
    return
  end

  if sub == "dir" then
    maki.notify(config.paths().root, "info", { title = "memory" })
    return
  end

  if sub == "edit" then
    maki.ui.open_editor(config.paths().memories)
    return
  end

  if sub == "stats" then
    local stats, err = client.call("stats")
    if not stats then
      maki.notify(tostring(err), "error", { title = "memory" })
      return
    end
    local parts = {
      string.format("total %d", stats.memories or 0),
      string.format("iteration %d", stats.iterations or 0),
    }
    for status, count in pairs(stats.by_status or {}) do
      parts[#parts + 1] = string.format("%s %d", status, count)
    end
    maki.notify(table.concat(parts, "  "), "info", { title = "memory" })
    return
  end

  if sub == "learn" then
    local session_id = current_session()
    if not session_id then
      maki.notify("No live session to learn from.", "warn", { title = "memory" })
      return
    end
    learn.force(session_id)
    maki.notify(
      "Learning cycle started; this runs in the background.",
      "info",
      { title = "memory" }
    )
    return
  end

  if sub == "workflows" then
    local items, err = workflow.list()
    if not items then
      maki.notify(tostring(err), "error", { title = "memory" })
      return
    end
    local lines = {}
    for _, item in ipairs(items) do
      lines[#lines + 1] = string.format("%s  %s", item.name, item.description or "")
      lines[#lines + 1] = "  " .. tostring(item.path)
    end
    show("Workflows", #lines > 0 and lines or { "No workflows." })
    return
  end

  if sub == "forget" then
    local id = rest[1]
    if not id then
      maki.notify("Usage: /memory forget <id>", "warn", { title = "memory" })
      return
    end
    local memory, err = client.call("forget", { id = id })
    if not memory then
      maki.notify(tostring(err), "error", { title = "memory" })
      return
    end
    maki.notify("Archived " .. memory.id, "info", { title = "memory" })
    return
  end

  if sub == "show" then
    local id = rest[1]
    if not id then
      maki.notify("Usage: /memory show <id>", "warn", { title = "memory" })
      return
    end
    local memory, err = client.call("show", { id = id })
    if not memory then
      maki.notify(tostring(err), "error", { title = "memory" })
      return
    end
    local view = util.copy(memory)
    view.ok = nil
    view.protocol = nil
    show("Memory " .. id, split_lines(util.encode(view) or ""))
    return
  end

  if sub == "search" then
    local query = table.concat(rest, " ")
    if query == "" then
      maki.notify("Usage: /memory search <text>", "warn", { title = "memory" })
      return
    end
    local _, hits, err = recall.recall(query, current_session(), { limit = 30, max_chars = 0 })
    if err then
      maki.notify(tostring(err), "error", { title = "memory" })
      return
    end
    show("Memory search", #hits > 0 and hit_lines(hits) or { "No matches." })
    return
  end

  if sub ~= "list" then
    maki.notify(
      "Unknown /memory subcommand: " .. sub .. " (try /memory help)",
      "warn",
      { title = "memory" }
    )
    return
  end

  local result, err = client.call("memories", { status = rest[1], limit = 500 })
  if not result then
    maki.notify(tostring(err), "error", { title = "memory" })
    return
  end
  local memories = result.memories or {}
  show("Memories", #memories > 0 and memory_lines(memories) or { "No memories yet." })
end

function M.register()
  maki.api.register_command({
    name = "/memory",
    description = "Inspect, search, forget or learn durable memories.",
    nargs = "*",
    handler = function(opts)
      local ok, err = pcall(run, opts.fargs or {})
      if not ok then
        maki.notify(tostring(err), "error", { title = "memory" })
      end
    end,
  })
end

return M
