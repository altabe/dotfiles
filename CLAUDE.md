# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This is a personal dotfiles repository managed with [GNU Stow](https://www.gnu.org/software/stow/). Each top-level directory is a "stow package" that mirrors the home directory structure.

## Stow Commands

```bash
# Symlink a single app's config to ~
stow <app-name> -t ~

# Symlink all configs to ~
stow * -t ~
```

## Repository Structure

Each directory is a stow package — its contents get symlinked relative to `~`:

- **zsh/** — Shell config (`.zshrc`, `.zsh.alias`). Sources oh-my-posh and fzf.
- **nvim/** — Neovim config at `.config/nvim/`. Based on kickstart.nvim, uses lazy.nvim plugin manager. Has a `nvim.backup/` variant for different environments.
- **tmux/** — Tmux config (`.tmux.conf`). Prefix is `C-a`. Vi copy-mode keys.
- **kitty/** — Kitty terminal config at `.config/kitty/`. Custom kitten hint mappings for regex-based text selection.
- **omp/** — Oh My Posh prompt theme at `.config/omp/`. TOML config with Catppuccin palette.
- **git/** — `.gitconfig` plus delta's Catppuccin theme at `.config/delta/`. delta is the default pager; difftastic is opt-in via `git dft`.
- **lazygit/** — lazygit config at `.config/lazygit/`. lazygit's default path on macOS is `~/Library/Application Support/lazygit`, so `.zshrc` exports `LG_CONFIG_FILE` to point here.
- **launchd/** — LaunchAgents at `Library/LaunchAgents/`. `com.personal.claude-keepalive` runs `tmux/.config/tmux/claude-keepalive.sh` at login and every 10 min to resume kept Claude sessions in tmux (including delegates from `~/personal/delegates.csv`, grouped in `d-<parent>` tmux sessions), then `delegate.py tick` (queued messages, closes, weekly sweep). Load with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<plist>`.
- **Remote Control watchdog** — `tmux/.config/tmux/rc-watchdog.sh`, started by `.tmux.conf` (`run-shell -b`), keeps every Claude Code session in tmux connected to Remote Control: when a session's bridge id is missing or a "Remote Control disconnected" line appears, it `/exit`s the session and resumes it by ID in the same tmux session/window (helpers: `rc-session.py`, `claude-lib.sh`; details in the script header). Recovery steps if the main session is still unreachable: `~/personal/revive-main.md`.
- **hammerspoon/** — Hammerspoon config (`.hammerspoon/init.lua`). Alt-Tab switches windows on the current space (no previews); tapping Shift while Alt is held steps back. Keys must be bound with `hs.hotkey`, not an `hs.eventtap` keyDown tap: when Secure Input is on (loginwindow often leaves it stuck after unlocking), event taps only see modifier changes. `secureinput` shows which process holds it.
- **keychron/** — Keychron K8 HE keymap export at `.config/keychron/k8-he.json`, for re-importing via launcher.keychron.com (Keymap → Import) when the keyboard resets its layout. Layer 2 (Windows): CapsLock → Esc, Insert → CapsLock.
- **claude/** — Claude Code skills at `.claude/skills/` (also used by Cursor via `~/.cursor/skills` symlink). Also tracks `.claude/settings.local.json` (not auto-stowed — use `stow claude -t ~ --adopt` to link it).

## Neovim Config Architecture

Entry point: `nvim/.config/nvim/init.lua` — sets leader to Space, detects remote environments (SSH/tmux) for performance tuning, then loads:
- `lua/config/options.lua` — Vim options
- `lua/config/keymaps.lua` — Key bindings
- `lua/config/lazy.lua` — lazy.nvim setup; selectively imports from `lua/plugins/` (colorscheme, telescope, treesitter, lsp, nvim-cmp are active; others disabled for remote perf)

Individual plugin configs live in `lua/plugins/<name>.lua`.

## Conventions

- Catppuccin theme is used across kitty, nvim, and omp
- Aliases use short forms: `nv` (nvim), `lg` (lazygit), `ta`/`tn`/`tk`/`tl` (tmux)

- Python aliases default to python3/pip3
