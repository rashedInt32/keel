-- drive.lua : scripted load for baselines. It runs inside nvim, so Rex, the spike and
-- Neovide all get the same input. Timeline: settle, idle window, wheel scroll, quit.
-- Markers land in /tmp/nvgui/base/NAME.{idle,go,done}. NAME and FAST come from the environment.
local name = os.getenv("NVBASE") or "x"
local fast = os.getenv("NVFAST") == "1"
local dir = "/tmp/nvgui/base/"
local settle = fast and 3000 or 8000
local idle = fast and 600 or 8600
local count = fast and 30 or 300

local function mark(tag, text)
  local f = io.open(dir .. name .. "." .. tag, "w")
  if f then
    f:write(text or "")
    f:close()
  end
end

if vim.g.neovide then
  vim.o.guifont = "JetBrainsMono Nerd Font:h20"
end

vim.defer_fn(function()
  -- One wheel event is one line everywhere. LazyVim would otherwise reopen at the last position.
  vim.o.mousescroll = "ver:1,hor:6"
  vim.cmd("normal! gg")
  mark("buf", vim.api.nvim_buf_get_name(0) .. " lines " .. vim.api.nvim_buf_line_count(0) .. " cwd " .. vim.fn.getcwd() .. "\n")
  mark("idle", string.format("%d %d %d %d\n", vim.fn.getpid(), vim.uv.os_getppid(), vim.o.columns, vim.o.lines))
  vim.defer_fn(function()
    mark("go")
    local n, finished = 0, false
    local t = vim.uv.new_timer()
    t:start(0, 33, vim.schedule_wrap(function()
      if finished then
        return
      end
      if n >= count then
        finished = true
        t:stop()
        t:close()
        vim.defer_fn(function()
          local dbg = {}
          for _, w in ipairs(vim.fn.getwininfo()) do
            local cfg = vim.api.nvim_win_get_config(w.winid)
            dbg[#dbg + 1] = string.format("win %d top %d rows %d cols %d at %d,%d float=%s cur=%s",
              w.winid, w.topline, w.height, w.width, w.winrow, w.wincol, tostring(cfg.relative ~= ""),
              tostring(w.winid == vim.api.nvim_get_current_win()))
          end
          mark("wins", table.concat(dbg, "\n") .. "\nmode=" .. vim.inspect(vim.api.nvim_get_mode()) .. "\nmessages=" .. vim.fn.execute("messages") .. "\nmouse=" .. vim.o.mouse .. " mousescroll=" .. vim.o.mousescroll .. "\n")
          mark("done", tostring(vim.fn.line("w0")) .. "\n")
          vim.cmd("qa!")
        end, 700)
        return
      end
      n = n + 1
      vim.api.nvim_input_mouse("wheel", "down", "", 0, 10, 20)
    end))
  end, idle)
end, settle)
