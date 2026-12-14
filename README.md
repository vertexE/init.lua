# Neovim

Using a custom catppuccin theme with [Maple Mono](https://github.com/subframe7536/maple-font) font.

### Prerequisites

- install nvim, for macOS you can run `brew install neovim`
- ghostty theme [here](https://github.com/studio1804/ghostty-theme)
   
### Debugging

#### JS/TS

For node, install `js-debug-adapter`.

To use `pwa-chrome` and attach to a project, startup chrome 
in debug mode, such as 
```bash
/Applications/Google\ Chrome.app/Contents/MacOS/Google\ Chrome --remote-debugging-port=9222
```
Then you can attach to the running chrome session and put breakpoints in your code. 

#### Python

To debug python, dap-python comes with many defaults. To run
any module that imports relative, you must create an .nvim.lua file, e.g.
```lua
table.insert(require("dap").configurations.python, {
    type = "python",
    request = "launch",
    name = "Run Module",
    console = "integratedTerminal",
    module = "src.adapter.client", -- edit this to the module you are debugging
    cwd = "${workspaceFolder}",
    justMyCode = false,
})
```

### Setup

This setup requires `0.12.x` or above. Plugins are managed by `vim.pack`.
If you want to use dap, you will need debugger tools, such as
- [js-debug-adapter](https://github.com/microsoft/vscode-js-debug)
- [debugpy for python](https://github.com/microsoft/debugpy)
- [delve for golang](https://github.com/go-delve/delve)

### Plugins

```
-- multi-modules
nvim-mini/mini.nvim
folke/snacks.nvim

--- lsp
lewis6991/gitsigns.nvim
neovim/nvim-lspconfig
williamboman/mason.nvim
mason-org/mason-lspconfig.nvim
folke/lazydev.nvim
stevearc/conform.nvim
saghen/blink.cmp
rafamadriz/friendly-snippets
mrcjkb/rustaceanvim

--- support
hedyhli/outline.nvim
nvim-treesitter/nvim-treesitter-textobjects
nvim-treesitter/nvim-treesitter

--- colorscheme
catppuccin/nvim

--- debugger
rcarriga/nvim-dap-ui
nvim-neotest/nvim-nio
mfussenegger/nvim-dap
mfussenegger/nvim-dap-python
jbyuki/one-small-step-for-vimkind

--- dev tools/quality of life
mistweaverco/kulala.nvim
windwp/nvim-ts-autotag

--- AI
folke/sidekick.nvim
CopilotC-Nvim/CopilotChat.nvim
nvim-lua/plenary.nvim

--- personal
vertexE/fold.nvim
vertexE/multibuffer.nvim
vertexE/hacked.nvim
```

## Rex

Runs inside a [Rex](https://www.superlogical.com/rex) terminal (`$REX_BLOCK` set);
otherwise inert. Tab switching and agent alerts are Rex's own.

- The status split's `rex` section lists this session's other tabs, grouped by
  directory. It follows `rex events` (program status, foreground process, layout),
  so working agents pulse orange, blocked/failed pulse pink, done is purple.
- `<leader>am` picks a tab and sends a message with editor context.
- `<leader>ac` / `:RexTree` (visual) creates a worktree from HEAD + staged changes
  and opens a Rex tab running Claude on the selection.
- `:RexTreeApply`, `:RexTreeDiff`, `:RexTreeRemove [id]` act on an open
  worktree tab (prompting when there are several).

## Spotify

Requires macOS Keychain, `curl`, Spotify Premium, and Neovim with `vim.net.request`
and `vim.async.run` / `vim.async.await`.

Create a Spotify developer app with Web API enabled. Register redirect URI
`http://127.0.0.1:8888/callback` and add your Spotify account to its user allowlist.
Export credentials before launching Neovim:

```sh
export SPOTIFY_CLIENT_ID="$(security find-generic-password -s nvim.spotify.credentials -a client-id -w)"                                                         
export SPOTIFY_CLIENT_SECRET="$(security find-generic-password -s nvim.spotify.credentials -a client-secret -w)"                                                 
```

Run `:SpotifyLogin` to authorize through browser. Refresh token persists in macOS
Keychain under service `nvim.spotify`, account matching client ID. Access token
stays in memory and refreshes automatically. Expired/revoked authorization needs
`:SpotifyLogin` again; browser never opens automatically.

`<leader>S` opens status panel: Spotify shows `login`, `idle`, or track/artist with
rounded progress bar and time. Progress updates locally each second while playing;
API polls every 10 seconds while panel remains open, plus focus/control/track-end
refreshes. `<leader>sp` toggles play/pause; `<leader>sn` skips next track. Controls
target an existing Spotify playback device.

Current `vim.net.request` exposes body only. Client handles Spotify JSON error
statuses and waits 60 seconds on rate limits; exact `Retry-After` is unavailable.

## Claude

### claude CLI hooks for statusline

Add the following to your `$HOME/.claude/settings.json`. This enables
statusline updates to inform the user of claude's status. If you have multiple
claude sessions running at once, this won't really work.

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [
          {
            "type": "command",
            "command": "echo PROMPT > ~/.claude.status"
          }
        ]
      }
    ],
    "PermissionRequest": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "echo PROMPT > ~/.claude.status"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "echo WORKING > ~/.claude.status"
          }
        ]
      }
    ],
    "Stop": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "echo COMPLETE > ~/.claude.status"
          }
        ]
      }
    ]
  }
}
```
