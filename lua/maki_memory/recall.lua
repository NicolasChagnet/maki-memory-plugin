local client = require("maki_memory.client")
local config = require("maki_memory.config")
local scope = require("maki_memory.scope")
local util = require("maki_memory.util")

local M = {}

function M.recall(query, session_id, options)
  options = options or {}
  if not query or util.trim(query) == "" then
    return nil, {}
  end

  local ctx = scope.for_session(session_id)
  local result, err = client.call("recall", {
    query = query,
    session_id = session_id,
    scope_id = ctx.scope_id,
    limit = options.limit or config.opts.recall_limit,
    max_chars = options.max_chars or config.opts.recall_max_chars,
  })
  if not result then
    return nil, {}, err
  end

  return result.context, result.memories or {}, nil
end

return M
