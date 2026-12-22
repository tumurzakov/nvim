-- Bootstrap lazy.nvim
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not vim.loop.fs_stat(lazypath) then
  vim.fn.system({
    "git", "clone", "--filter=blob:none",
    "https://github.com/folke/lazy.nvim.git",
    lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

-- Load core settings and mappings first
require("config.options")
require("config.keybindings")

-- Load all plugin specs from lua/plugins/*
require("lazy").setup("plugins")

-- Startup cheatsheet (shown when no files given)
require("config.help").setup()

-- Voice dictation (Vosk)
require("config.dictation")

-- :ReviewMR <gitlab-mr-url> — open a peer MR in gR with the web's diff
require("config.review_mr")
require("config.review_findings").setup()

-- Reload buffers changed on disk (keeps gopls & co. off stale content)
require("config.file_reload").setup()
