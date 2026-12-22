-- ask: <C-k> — put a question about the selection (or the spot under the cursor)
-- straight to the configured agent CLI and stream its answer into a float.
--
-- The agent is whatever settings.ai_command() resolves (settings_local.agent, else
-- the claude CLI): a one-shot process that takes the prompt on stdin and prints
-- the answer on stdout. It runs in the repo root, so it can read files itself.
local M = {}

local STYLE_RULES = {
  "Answer short and precise. Lead with the point, no preamble or padding.",
  "Write for an experienced developer; skip what is obvious.",
  "Never use markdown tables, pipe-separated rows or ASCII tables. Prefer bullet lists or labeled lines.",
  "If the file is on disk, read it for real context instead of guessing. Do not modify anything.",
}

local function format_diag(d)
  local sev = vim.diagnostic.severity[d.severity] or "UNKNOWN"
  local code = d.code and ("(" .. tostring(d.code) .. ")") or ""
  return ("[%s] %s%s L%d: %s"):format(sev, d.source or "unknown", code, (d.lnum or 0) + 1, d.message or "")
end

-- Diagnostics on lines l1..l2 (1-based, inclusive), in line order.
local function diagnostics(l1, l2)
  local out = {}
  for _, d in ipairs(vim.diagnostic.get(0)) do
    if d.lnum + 1 >= l1 and d.lnum + 1 <= l2 then out[#out + 1] = d end
  end
  table.sort(out, function(a, b)
    if a.lnum == b.lnum then return (a.severity or 99) < (b.severity or 99) end
    return a.lnum < b.lnum
  end)
  return out
end

-- Where the agent should run: the reviewed repo in a gR buffer, else the repo of
-- the current file, else the cwd.
local function work_dir(l1, l2)
  local ok, rv = pcall(require, "config.review_view")
  local ctx = ok and rv.context_for and rv.context_for(vim.api.nvim_get_current_buf(), l1, l2) or nil
  if ctx and ctx.root then return ctx.root end
  local G = require("config.git")
  local dir = G.buf_dir()
  return G.root(dir) or dir
end

-- A centered markdown float that the answer streams into. Closing it (q / <Esc>)
-- stops the agent. Returns append(line), finish(note), and set_job(id).
local function open_float(title)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  local w = math.floor(vim.o.columns * 0.8)
  local h = math.floor(vim.o.lines * 0.8)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded",
    width = w, height = h,
    row = math.floor((vim.o.lines - h) / 2) - 1, col = math.floor((vim.o.columns - w) / 2),
    title = " " .. title .. " ", title_pos = "center",
  })
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "…" })

  local job, empty = nil, true
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true, silent = true })
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf, once = true,
    callback = function() if job then pcall(vim.fn.jobstop, job) end end,
  })

  local function append(lines)
    if not vim.api.nvim_buf_is_valid(buf) then return end
    -- follow the tail only while the cursor is already on it
    local follow = vim.api.nvim_win_is_valid(win)
      and vim.api.nvim_win_get_cursor(win)[1] >= vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, empty and 0 or -1, -1, false, lines)
    empty = false
    if follow then
      pcall(vim.api.nvim_win_set_cursor, win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
  end

  return {
    append = function(line) append({ line }) end,
    finish = function(note) job = nil; if note then append(vim.split(note, "\n", { plain = true })) end end,
    set_job = function(id) job = id end,
    is_empty = function() return empty end,
  }
end

function M.ask()
  local has_selection = vim.fn.mode():match("[vV\22]") ~= nil
  local l1 = vim.api.nvim_win_get_cursor(0)[1]
  local l2 = l1
  if has_selection then
    -- Leave visual mode now ("x" = processed immediately), which also sets the
    -- '< '> marks kitty_drop.visual_text reads, and keeps this <Esc> from
    -- cancelling the input below.
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    l1, l2 = vim.fn.getpos("'<")[2], vim.fn.getpos("'>")[2]
    if l1 > l2 then l1, l2 = l2, l1 end
  end

  -- Describe the selection / cursor spot exactly like \kd does (repo + review
  -- range in gR, real path and source lines, deleted lines as a diff).
  local kd = require("config.kitty_drop")
  local where = has_selection and kd.visual_text() or kd.lineref_text()
  local symbol, line_text = vim.fn.expand("<cword>"), vim.api.nvim_get_current_line()
  local diags = diagnostics(l1, l2)
  local cwd = work_dir(l1, l2)
  local target = has_selection and "the selected text" or "what is under the cursor"

  vim.ui.input({ prompt = "Ask about " .. target .. " (empty = explain): " }, function(question)
    if question == nil then return end   -- <Esc>: cancelled
    question = vim.trim(question)
    if question == "" then
      question = "Explain " .. target .. "."
        .. (#diags > 0 and " Also explain each diagnostic's cause and how to fix it." or "")
    end

    local prompt = vim.list_extend({}, STYLE_RULES)
    vim.list_extend(prompt, { "", "Question: " .. question, "" })
    if has_selection and where then
      table.insert(prompt, where)
    else
      if where then table.insert(prompt, "At " .. where .. ", cursor on `" .. symbol .. "`.") end
      table.insert(prompt, "Current line: " .. line_text)
    end
    if #diags > 0 then
      vim.list_extend(prompt, { "", "Diagnostics from Neovim/LSP/linters:" })
      for _, d in ipairs(diags) do table.insert(prompt, "- " .. format_diag(d)) end
    end

    local cmd, env = require("config.settings").ai_command()
    local float = open_float(#question > 60 and (question:sub(1, 57) .. "...") or question)
    local job = require("config.agent_runner").run_cmd(cmd, {
      label = "ask", env = env, cwd = cwd, quiet = true,
      stdin = table.concat(prompt, "\n"),
      on_line = function(line) vim.schedule(function() float.append(line) end) end,
      on_exit = function(code, stderr)
        vim.schedule(function()
          if code ~= 0 then
            float.finish(("[%s exited %d]%s"):format(vim.fn.fnamemodify(cmd[1], ":t"), code,
              stderr ~= "" and ("\n" .. stderr) or ""))
          elseif float.is_empty() then
            float.finish("[no answer]")
          else
            float.finish()
          end
        end)
      end,
    })
    if job then float.set_job(job) else float.finish("[failed to start " .. tostring(cmd[1]) .. "]") end
  end)
end

return M
