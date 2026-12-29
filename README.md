# Keel

A native macOS window for Neovim. nvim draws everything inside it, and every setting
comes from your nvim config. Keel adds what a terminal can't:

- **Smooth scrolling.** Every window glides, floats included.
- **Floats with shape.** A rounded border gives a truly round float, with a shadow that
  follows it.
- **Quiet focus.** Splits without the cursor dim a little.
- **Glass, if you want it.** A see-through background, with or without blur.
- **Projects as tabs.** One window per folder, in native macOS tabs. They come back at
  the next launch.

![Two splits and a rounded float in Keel](docs/keel.png)

Keel is written entirely in [Blood](https://github.com/anomalyco/blood). It calls AppKit,
CoreText and QuartzCore directly, with no C, Objective-C or Swift in between.

It is a personal daily driver and still on trial, so expect rough edges.

## Install

There is no download yet. You build it, on a Mac with Apple silicon and macOS 15 or newer.
You need:

- Neovim. Keel is tested with 0.13.
- Blood 0.0.25. It is pre-1.0 and changes between releases, so the version is pinned.
- Apple's command line tools: `xcode-select --install`

```sh
git clone https://github.com/rashedInt32/keel
cd keel
sh build.sh install
```

That puts `Keel.app` in `~/Applications` and the `keel` command in `~/.local/bin`.

## Use

```sh
keel              # the current folder
keel src/a.ts     # that file, in the current folder's window
```

Cmd+O opens a folder, Cmd+T opens one in a tab, and Cmd+S saves. Any Cmd key Keel does not
use goes to nvim as `<D-x>`. Option is always Meta.

## Settings

All of them go in your nvim config. `vim.g.keel` is `true` before it runs.

```lua
vim.o.guifont = "JetBrainsMono Nerd Font:h20"
vim.o.linespace = 2

if vim.g.keel then
  vim.g.keel_opacity = 0.9 -- 0.5 to 1; below 1 the desktop shows through
  vim.g.keel_blur = 16     -- 0 to 30
  vim.g.keel_dim = 0.25    -- 0 to 0.8, or false
end
```

Try one live with `:let g:keel_opacity = 0.8`. [SPEC.md](SPEC.md#settings-all-in-the-nvim-config)
lists the rest, and explains how Keel behaves and why.

## Develop

```sh
blood test      # unit tests
tests/run.sh    # build, unit tests, then headless pixel tests
```

The pixel tests compare hashes, so they need JetBrainsMono Nerd Font. Another macOS
version may draw text differently and fail them.

## Licence

[MIT](LICENSE)
