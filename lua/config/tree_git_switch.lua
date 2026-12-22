-- Floating branch switcher for nvim-tree (gB). Lists the branches of the repo
-- for the folder under the cursor; selecting one checks it out and reloads the
-- tree so the inline branch label + git status refresh.
local M = {}

local G = require("config.git")
local git, repo_root, remote_name, base_branch = G.run, G.root, G.remote, G.base_branch

-- Local branches checked out in a worktree OTHER than `root`: name -> its path.
-- git refuses to check such a branch out a second time ("already used by
-- worktree at ..."), which is what agents working in their own worktrees cause.
local function worktree_branches(root)
  local ok, lines = git(root, { "worktree", "list", "--porcelain" })
  local here = vim.fn.resolve(root)
  local map, path = {}, nil
  if not ok then return map end
  for _, l in ipairs(lines) do
    local p = l:match("^worktree (.+)$")
    if p then path = p end
    local br = l:match("^branch refs/heads/(.+)$")
    if br and path and vim.fn.resolve(path) ~= here then map[br] = path end
  end
  return map
end

-- Branches sorted by most recent commit (stale ones sink to the end); a local
-- branch shadows its remote counterpart; the current branch is pinned on top.
-- A branch busy in another worktree carries `wt` = that worktree's path.
local function branches(root)
  local cur
  local okc, c = git(root, { "symbolic-ref", "--quiet", "--short", "HEAD" })
  if okc and c[1] and c[1] ~= "" then cur = c[1] end

  local remote = remote_name()
  -- refs/heads sort before refs/remotes (alphabetical refname), so locals are
  -- seen first and win the dedup.
  local ok, refs = git(root, {
    "for-each-ref", "--format=%(refname)%09%(committerdate:unix)",
    "refs/heads", "refs/remotes/" .. remote,
  })
  local byname = {}
  if ok then
    for _, line in ipairs(refs) do
      local ref, date = line:match("^(.-)\t(%d+)$")
      date = tonumber(date) or 0
      local lname = ref and ref:match("^refs/heads/(.+)$")
      local rname = ref and ref:match("^refs/remotes/" .. remote .. "/(.+)$")
      if lname then
        byname[lname] = { name = lname, kind = "local", date = date }
      elseif rname and rname ~= "HEAD" and not byname[rname] then
        byname[rname] = { name = rname, kind = "remote", date = date }
      end
    end
  end

  local wts = worktree_branches(root)
  local list = {}
  for _, v in pairs(byname) do
    v.wt = wts[v.name]
    list[#list + 1] = v
  end
  table.sort(list, function(a, b)
    if (a.name == cur) ~= (b.name == cur) then return a.name == cur end   -- current on top
    if a.date ~= b.date then return a.date > b.date end                   -- most recent first
    return a.name < b.name
  end)
  return list, cur
end

-- Floating branch picker over `branches(root)`. opts.title heads the float,
-- opts.current is the name marked "*" and preselected (defaults to the checked-out
-- branch), opts.on_choose(b) gets the picked { name, kind = "local"|"remote" }.
function M.pick(root, opts)
  local list, cur = branches(root)
  if #list == 0 then
    vim.notify("git: no branches found", vim.log.levels.INFO)
    return
  end
  local current = opts.current or cur

  local lines = {}
  for i, b in ipairs(list) do
    local mark = (b.name == current) and "* " or "  "
    local tag = b.kind == "remote" and "  (remote)" or ""
    if b.wt then tag = tag .. "  [worktree: " .. vim.fn.fnamemodify(b.wt, ":t") .. "]" end
    lines[i] = string.format(" %s%s%s", mark, b.name, tag)
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false

  local title = " " .. opts.title .. " — " .. vim.fn.fnamemodify(root, ":t") .. "  (Enter · / search · q) "
  local width = vim.fn.strdisplaywidth(title)
  for _, l in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(l)) end
  width = math.min(width + 2, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 4)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  for i, b in ipairs(list) do
    if b.name == current then pcall(vim.api.nvim_win_set_cursor, win, { i, 0 }); break end
  end

  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end

  local function choose(idx)
    local b = list[idx]
    if not b then return end
    close()
    opts.on_choose(b)
  end

  local function map(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
  end
  map("q", close)
  map("<Esc>", close)
  map("<CR>", function() choose(vim.api.nvim_win_get_cursor(win)[1]) end)
  for i = 1, math.min(#list, 9) do
    map(tostring(i), function() choose(i) end)
  end
end

-- Check out branch `b` ({ name, kind } from pick) in `root` and, when it is
-- remote-tracked, fast-forward it to the remote's latest (never discarding local
-- commits). Picking the branch already checked out still freshens it: choosing it
-- is a request for its latest, not only for a checkout. Returns true on success.
--
-- A branch checked out in another worktree (an agent's, typically) can't be
-- checked out here; instead offer to jump to that worktree. opts.on_worktree(path)
-- does the jump (default: re-root the tree and the tab's cwd there).
function M.open_worktree(path)
  vim.cmd.tcd(vim.fn.fnameescape(path))
  pcall(function() require("nvim-tree.api").tree.change_root(path) end)
  vim.notify("git: opened worktree " .. path, vim.log.levels.INFO)
end

function M.checkout(root, b, opts)
  opts = opts or {}
  local _, cur = branches(root)
  if b.wt and b.name ~= cur then
    local choice = vim.fn.confirm(
      ("'%s' is checked out in worktree\n%s\n\ngit won't check it out twice."):format(b.name, b.wt),
      "&Open that worktree\n&Cancel", 1)
    if choice == 1 then (opts.on_worktree or M.open_worktree)(b.wt) end
    return false
  end
  if b.name ~= cur then
    local ok, out = git(root, { "checkout", b.name })
    if not ok then
      vim.notify("git checkout " .. b.name .. " failed:\n" .. table.concat(out, "\n"), vim.log.levels.ERROR)
      return false
    end
  end
  local name = vim.fn.fnamemodify(root, ":t")
  local arrow = b.name ~= cur and (" → " .. b.name) or (": " .. b.name)
  local remote = remote_name()
  local tracked = git(root, { "rev-parse", "--verify", "--quiet", remote .. "/" .. b.name })
  if tracked then
    git(root, { "fetch", remote, b.name })
    local ff = git(root, { "merge", "--ff-only", remote .. "/" .. b.name })
    if ff then
      vim.notify(("git: %s%s (up to date with %s)"):format(name, arrow, remote), vim.log.levels.INFO)
    else
      vim.notify(("git: %s%s (diverged from %s — not pulled)"):format(name, arrow, remote),
        vim.log.levels.WARN)
    end
  else
    vim.notify(("git: %s%s"):format(name, arrow), vim.log.levels.INFO)
  end
  pcall(vim.cmd, "checktime")   -- buffers open on files the checkout rewrote
  pcall(function() require("nvim-tree.api").tree.reload() end)
  return true
end

function M.switch(dir)
  local root = repo_root(dir)
  if not root then
    vim.notify("git: not a repository under " .. dir, vim.log.levels.WARN)
    return
  end
  M.pick(root, { title = "Switch branch", on_choose = function(b) M.checkout(root, b) end })
end

-- Freshen the local base branch (develop) from its remote WITHOUT switching to it.
-- `git fetch <remote> <base>:<base>` fast-forwards the local ref in place; it's
-- ff-only by default (a diverged base is rejected, nothing is forced). Handy from a
-- feature branch. If you're currently on the base branch git refuses this (can't
-- fetch into the checked-out branch) — use gp there instead.
function M.freshen_base(dir)
  local root = repo_root(dir)
  if not root then
    vim.notify("git: not a repository under " .. dir, vim.log.levels.WARN)
    return
  end
  local remote = remote_name()
  local base = base_branch()
  vim.notify(("git: freshening %s from %s/%s..."):format(base, remote, base), vim.log.levels.INFO)
  vim.system({ "git", "-C", root, "fetch", remote, base .. ":" .. base }, { text = true },
    function(res)
      vim.schedule(function()
        local err = vim.trim((res.stderr or "") .. (res.stdout or ""))
        if res.code == 0 then
          vim.notify(("git: %s is fresh (fast-forwarded from %s)"):format(base, remote), vim.log.levels.INFO)
        elseif err:match("Refusing to fetch into branch") or err:match("checked out") then
          vim.notify(("git: you're on %s — use gp to pull it instead"):format(base), vim.log.levels.WARN)
        elseif err:match("non%-fast%-forward") or err:match("rejected") then
          vim.notify(("git: local %s has diverged from %s/%s — not updated (rebase/reset manually)")
            :format(base, remote, base), vim.log.levels.WARN)
        else
          vim.notify("git: freshen failed:\n" .. err, vim.log.levels.ERROR)
        end
        pcall(function() require("nvim-tree.api").tree.reload() end)
      end)
    end)
end

-- Rebase the repo under `dir` onto the latest base (fetch <remote>/develop, then
-- git rebase). Clean → done; conflicts → roll back (abort) so nothing changes and
-- you resolve manually. Refuses on a detached HEAD.
function M.rebase(dir)
  local root = repo_root(dir)
  if not root then
    vim.notify("git: not a repository under " .. dir, vim.log.levels.WARN)
    return
  end
  local okc, c = git(root, { "symbolic-ref", "--quiet", "--short", "HEAD" })
  local branch = okc and c[1] or nil
  if not branch or branch == "" then
    vim.notify("git: HEAD is detached — cannot rebase", vim.log.levels.WARN)
    return
  end
  local remote = remote_name()
  local base = base_branch()
  local onto = remote .. "/" .. base
  if vim.fn.confirm(("Rebase '%s' onto latest %s?"):format(branch, onto), "&Yes\n&No", 2) ~= 1 then return end

  vim.notify(("git: fetching %s, rebasing %s onto %s..."):format(base, branch, onto), vim.log.levels.INFO)
  git(root, { "fetch", remote, base })
  vim.system({ "git", "-C", root, "rebase", onto }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify(("git: rebased %s onto %s"):format(branch, onto), vim.log.levels.INFO)
      else
        local err = vim.trim((res.stderr or "") .. (res.stdout or ""))
        local conflict = err:match("CONFLICT") or err:match("could not apply") or err:match("Resolve all conflicts")
        if conflict then
          git(root, { "rebase", "--abort" })
          vim.notify(("git: rebase onto %s has CONFLICTS — rolled back, nothing changed.\n"
            .. "Rebase manually to resolve:  git rebase %s"):format(onto, onto), vim.log.levels.WARN)
        else
          vim.notify("git: rebase failed:\n" .. err, vim.log.levels.ERROR)
        end
      end
      pcall(function() require("nvim-tree.api").tree.reload() end)
    end)
  end)
end

return M
