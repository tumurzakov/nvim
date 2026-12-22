-- Copy this file to lua/config/settings_local.lua (git-ignored)
-- and customize per machine.

local M = {}

-- The agent CLI behind <C-k> (ask about the selection) and the gR commit-message
-- writer: any one-shot command that takes the prompt on stdin and prints the
-- answer on stdout. Unset = the claude CLI (see M.diff_review below).
-- M.agent = {
--   cmd = { "codex", "exec", "-" },        -- or { "claude", "-p", "--model", "haiku" }, …
--   env = { ... },                          -- extra env for the command
-- }

-- Tuning for the default claude CLI agent, used when M.agent is unset.
-- M.diff_review = {
--   claude_command = "/usr/local/bin/claude",   -- defaults to `claude` on PATH
--   model          = "claude-haiku-4-5-20251001",
--   env            = { ... },                    -- extra env for the command
--
--   -- Switch to local Ollama:
--   -- claude_command = vim.fn.expand("~/.config/nvim/scripts/ollama-agent"),
--   -- env = { OLLAMA_MODEL = "qwen3-coder:30b" },
-- }
-- Any backend: write a script that reads stdin and streams to stdout;
-- point claude_command at it. The -p flag is passed and can be ignored.

-- Base branch used by nvim-tree `gR` (review vs base). Defaults to "main".
-- M.git_base_branch = "develop"

-- Git remote used for fetch/push in gR (P), ReviewMR, and the gB branch
-- switcher. Defaults to "origin".
-- M.git_remote = "origin"

-- How long a git command that talks to the remote may block the editor before
-- it is killed and the caller carries on without it (milliseconds). Opening gR
-- fetches the base branch first; this is what stops an unreachable remote (VPN
-- down) from hanging nvim. Raise it if a legitimate fetch is slower than this.
-- Defaults to 10000.
-- M.git_net_timeout_ms = 10000

-- Root of the per-ticket notes tree: where the Jira ticket mirror
-- (<tasks_dir>/<TICKET>/ticket.md) is written. Defaults to ~/sources/nbs-art/tasks.
-- M.tasks_dir = "~/sources/nbs-art/tasks"

-- Jira ticket integration for the review view. OFF by default — the whole
-- feature (gR sidebar ticket node + tasks/<TICKET>/ticket.md mirror, the gJ
-- hotkey, and the :ReviewMR GitLab branch lookup) is gated
-- by `enabled` and makes NO external calls unless you turn it on. Leave it off in
-- environments without Jira (e.g. Novartis).
--   enabled  master trigger — must be true for any of the above to run
--   token    Jira PAT (Bearer); falls back to $JIRA_API_TOKEN, then the
--            epam-jira MCP server's env in ~/.claude.json
--   base_url falls back to $JIRA_BASE_URL, then https://jiraeu.epam.com
-- M.jira = {
--   enabled  = true,
--   base_url = "https://jiraeu.epam.com",
--   token    = "…",
-- }

-- GitLab token for the :ReviewMR source-branch lookup (only used when
-- jira.enabled). Falls back to $GITLAB_TOKEN, then GITLAB_TOKEN in a .env at the
-- repo root / its parents (where the nbs-art clones keep it).
-- M.gitlab = {
--   token = "…",   -- GitLab personal access token (sent as PRIVATE-TOKEN)
-- }

-- Voice dictation (F10) engine: "vosk" (default, offline model) or "macos"
-- (on-device Speech framework via the `hear` CLI — `brew install hear`).
-- M.dictation_engine = "macos"
-- Extra args passed to `hear` (default { "-d", "-p" } = on-device + punctuation).
-- M.dictation_hear_args = { "-d", "-p" }   -- drop "-p" if your locale lacks it

-- Kitty drop (<leader>kd / <leader>kf): send text from nvim into another kitty
-- window — the Claude Code TUI in a separate tab. Requires kitty started with
-- `allow_remote_control yes` + `listen_on unix:...` (so KITTY_LISTEN_ON is set).
-- The first drop asks which kitty window to send to and remembers it; later drops
-- reuse it on a single Enter (press `n` at the prompt to pick another). To skip the
-- prompt, pin a fixed kitty --match expression below.
-- M.kitty_drop = {
--   match = "cmdline:claude",  -- pin a kitty --match expr; skips the picker entirely
-- }

M.keybindings = {}

function M.keybindings.apply(map)
  map("n", "`", "<cmd>NvimTreeToggle<CR>", { desc = "Toggle tree (local)" })
  map("n", "§", "<cmd>NvimTreeToggle<CR>", { desc = "Toggle tree (local)" })
end

return M
