# Patched Playwright MCP (extension mode, Tomer's Chrome)

Goal: agents drive Tomer's real Chrome with no focus stealing and no leftover blank tabs.

- `node_modules/@playwright/mcp` 0.0.86, pinned. `patch-server.py` patches playwright-core (always from `coreBundle.js.orig`; re-run after any `npm install`; setup.sh does it):
  1. Connect page: handed to `launcher.js` instead of launching Chrome (on macOS any external open-URL request raises Chrome).
  2. `browser_tabs list` doesn't create about:blank.
  3. `newTab` reuses the session's initial blank tab.
  4. Focus emulation in every attached tab, so hidden background tabs aren't throttled.
- `launcher.js`: launchd agent `com.tomer.playwright-launcher` (~/Library/LaunchAgents). Holds one connection to the store Playwright Extension and opens session connect pages as background tabs from inside Chrome. It connects itself (the only possible raise) once per Chrome run, only when Chrome is frontmost, Tomer has been idle 2+ min, or the screen is locked, unless a session needs it right away. Log: ~/.local/state/playwright-launcher/launcher.log
- ~/.claude.json `playwright` server: node .../@playwright/mcp/cli.js --extension --output-dir <dir> --allow-unrestricted-file-access, env PLAYWRIGHT_MCP_BACKGROUND=true + PLAYWRIGHT_MCP_EXTENSION_TOKEN.

## Setup on a Mac

1. Install the Playwright Extension in Chrome (Chrome Web Store id mmlmfjhmonkocbjadbfplnigmagldckm) and copy the token its page shows.
2. Run `./setup.sh` from this folder. It runs `npm ci`, patches playwright-core, (re)adds the user-scope `playwright` MCP server pointing here, and installs the launcher LaunchAgent. It reuses the token already in ~/.claude.json, or asks for it (or takes env PLAYWRIGHT_MCP_EXTENSION_TOKEN). The token is never stored in the repo.
3. Restart Claude Code sessions.

Re-run `./setup.sh` after pulling changes here.
