# Keel

A native macOS window for Neovim. It adds pixel-smooth scrolling, floats with real
shape and shadow, and a few quiet motions. Keel is a shell: nvim draws everything
inside the window, and every setting comes from the nvim config.

Personal daily driver first. macOS only. The source is public since 2026-12-29. The
trial under "Done" still decides whether Keel is finished.

## What it is

- One app, `Keel.app`. Each window owns one `nvim --embed` and one project folder.
- Written in Blood, all of it: no C, Objective-C or Swift file. It calls the system
  frameworks directly.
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
- Cmd+Q asks every window. A save prompt may stay open as long as you like: the quit
  waits three seconds for it, then lets macOS go on. Answering later still closes the
  window, and the desk keeps every folder that was open when the quit began.
- Launched with nothing to open (Dock, Spotlight, a hotkey), the desk comes back: every
  folder that was open at the last quit, in its window and tab, with the one that had
  focus in front. With none remembered, the last folder. With no last folder, the picker.
- Keel restores windows, not sessions. What each nvim shows is the config's business.
- File > Open Recent and the Dock menu list the last ten folders.
- A folder or file dropped on a window opens: files in that nvim, folders as a new tab.
- The close button shows the unsaved dot while any buffer in the window has changes
  not yet written.
- Each folder remembers its window size and position.
- The window resizes by the point, not by the cell. The grid hangs from the bottom edge:
  the statusline stays 5 pt above it at any size. The part of a row that does not fit
  goes to the top, under the title bar.
- The first launch may ask for access to the Documents folder. Shell startup files and
  local plugin folders often live there, and macOS holds the process until the answer.
  Say Allow once. `build.sh` signs with a keychain identity when one exists, so the
  answer survives rebuilds. With an ad-hoc signature the question returns after every build.
- If nvim dies, the window stays and says so, with the exit code and nvim's last
  error output. It offers Reopen.

## Settings: all in the nvim config

Keel has no preferences and no config file. It stores recent folders, the folders open
at the last quit, window frames and the last theme's two default colours, so a new
window does not flash another theme.

| Setting | Source |
| --- | --- |
| Font and size | `guifont`, for example `"JetBrainsMono Nerd Font:h20"`. Read live. |
| Line gap | `linespace`, in points. Read live. |
| Colours | The colorscheme. Window buttons and tab bar follow light or dark. |
| Scroll length | `vim.g.keel_scroll_ms`, default 200. |
| Smooth scroll on or off | `vim.g.keel_smooth`, default true. |
| Ligatures | `vim.g.keel_ligatures`, default true. |
| Float and dimming motion on or off | `vim.g.keel_fade`, default true. With false, floats come and go at once and splits dim at once. |
| How far an inactive split fades | `vim.g.keel_dim`, 0 to 0.8, default 0.25. `false` turns it off. |
| See-through background | `vim.g.keel_opacity`, 0.5 to 1, default 1. Below 1 the editor background lets the desktop through. |
| Blur | `vim.g.keel_blur`, 0 to 30, default 0. Blurs what shows through: the desktop behind a see-through window, and what is under a blended float. |
| Float transparency | nvim's own `winblend` and `pumblend`. Keel has no setting for it. |

- `vim.g.keel` is `true` before the config runs. Use it to guard Keel-only settings.
- The `vim.g.keel_*` values are read at startup, each time the window gets focus, and
  each time the command line closes. `:let g:keel_opacity = 0.85` applies at once.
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
  C copy (Visual and Select mode only), V paste, plus, minus and 0 for font size,
  backtick to cycle windows, M minimise, H hide, Ctrl+Cmd+F full screen.
- Cmd+S and File > Save send `<D-s>`. After the config runs, Keel maps `<D-s>` to
  `:update` in each mode where the config left it unmapped.
- Every other Cmd key goes to nvim as `<D-x>`.

## Motion

- Scrolling glides. The cursor jumps and nothing blinks.
- A float fades in over 0.12 s and settles the last 4 points. A closed float fades out
  over 0.09 s.
- With more than one split, the splits without the cursor fade toward the background
  over 0.18 s, like inactive panes in Rex. Floats, the message area, the tab line and
  the separators never fade. A float taking the cursor leaves the split under it lit.
- `vim.g.keel_fade = false` stops the motion: floats come and go at once, and splits
  still dim, at once. Reduce Motion in macOS does the same. `vim.g.keel_dim = false`
  turns the dimming itself off.
- The trackpad moves in whole lines. The spring smooths them.
- A jump of a screen or more lands at once.
- Every nvim window follows the same rule, floats included.
- 60 fps cap.

## Look

- The background is the colorscheme's, opaque by default. With `vim.g.keel_opacity`
  below 1 it is glass: only cells in the default background let the desktop through.
  Every other background, a float's `NormalFloat` included, stays solid, as in a
  terminal with background opacity. A float in the default background is clear glass,
  and the text under it does not show. `vim.g.keel_blur` frosts the desktop behind.
- The title bar shows only the folder name, dimmed.
- A float drawn with a rounded or single box border takes that shape. Round corners are
  cut round, and the shadow follows the shape. The half cells outside the line show the
  background of what lies under the float: the editor, a sidebar's own colour, a
  picker's dimming backdrop, an inactive split's fade. Text under them stays hidden,
  so no half glyph peeks out. A title or footer on the border stays whole, like a tab
  on the edge.
- Only a float that stands on its own casts a shadow. These sit flat: a float inside
  another float (a picker's list inside its pane), a float as wide as the split it sits
  in (a sidebar's prompt), a bar across the editor's top or bottom edge (a cmdline), a
  backdrop over the whole editor, and a float hidden under others (a picker's empty
  root box).
- `winblend` and `pumblend` work. A blended float's backgrounds let that share through;
  its text stays solid. It casts a fainter shadow and has no plate.
- Nothing else is decorative.

## Hard limits

A milestone fails if one of these breaks. Measure with `tools/baseline.sh`.

| What | Limit | Spike | Keel, 2026-12-05 | Keel, 2026-12-16 | Keel in Blood, 2026-12-29 |
| --- | --- | --- | --- | --- | --- |
| Idle app CPU, focused or not | 0.0%, no running timers | 0.0% | 0.0% | 0.0%, nvim 0.0% | 0.0%, nvim 0.0% |
| Scroll at 30 lines/s, app CPU | at most 20% | 12 to 14% | 15.4% | 18.4 to 19.9% | 18.4 to 22.0% |
| Scroll at 30 lines/s, total cost against nvim in Rex | at most 1.0x | 0.79x | about 0.83x | not measured | not measured |
| Memory per window | at most 200 MB | 122 MB | 147 MB | 152 to 153 MB | 103 to 105 MB |

The columns before the last are the Swift versions of Keel.

Each number came from one run. Rerun three times before treating them as frozen.

What the Keel column leaves open:

- The Rex side of the ratio is the earlier figure of 115.0%. Rex was not measured again
  on the same day as Keel. Measure both in one sitting before trusting the ratio.
- Idle was measured with a plain config (`tools/idle-own.sh`). Keel draws only what nvim
  sends. A plugin that repaints on a timer costs CPU in nvim and in Keel. The statusline
  spinner shown while a Claude session works redraws about 9 times a second: nvim 7 to 9%,
  Keel 3.6 to 3.9%. That cost belongs to the plugin, and it stops when the spinner stops.
- Idle with the full config and no spinner running is not measured yet.
- On 2026-12-16 the machine was busier. The build from before the floats work scrolled
  at 19.6 to 20.7% in the same sitting, against 18.4 to 19.9% for this one. Both sit
  near the limit that day; the 15.4% figure was a quieter machine.
- On 2026-12-29 the last Swift build and the Blood build ran in turns, twice each way.
  Started from a terminal: Swift 20.5 to 20.7%, Blood 18.4 to 19.5%. Started by macOS:
  Swift 20.7 to 22.0%, Blood 21.5 to 22.0%. So the two cost the same, and both are over
  the limit when macOS starts them on this machine. Memory was 118 to 120 MB for Swift.
- Glass is not measured against these limits. In one sitting, a flush while scrolling
  took 1.76 ms on average with glass and 1.70 ms without (3 runs each, headless). The
  extra work of see-through rows and blur falls on the window server, and that is not
  measured yet.

## Design

- All state is one value, the `App`, in one box. Every callback from macOS becomes an
  event. A handler takes the app out of its box, changes it and puts it back. AppKit
  often calls back while a handler runs; that event waits and is handled right after.
- What would start a nested event loop (a file panel, a quit, a menu's key) never runs
  inside a handler. The handler leaves an effect, carried out once the app is back.
- One thread. Pipes, timers and process exits arrive as dispatch sources on the main
  queue, and no read or write waits.
- `nvim --embed` with `ext_linegrid` and `ext_multigrid`.
- Each grid row is drawn once by CoreText into an opaque bitmap and held in a layer,
  keyed by a virtual line number. Rows are reused by content hash.
- On a scroll the row container shifts, and a critically damped spring slides it
  back. The display link runs only while something moves.
- Box, block and powerline glyphs are drawn by hand so they always fill the cell.
  Rounded corners are true quarter circles, so a float's cut can match them.
- A float has a plate, a shadow layer, the grid and a dim layer, in that order. The
  grid is masked to the border's shape. The plate is one pixel per cell: each border
  cell gets the background of the grids under it, top down, blended floats mixed in.
  A grid's background is the highlight most of its rows end in, so a cursor line or a
  statusline section never shows through as a stripe.
- Which floats cast a shadow is worked out again only when a grid moves, resizes,
  appears or hides. While a float shows, its plate is checked on each flush and redrawn
  only when a colour changed. With no float on screen the pass does nothing.
- Floats are drawn edge to edge, never trimmed. A blended row is a bitmap with alpha.
- Glass: rows are bitmaps with alpha, and cells in the default background stay clear.
  The view's own background is the colorscheme's at `keel_opacity`. Each grid is cut
  where a solid float above covers it, as nvim's compositor would leave only the float
  there; a blended float cuts nothing. A plate's colours carry alpha, so a cut-away edge
  over glass stays glass. A float's shadow is masked to fall only outside its shape.
- Blur uses two calls that are not public API, the ones terminals and macOS menus use:
  `CGSSetWindowBackgroundBlurRadius` for the desktop behind the window, and a
  `CABackdropLayer` with a Gaussian `CAFilter` under a blended float. Both are looked
  up by name at run time. When one is missing, nothing is blurred and nothing fails.
- Keel runs one fixed Lua script in nvim before the config. It reports the unsaved
  state through `rpcnotify` from `SafeState` and the buffer write and delete events,
  checked at once and never scheduled, so an idle nvim stays idle. When the command
  line closes it tells Keel to read the `vim.g.keel_*` values again. That one is
  scheduled, because the command runs after `CmdlineLeave`.

## Safety

Trust boundaries and what guards them:

- **Open events** can come from any app. `validate_path` accepts only local paths
  that exist, resolves them with `realpath`, and refuses control characters. A folder
  becomes a working directory. A file becomes one structured `nvim_cmd` argument, or
  one process argument. Paths never become part of a command string or a shell line.
  At most 32 paths per event.
- **Shell environment.** A Dock launch has no PATH. Keel runs the login shell once
  with a fixed command and reads `env -0` between two marks. The result stays in
  memory. It is never logged and never written to disk. Ten second limit, then the
  shell is killed and a fallback PATH is used.
- **Stored state** is recent folders, open folders, window frames and two colours.
  Another process can write the defaults file. Every folder is validated again when
  read, the lists are capped at 10 and 32, and colours are clamped. The unit tests
  feed the store hostile values in a scratch suite.
- Menus show stored recent folders without touching the disk, so a folder on a share
  that has gone away cannot hang them. A click checks the folder first.
- **Drag and drop** comes from any app. Only file URLs pass, at most 32, each through
  `validate_path`, the same as an open event.
- **nvim's RPC stream.** Grid sizes are capped. Out-of-range rows and regions are
  ignored. msgpack lengths cannot reserve more memory than the bytes present.
- No network. No URL scheme. No listening socket.

## Not in v1

No inline images. No remote or ssh nvim. No Lua API beyond `vim.g.keel` and the
`vim.g.keel_*` tunables. No session restore. No `$EDITOR` mode. No auto-update. No
notarisation; local build only. No other platforms. No horizontal trackpad
scroll.

## Done

Keel is the only nvim for five working days.

- Opening nvim in Rex to edit project code counts as going back.
- Commit messages, other tools' editor calls and ssh edits do not.
- Every fallback gets one line in `TRIAL.md` with the reason. The count does not reset.
- After day five, read the log and decide: ship, fix, or stop.

## Build and test

- Needs Blood 0.0.25, the version `package.blood` pins, and Apple's command line tools.
- `sh build.sh` builds `build/Keel.app`.
- `sh build.sh install` installs `~/Applications/Keel.app` and `~/.local/bin/keel`.
- `blood test` runs the unit tests alone. `blood check` and `blood lint` come back clean.
- `tests/run.sh` builds, runs the unit tests, then the headless snapshot cases. No
  window shows. `UPDATE=1 tests/run.sh` rewrites the golden pixel hashes; look at
  the PNGs in `/tmp/keel-tests` first.
- Keyboard feel, input methods, trackpad and the real window chrome are checked by
  hand. The tests cannot see them.
