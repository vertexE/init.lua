# Neovim

Using a custom rose pine theme with [Commit Mono](https://commitmono.com/) font.

### Appearance

running: `zellij,nvim,claude,lazygit`

<img width="1512" height="982" alt="image" src="https://github.com/user-attachments/assets/cd348ebb-e9fd-47a8-a4e2-8c87355ce46f" />


### Prerequisites

- install nvim, for macOS you can run `brew install neovim`
- ghostty as terminal
   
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

#### Presentations

custom markdown based presentations. To support mermaid diagrams, you need to install the mermaid cli

```bash
npm install -g @mermaid-js/mermaid-cli

```

`:Present` starts from the slide under the cursor. `<C-n>`/`<C-p>` move between slides and `q` quits.

- `---` on its own line separates slides
- `%%` at the start of a line is a comment, hidden while presenting
- a heading at the top of a slide becomes its header

Images and diagrams don't render inside Zellij, so present from Ghostty directly.

### Plugins

Editing and UI
- folke/snacks.nvim: picker, images, input, status column
- nvim-mini/mini.nvim
- bassamsdata/namu.nvim
- folke/twilight.nvim
- vertexE/fold.nvim, vertexE/multibuffer.nvim, vertexE/hacked.nvim
- rose-pine/neovim

Markdown
- meanderingprogrammer/render-markdown.nvim
- obsidian-nvim/obsidian.nvim

Git and diff
- lewis6991/gitsigns.nvim
- esmuellert/codediff.nvim

LSP, completion and formatting
- neovim/nvim-lspconfig
- williamboman/mason.nvim
- mason-org/mason-lspconfig.nvim
- folke/lazydev.nvim
- stevearc/conform.nvim
- saghen/blink.cmp (pinned to 1.x)
- rafamadriz/friendly-snippets
- mrcjkb/rustaceanvim (pinned to v6)

Treesitter
- romus204/tree-sitter-manager.nvim
- windwp/nvim-ts-autotag

Debugging
- rcarriga/nvim-dap-ui
- mfussenegger/nvim-dap
- mfussenegger/nvim-dap-python
- nvim-neotest/nvim-nio
- jbyuki/one-small-step-for-vimkind

Other
- dstein64/vim-startuptime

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

