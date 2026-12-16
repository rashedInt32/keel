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
end

-- Copy and paste go through a fake clipboard, so a test never touches the real one.
if case == "copy" then
  local store = { { "" }, "v" }
  local function put(lines, regtype) store = { lines, regtype } end
  local function get() return store end
  vim.g.clipboard = { name = "keel-test", copy = { ["+"] = put, ["*"] = put }, paste = { ["+"] = get, ["*"] = get } }
end
