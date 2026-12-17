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

## Zellij

Runs inside a [Zellij](https://zellij.dev) session (0.46+); otherwise only warns.

- `<C-t>` lists every tab with its panes; agents show the status they report over
  OSC 7501. Enter goes to the tab or pane. Worktree agent tabs get a green tree icon.
- On a worktree agent tab, `<C-a>` applies its commit (3-way), `<C-d>` diffs it
  against the working tree, and `<C-x>` closes the tab and removes the worktree.
- `:ZellijNew [name]` opens a tab and `:ZellijRename [name]` renames the current one;
  both prompt when no name is given.
- `<leader>ac` / `:ZellijTree` (visual) creates a worktree from HEAD + staged changes
  and runs Claude on the selection in a new background tab.
- `<leader>am` picks an agent and sends it every code comment with editor context.
- The status split's `zellij` section shows the same tabs and panes.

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
