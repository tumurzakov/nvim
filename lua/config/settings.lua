-- Shared accessor for config.settings_local (git-ignored, may be absent).
-- Replaces the pcall(require)+type-check idiom that was copy-pasted per call site.
local M = {}

-- The settings_local table, or {} when the file is missing/broken.
function M.raw()
  local ok, sl = pcall(require, "config.settings_local")
  if ok and type(sl) == "table" then return sl end
  return {}
end

-- settings_local[key], or `default` when unset.
function M.get(key, default)
  local v = M.raw()[key]
  if v == nil then return default end
  return v
end

-- The remote to fetch/push against (settings_local.git_remote).
function M.remote()
  return M.get("git_remote", "origin")
end

-- The configured base branch. Callers pass their own default because sites
-- intentionally differ (e.g. MR review defaults to "develop", others to "main").
function M.base_branch(default)
  return M.get("git_base_branch", default or "main")
end

-- The configured agent CLI as argv + env, for a one-shot prompt piped on stdin
-- with the answer read from stdout. Shared by <C-k> (config.ask) and the gR
-- commit-message writer.
--
-- settings_local.agent = { cmd = { "codex", "exec", "-" }, env = { ... } } names
-- any such CLI outright; without it this is the claude CLI, tuned by
-- settings_local.diff_review (claude_command / model / env).
function M.ai_command()
  local agent = M.get("agent")
  if type(agent) == "table" and type(agent.cmd) == "table" and agent.cmd[1] then
    local cmd = vim.deepcopy(agent.cmd)
    local exe = vim.fn.exepath(vim.fn.expand(cmd[1]))
    if exe ~= "" then cmd[1] = exe end
    return cmd, vim.tbl_extend("force", { CLAUDECODE = "" }, agent.env or {})
  end
  local dr = M.get("diff_review")
  dr = type(dr) == "table" and dr or {}
  local cmd = { dr.claude_command or vim.fn.exepath("claude"), "-p", "--no-session-persistence" }
  if dr.model then vim.list_extend(cmd, { "--model", dr.model }) end
  return cmd, vim.tbl_extend("force", { CLAUDECODE = "" }, dr.env or {})
end

return M
