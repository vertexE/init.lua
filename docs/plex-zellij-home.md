# Plex: Zellij-hosted, home-tab model

## Goal

Flip the nesting. Today nvim hosts Zellij: Plex attaches to a fixed `nvim-mux` session inside a
ToggleTerm tab, and the tabline lists directories and processes. The new model:

- Zellij is the outer process. nvim runs in **tab 1, the "home" tab**.
- Plex switches Zellij tabs directly (`zellij action go-to-tab-by-id` / `focus-pane-id`). No embedded terminal.
- A Zellij keybind returns to the home tab from anywhere.
- The directory and process list moves from the tabline into the **status split** (LHS, `lua/ui/status.lua`).
- tmux support and the Plex tabline are removed. The tabline stays hidden (`showtabline = 0` is already in `lua/settings.lua`).

## 1. Remove tmux

- Delete `lua/plex/tmux.lua` and `tests/plex_tmux.lua`.
- `lua/plex/init.lua`: drop the `opts.strategy` option, the `zellij|tmux` assert, and the
  "strategy cannot change" assert. Require `plex.zellij` directly. You can keep the `strategy` table
  internally for test injection, but stop exposing it as an option.

## 2. Remove the embedded terminal (ToggleTerm)

Zellij is no longer launched by nvim, so remove from `lua/plex/init.lua`:

- `spawn_terminal`, `wait_for_client`, `ensure_terminal`, the `terminal` state, and the `other_clients`
  "close other clients" guard.
- The `toggleterm.setup` call, the `<C-q>` hide mapping, and the `jobstop` in `VimLeavePre`.
- `M.prepare()`'s fallback that spawns a terminal when `panes` fails.

Also drop `akinsho/toggleterm.nvim` from `init.lua`. The `toggleterm` filetype checks in
`lua/ui/statusline.lua` and `lua/plugins/mini.lua` become dead code; remove them if nothing else uses
ToggleTerm.

**Detect the host session.** `lua/plex/zellij.lua` hardcodes `session = "nvim-mux"`. Change it to:

- `session_name()` returns `vim.env.ZELLIJ_SESSION_NAME`.
- `home_pane()` returns `tonumber(vim.env.ZELLIJ_PANE_ID)`, which is nvim's own pane.
- Remove `attach_command()`.
- `M.setup()` in `plex/init.lua` does nothing (or warns once) when `$ZELLIJ` is unset, so nvim
  still works outside Zellij. Guard `open_tab`, `message`, `PlexNew`, and the monitor the same way.

## 3. Tab switching

- `M.open_tab(tab)` becomes: `zellij.focus(tab, cb)`. No open/focus/startinsert steps.
- Simplify `zellij.focus`: call `go-to-tab-by-id`, then `focus-pane-id` for the chosen pane. The
  "CLI client vs attached client" workaround and the single-client checks existed because nvim was a
  separate CLI client of an embedded session. Running `zellij action` from inside the session's own
  pane targets the user's client, so the retry and verify loop should go away. Confirm this with
  multiple clients attached before deleting it.
- `zellij.clients()` is now only needed for "which pane is the user looking at" (notifications, see §5).
  Keep it for that.
- `new_tab` creates the tab directly with `new-tab --cwd <dir> --no-focus`. No `ensure_terminal`.

**Exclude home.** In `zellij.panes()` (or `panes.select_tabs`), drop the tab whose pane id equals
`home_pane()` so nvim never lists itself.

## 4. Zellij config: home tab and return shortcut

In `~/.config/zellij/`:

- Add `layouts/plex.kdl` with the first tab named `home` running `nvim`, then start sessions with
  `zellij --layout plex`. For example:

  ```kdl
  layout {
      tab name="home" focus=true {
          pane command="nvim"
      }
  }
  ```

- Add a keybind that works in locked (the resting mode) and normal mode, from any tab:

  ```kdl
  bind "Alt Space" { GoToTab 1; }
  ```

  It lives in `shared_among "normal" "locked"`. Zellij 0.46 has no `GoToTabName` keybind action (only
  the `go-to-tab-name` CLI action), so the binding is positional. Avoid `Alt i` (MoveTab) on the home tab.

- Tab 1 must stay home. `PlexNew` creates tabs with `--no-focus`, which appends them, so this holds.

## 5. Notifications

`notify.start` suppresses alerts for the pane the user is looking at, using
`is_terminal_focused()` and `clients()`. Under the new model:

- Remove `is_terminal_focused`. Always query `clients()` and treat each client's focused pane as active.
- `vim.notify` only shows when the user is on the home tab. When they are elsewhere, the `afplay` sound
  is the only signal. Options, from simplest: (a) accept this, since the status split shows
  attention state on return; (b) also rename the Zellij tab or ring a bell; (c) send a Zellij-side
  notification later. Start with (a).
- Skip `home_pane()` when processing attention.

## 6. Move the directory list into the status split

Delete `lua/ui/tabline.lua` and its `setup()` call in `init.lua`. Its logic moves as follows:

| From `ui/tabline.lua` | To |
| --- | --- |
| `highlights()`, `blend`, pulse groups `Tab*Pulse0..30` | `lua/plex/ui.lua` (`highlights()`), renamed `Plex*` |
| `process()` (icon, colour, active, needs, state) | `lua/plex/ui.lua` |
| grouping tabs by `cwd` (in `setup`'s subscriber) | `lua/plex/ui.lua`, which also caches `groups` |
| `segment()` / `render()` (tabline string) | replaced by `rows(width)`, which returns vlines the way `spotify.ui.rows` does |
| popup (`open`, `draw_popup`, `choose`, `,t`, `<leader>n..a`) | `lua/plex/picker.lua` |
| 50 ms pulse timer | `lua/plex/ui.lua`, which fires `User PlexPulse` |

**Status split** (`lua/ui/status.lua`):

- Add a `plex` group (title `   plex`) between `editing` and spotify, or wherever you want it.
  Each row is `<directory> - <icons…>`, one icon per tab (agent `󰫢`, lazygit, shell), coloured by
  attention state. Show `No Plex tabs` when the list is empty.
- Subscribe through `plex.subscribe_tabs` → `plex.ui` → `User PlexChanged` → `draw()`.
- On `User PlexPulse`, redraw only the plex rows, as `draw_progress` does for spotify. A full
  `draw()` every 50 ms is too expensive. Record `state.plex_row` and the plex row count when drawing.
- Width is 32 content cells, so truncate long directory names (`strcharpart` with `…`).

**Picker** (`<C-t>` in `lua/keymaps.lua`, now `require("plex.picker").open()`):

- The status window bounces focus away on `WinEnter`, so the picker stays a float, as it is now.
  Anchor it to the selected directory's row in the status split (`relative = "win"`, `win = state.winr`,
  `col = WIDTH`). If the split is closed, anchor it at the editor's top left.
- `j`/`k` (instead of `h`/`l`) move between directories, and the status split highlights the selected
  row. Keep `<leader>{n,e,i,o,t,s,r,a}`, `<CR>`, `,t` (tag), and `<Esc>`/`q`/`<C-t>` to close.
- `status.lua` needs a small accessor (for example `M.plex_anchor(index)` → `{ win, row }`) so the
  picker can position itself without knowing the layout.

## 7. Tests and scripts

- `tests/zellij.lua`: replace the `nvim-mux` expectations with `ZELLIJ_SESSION_NAME`. Remove the
  attach and multi-client focus cases. Add a home-pane exclusion case and an "outside Zellij → no-op" case.
- `tests/status.lua`: cover the plex section rendering and the pulse-only partial redraw.
- `scripts/plex-display-bench.lua` requires `ui.tabline`. Point it at `plex.ui` or delete it.

## Order of work

1. Zellij layout and home keybind (works with no nvim changes).
2. Session detection, home exclusion, simplified focus/new-tab. Delete ToggleTerm and tmux.
3. Add `plex/ui.lua`, the status split section, and the picker. Delete `ui/tabline.lua`.
4. Notifications cleanup. Tests.
