# Keel

A native macOS window for Neovim. It adds pixel-smooth scrolling and nothing else.
Keel is a shell: nvim draws everything inside the window, and every setting comes
from the nvim config.

Personal daily driver first. macOS only. Private until it has been the only nvim
for two weeks.

## What it is

- One app, `Keel.app`. Each window owns one `nvim --embed` and one project folder.
- Projects open as native macOS window tabs. There is no custom tab bar.
- Native chrome stops at the window, the title bar and the tabs. No native sidebar,
  palette or completion.
- It lives beside Rex. The only link between them is the `keel` command.

## The `keel` command

- `keel` or `keel .` opens a window for the current folder, or focuses the one that exists.
- `keel src/a.ts` opens that file in the current folder's window.
- It returns at once. It is a thin wrapper over macOS `open`: no socket, no custom protocol.
- Keel is not `$EDITOR`. `git commit` and other tools keep using terminal nvim.
- Known limit: a file that does not exist yet cannot be passed. Open the folder and use `:e`.

## Lifecycle

- Closing a window asks nvim to quit (`:confirm qa`). Unsaved buffers get nvim's own prompt.
- The app quits when its last window closes. Nothing runs while you are not editing.
- Launched with nothing to open (Dock, hotkey), it reopens the last folder.
- Keel restores no session. The nvim config does that.
- Each folder remembers its window size and position.
- The first launch may ask for access to the Documents folder. Shell startup files and
  local plugin folders often live there, and macOS holds the process until the answer.
  Say Allow once. `build.sh` signs with a keychain identity when one exists, so the
  answer survives rebuilds. With an ad-hoc signature the question returns after every build.
- If nvim dies, the window stays and says so, with the exit code and nvim's last
  error output. It offers Reopen.

## Settings: all in the nvim config

Keel has no preferences and no config file. It stores two things: the last folder
and window frames.

| Setting | Source |
| --- | --- |
| Font and size | `guifont`, for example `"JetBrainsMono Nerd Font:h20"`. Read live. |
| Line gap | `linespace`, in points. Read live. |
| Colours | The colorscheme. Window buttons and tab bar follow light or dark. |
| Scroll length | `vim.g.keel_scroll_ms`, default 200. |
| Smooth scroll on or off | `vim.g.keel_smooth`, default true. |
| Ligatures | `vim.g.keel_ligatures`, default true. |

- `vim.g.keel` is `true` before the config runs. Use it to guard Keel-only settings.
- The three `vim.g.keel_*` values are read at startup and each time the window gets focus.
- nvim 0.12 ships a default `guifont` list. Without a `guifont` line the font is
  Menlo. Set `guifont` in the config.
- Cell height is the font's natural line height plus `linespace`, rounded to whole
  points. JetBrainsMono 20 with `linespace=2` gives a 12 x 28 cell, the same as Rex.
- Cmd+plus, Cmd+minus and Cmd+0 change `guifont` inside nvim for the session. The
  config stays the source at the next launch.
- Keel sets `mousescroll=ver:1,hor:6` at startup. One wheel step is one line; the
  spring does the smoothing.

## Keys

- Option is always Meta. It never types a symbol.
- Held keys always repeat. The accent popup is off.
- Accents and symbols come from input methods, dead keys that do not use Option,
  and the character picker (Ctrl+Cmd+Space).
- Keel owns a fixed set of Cmd keys: Q quit, W close, O open folder, T new tab,
  C copy (visual mode only), V paste, plus, minus and 0 for font size, backtick to
  cycle windows, M minimise, H hide, Ctrl+Cmd+F full screen.
- Every other Cmd key goes to nvim as `<D-x>`.

## Motion

- Only scrolling animates. The cursor jumps, floats appear at once, nothing blinks.
- The trackpad moves in whole lines. The spring smooths them.
- A jump of a screen or more lands at once.
- Every nvim window follows the same rule, floats included.
- 60 fps cap.

## Look

- Opaque background from the colorscheme. No glass.
- The title bar shows only the folder name, dimmed.
- Floats keep a soft shadow. Nothing else is decorative.

## Hard limits

A milestone fails if one of these breaks. Measure with `tools/baseline.sh`.

| What | Limit | Spike | Keel, 2026-12-05 |
| --- | --- | --- | --- |
| Idle app CPU, focused or not | 0.0%, no running timers | 0.0% | 0.0% |
| Scroll at 30 lines/s, app CPU | at most 20% | 12 to 14% | 15.4% |
| Scroll at 30 lines/s, total cost against nvim in Rex | at most 1.0x | 0.79x | about 0.83x |
| Memory per window | at most 200 MB | 122 MB | 147 MB |

Each number came from one run. Rerun three times before treating them as frozen.

What the Keel column leaves open:

- The Rex side of the ratio is the earlier figure of 115.0%. Rex was not measured again
  on the same day as Keel. Measure both in one sitting before trusting the ratio.
- Idle was measured with a plain config (`tools/idle-own.sh`). Keel draws only what nvim
  sends. A plugin that repaints on a timer costs CPU in nvim and in Keel. The statusline
  spinner shown while a Claude session works redraws about 9 times a second: nvim 7 to 9%,
  Keel 3.6 to 3.9%. That cost belongs to the plugin, and it stops when the spinner stops.
- Idle with the full config and no spinner running is not measured yet.

## Design

- `nvim --embed` with `ext_linegrid` and `ext_multigrid`.
- Each grid row is drawn once by CoreText into an opaque bitmap and held in a layer,
  keyed by a virtual line number. Rows are reused by content hash.
- On a scroll the row container shifts, and a critically damped spring slides it
  back. The display link runs only while something moves.
- Box, block and powerline glyphs are drawn by hand so they always fill the cell.

## Safety

Trust boundaries and what guards them:

- **Open events** can come from any app. `validateOpenURL` accepts only local paths
  that exist, resolves them with `realpath`, and refuses control characters. A folder
  becomes a working directory. A file becomes one structured `nvim_cmd` argument, or
  one process argument. Paths never become part of a command string or a shell line.
  At most 32 paths per event.
- **Shell environment.** A Dock launch has no PATH. Keel runs the login shell once
  with a fixed command and reads `env -0` between two marks. The result stays in
  memory. It is never logged and never written to disk. Ten second limit, then the
  shell is killed and a fallback PATH is used.
- **Stored state** is the last folder and window frames. The last folder is
  validated again when read.
- **nvim's RPC stream.** Grid sizes are capped. Out-of-range rows and regions are
  ignored. msgpack lengths cannot reserve more memory than the bytes present.
- No network. No URL scheme. No listening socket.

## Not in v1

No inline images. No remote or ssh nvim. No Lua API beyond `vim.g.keel` and the
three tunables. No session restore. No `$EDITOR` mode. No auto-update. No
notarisation; local build only. No other platforms. No horizontal trackpad
scroll. A window dragged to a display with a different pixel scale keeps its old
scale until reopened.

## Done

Keel is the only nvim for five working days.

- Opening nvim in Rex to edit project code counts as going back.
- Commit messages, other tools' editor calls and ssh edits do not.
- Every fallback gets one line in `TRIAL.md` with the reason. The count does not reset.
- After day five, read the log and decide: ship, fix, or stop.

## Build and test

- `sh build.sh` builds `build/Keel.app`.
- `sh build.sh install` installs `~/Applications/Keel.app` and `~/.local/bin/keel`.
- `tests/run.sh` builds, runs the self-test, then the headless snapshot cases. No
  window shows. `UPDATE=1 tests/run.sh` rewrites the golden pixel hashes; look at
  the PNGs in `/tmp/keel-tests` first.
- Keyboard feel, input methods, trackpad and the real window chrome are checked by
  hand. The tests cannot see them.
