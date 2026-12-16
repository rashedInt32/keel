-- The config every snapshot test runs with. KEEL_CASE picks a variant.
vim.o.swapfile = false
vim.o.shadafile = "NONE"
vim.o.termguicolors = true
vim.o.number = false
vim.o.ruler = false
vim.o.showcmd = false
vim.cmd.colorscheme("habamax")

-- Was the flag already set while the config ran? The status line says so.
vim.o.laststatus = 2
vim.o.statusline = "keel=" .. (vim.g.keel and "yes" or "no") .. " %t"

-- A real config sets guifont. nvim's own default is a list ("SF Mono,Menlo,..."),
-- and the "default" case leaves that in place.
local case = os.getenv("KEEL_CASE") or ""
if case ~= "default" then
  vim.o.guifont = "JetBrainsMono Nerd Font:h20"
end
if case == "font" then
  vim.o.guifont = "Menlo:h14"
  vim.o.linespace = 3
elseif case == "tune" then
  vim.g.keel_scroll_ms = 80
  vim.g.keel_smooth = false
  vim.g.keel_ligatures = false
elseif case == "nolig" then
  vim.g.keel_ligatures = false
elseif case == "pum" then
  vim.o.pumblend = 30
elseif case == "float" then
  -- Two splits, a rounded float with a title, and a blended float with a plain border.
  vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()
    vim.cmd("vsplit")
    local a = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(a, 0, -1, false, { "a rounded float", "with a title" })
    vim.api.nvim_open_win(a, false, { relative = "editor", row = 3, col = 10, width = 30, height = 4,
      border = "rounded", title = " Files ", style = "minimal" })
    local b = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { "blended" })
    local w = vim.api.nvim_open_win(b, false, { relative = "editor", row = 12, col = 44, width = 24, height = 3,
      border = "single", style = "minimal" })
    vim.wo[w].winblend = 40
  end })
end

-- A picker built the way snacks.nvim builds one: a dimming backdrop, an empty root box,
-- two rounded panes that cover it, and a list inside one pane. Beside it, a sidebar
-- split with a float docked across its full width.
-- The same picker on a see-through, blurred window.
if case == "glass" then
  vim.g.keel_opacity = 0.8
  vim.g.keel_blur = 12
end
if case == "layout" or case == "glass" then
  vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()
    vim.cmd("botright 20vsplit")
    local side = vim.api.nvim_get_current_win()
    vim.cmd("wincmd p")
    local function open(lines, cfg, blend)
      local b = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
      cfg.style = "minimal"
      local w = vim.api.nvim_open_win(b, false, cfg)
      if blend then vim.wo[w].winblend = blend end
      return w
    end
    vim.api.nvim_set_hl(0, "KeelBackdrop", { bg = "#000000" })
    local bd = open({}, { relative = "editor", row = 0, col = 0, width = vim.o.columns, height = vim.o.lines, zindex = 40 }, 60)
    vim.wo[bd].winhighlight = "Normal:KeelBackdrop"
    local root = open({}, { relative = "editor", row = 2, col = 4, width = 44, height = 10, zindex = 50 })
    open({ "files" }, { relative = "win", win = root, row = 0, col = 0, width = 20, height = 8, border = "rounded",
      title = " Files ", zindex = 51 })
    open({ "preview" }, { relative = "win", win = root, row = 0, col = 22, width = 20, height = 8, border = "rounded",
      zindex = 51 })
    open({ "a", "b", "c" }, { relative = "win", win = root, row = 2, col = 1, width = 20, height = 5, zindex = 52 })
    open({ "docked" }, { relative = "win", win = side, row = 0, col = 0, width = vim.api.nvim_win_get_width(side),
      height = 4, zindex = 10 })
    -- A cmdline bar across the bottom edge, the way noice.nvim draws one.
    open({ ":bar" }, { relative = "editor", row = vim.o.lines - 1, col = 0, width = vim.o.columns, height = 1, zindex = 60 })
    if case == "glass" then
      -- A float in the editor's own colour: with glass it is clear, and nothing under it shows.
      local w = open({ "clear" }, { relative = "editor", row = 14, col = 4, width = 20, height = 2, border = "rounded",
        zindex = 70 })
      vim.wo[w].winhighlight = "Normal:Normal,FloatBorder:Normal"
    end
  end })
end

-- Copy and paste go through a fake clipboard, so a test never touches the real one.
if case == "copy" then
  local store = { { "" }, "v" }
  local function put(lines, regtype) store = { lines, regtype } end
  local function get() return store end
  vim.g.clipboard = { name = "keel-test", copy = { ["+"] = put, ["*"] = put }, paste = { ["+"] = get, ["*"] = get } }
end
