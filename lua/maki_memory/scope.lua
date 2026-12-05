local M = {}

local MARKERS = {
  ".git",
  ".maki",
  "Cargo.toml",
  "package.json",
  "go.mod",
  "pyproject.toml",
  "pnpm-workspace.yaml",
  "Makefile",
}

function M.for_session(session_id)
  local snapshot
  if session_id then
    local ok, value = pcall(maki.session.read, { session = session_id })
    if ok then
      snapshot = value
    end
  end

  local cwd = snapshot and snapshot.cwd
  if not cwd or cwd == "" then
    cwd = maki.uv.cwd()
  end

  local root
  if cwd then
    local ok, value = pcall(maki.fs.root, cwd, MARKERS)
    if ok then
      root = value
    end
  end

  return {
    session_id = session_id,
    cwd = cwd,
    scope_id = root or cwd,
  }
end

return M
