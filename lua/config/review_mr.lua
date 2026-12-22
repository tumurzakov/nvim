-- :ReviewMR <gitlab-mr-url|iid>
--
-- Paste a GitLab merge-request URL (e.g.
--   https://eu.git.epam.com/group/project/-/merge_requests/34 )
-- and it fetches the MR from origin (tokenless, via GitLab's
-- refs/merge-requests/<iid>/{head,merge}), checks out GitLab's merge of it in a
-- throwaway worktree, then opens the gR review view — so the files and diffs are
-- the ones the MR's Changes tab shows against the target's HEAD.
local M = {}

-- host, "group/sub/project", iid  ← from a full MR URL; or nil,nil,iid for a bare number.
local function parse(arg)
  arg = vim.trim(arg or "")
  if arg:match("^%d+$") then return nil, nil, tonumber(arg) end
  local host, path, iid = arg:match("^https?://([^/]+)/(.-)/%-/merge_requests/(%d+)")
  return host, path, iid and tonumber(iid)
end

local G = require("config.git")
local git, remote_name = G.run, G.remote

-- MR reviews diff against develop by default (unlike gR's "main").
local function base_branch()
  return G.base_branch("develop")
end

local function repo_root()
  return G.root(G.buf_dir())
end

-- The merge GitLab diffs for the MR's Changes tab. nil when the ref is missing
-- (conflicts) or was built from an older head than `head`.
local function merge_ref(root, iid, head)
  if not git(root, { "fetch", remote_name(), ("merge-requests/%d/merge"):format(iid) }) then
    return nil
  end
  local ok, out = git(root, { "rev-parse", "FETCH_HEAD", "FETCH_HEAD^2" })
  return ok and out[2] == head and out[1] or nil
end

-- Throwaway review worktrees: removed when the review closes, and on nvim exit.
local active_worktrees = {}   -- wtdir -> root
local cleanup_registered = false

local function remove_worktree(root, wtdir)
  vim.fn.system({ "git", "-C", root, "worktree", "remove", "--force", wtdir })
end

local function track_worktree(root, wtdir)
  active_worktrees[wtdir] = root
  if not cleanup_registered then
    cleanup_registered = true
    vim.api.nvim_create_autocmd("VimLeavePre", {
      callback = function()
        for wt, rt in pairs(active_worktrees) do pcall(remove_worktree, rt, wt) end
      end,
    })
  end
end

local function untrack_worktree(root, wtdir)
  active_worktrees[wtdir] = nil
  pcall(remove_worktree, root, wtdir)
end

-- If `dir` is inside a git repo whose origin contains the MR project `path`,
-- return that repo's toplevel; else nil.
local function origin_matches(dir, path)
  local ok, top = git(dir, { "rev-parse", "--show-toplevel" })
  if not ok or not top[1] or top[1] == "" then return nil end
  local ok2, o = git(top[1], { "remote", "get-url", remote_name() })
  if ok2 and o[1] and o[1]:find(path, 1, true) then return top[1] end
  return nil
end

-- Locate the local clone for MR project `path` (e.g. "nbs-art/nbs-art-…"):
-- 1) the repo we're already in, 2) <root>/<repo-name>, 3) any immediate subdir.
-- Roots = the cwd plus any settings_local.review_mr_roots.
local function find_repo(path)
  local file = vim.api.nvim_buf_get_name(0)
  local here = (file ~= "" and vim.fn.filereadable(file) == 1)
    and vim.fn.fnamemodify(file, ":h") or vim.fn.getcwd()
  local r = origin_matches(here, path)
  if r then return r end

  local roots = { vim.fn.getcwd() }
  local extra = require("config.settings").get("review_mr_roots")
  if type(extra) == "table" then
    for _, x in ipairs(extra) do roots[#roots + 1] = vim.fn.expand(x) end
  end

  local name = path:match("([^/]+)$")   -- fast path: <root>/<repo-name>
  for _, root in ipairs(roots) do
    if name and vim.fn.isdirectory(root .. "/" .. name) == 1 then
      r = origin_matches(root .. "/" .. name, path)
      if r then return r end
    end
  end

  for _, root in ipairs(roots) do       -- otherwise scan one level of subdirs
    local okd, it = pcall(vim.fs.dir, root)
    if okd then
      for entry, typ in it do
        if typ == "directory" and vim.fn.isdirectory(root .. "/" .. entry .. "/.git") == 1 then
          r = origin_matches(root .. "/" .. entry, path)
          if r then return r end
        end
      end
    end
  end
  return nil
end

function M.review(arg)
  arg = vim.trim(arg or "")
  if arg == "" then arg = vim.trim(vim.fn.getreg("+") or "") end     -- fall back to clipboard
  if arg == "" then arg = vim.trim(vim.fn.getreg('"') or "") end     -- then the unnamed register

  local _, path, iid = parse(arg)
  if not iid then
    vim.notify("ReviewMR: give a GitLab MR URL or number (got: " .. arg .. ")", vim.log.levels.ERROR)
    return
  end

  local root
  if path then
    root = find_repo(path)
    if not root then
      vim.notify(("ReviewMR: no local clone of '%s' found.\nStart nvim from its parent (e.g. ~/sources/nbs-art) "
        .. "or add its root to review_mr_roots in settings_local."):format(path), vim.log.levels.ERROR)
      return
    end
  else
    root = repo_root()   -- bare number: assume we're already in the repo
    if not root then
      vim.notify("ReviewMR: not inside a git repo — paste the full MR URL so I can find it", vim.log.levels.ERROR)
      return
    end
  end

  -- Review against the remote's base: the MR targets that, and the local branch
  -- can lag behind it (the fast-forward is refused while it's checked out, or
  -- once it has diverged). review_view fetches it before diffing. A base the
  -- remote doesn't have leaves the choice to review_view.
  local base = remote_name() .. "/" .. base_branch()
  local remote_base = git(root, { "rev-parse", "--verify", "--quiet", base }) and base or nil

  -- Fetch the MR head, check it out in a throwaway detached worktree, and open
  -- the review. `label` is the branch/ticket shown as the review's head.
  local function proceed(label, target)
    local review_base = target and (remote_name() .. "/" .. target) or remote_base
    vim.notify(("ReviewMR: fetching merge request !%d ..."):format(iid), vim.log.levels.INFO)
    -- fetch the MR head (GitLab exposes it at refs/merge-requests/<iid>/head)
    local ok_f, out_f = git(root, { "fetch", remote_name(), ("merge-requests/%d/head"):format(iid) })
    if not ok_f then
      vim.notify("ReviewMR: fetch failed:\n" .. table.concat(out_f, "\n"), vim.log.levels.ERROR)
      return
    end
    local ok_s, sha = git(root, { "rev-parse", "FETCH_HEAD" })
    if not ok_s or not sha[1] then
      vim.notify("ReviewMR: could not resolve fetched MR head", vim.log.levels.ERROR)
      return
    end
    sha = sha[1]

    local merged = merge_ref(root, iid, sha)
    if not merged then
      vim.notify(("ReviewMR: no current merge ref for !%d — diffing the head from its merge base, "
        .. "which can differ from the web"):format(iid), vim.log.levels.WARN)
    end

    -- throwaway detached worktree so the user's real folder / branch is untouched
    local wtdir = vim.fn.tempname()
    local ok_w, out_w = git(root, { "worktree", "add", "--detach", wtdir, merged or sha })
    if not ok_w then
      vim.notify("ReviewMR: worktree add failed:\n" .. table.concat(out_w, "\n"), vim.log.levels.ERROR)
      return
    end
    track_worktree(root, wtdir)

    -- Each MR review opens in its own tab (gR supports several at once).
    require("config.review_view").open(wtdir, {
      head_label = label,
      base = review_base,
      mr_iid = iid,   -- the GitLab MR number this review was opened from
      mr_head = sha,
      on_close = function() untrack_worktree(root, wtdir) end,
    })
    vim.notify(("ReviewMR: reviewing !%d (%s) vs %s — working folder untouched"):format(iid, label, review_base or "default base"),
      vim.log.levels.INFO)
  end

  -- The GitLab lookup (source branch → ticket key) is part of the Jira ticket
  -- integration, gated by the same trigger. Off (e.g. Novartis, no Jira) → no
  -- external call, just review the MR head as "mr-<iid>".
  if not require("config.jira").enabled() then
    proceed("mr-" .. iid)
    return
  end

  -- Best-effort: ask GitLab for the MR's source branch (which carries the
  -- NBSART-<n> ticket key) so the review labels itself with the real branch and
  -- auto-loads the Jira ticket. Falls back to "mr-<iid>" without a token.
  require("config.gitlab").mr_for_repo(root, iid, function(mr, err)
    local label
    if mr and mr.source_branch and mr.source_branch ~= "" then
      label = mr.source_branch                                  -- e.g. feature/NBSART-660-…
    elseif mr and mr.title and mr.title:match("%u%u+%-%d+") then
      label = mr.title:match("%u%u+%-%d+")                      -- "NBSART-660: …" → NBSART-660
    else
      label = "mr-" .. iid
      if err then vim.notify("ReviewMR: GitLab lookup skipped (" .. err .. ")", vim.log.levels.INFO) end
    end
    proceed(label, mr and mr.target_branch ~= "" and mr.target_branch or nil)
  end)
end

vim.api.nvim_create_user_command("ReviewMR", function(o) M.review(o.args) end, {
  nargs = "?",
  desc = "Review a GitLab MR by URL/number (gR on GitLab's merge, same diff as the web)",
})

return M
