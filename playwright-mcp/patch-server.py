#!/usr/bin/env python3
"""Patch the installed playwright-core so Playwright MCP --extension mode never
raises Chrome and never leaves blank tabs.

1. _openConnectPageInBrowser: instead of launching the Chrome executable with the
   extension's connect.html (macOS activates Chrome on any external "open URL"),
   hand the URL to launcher.js, which opens it as a background tab from inside
   Chrome through its own extension connection.
2. browser_tabs list: don't create an about:blank tab when there are no tabs.
3. newTab: reuse the session's initial blank tab instead of leaving it behind.
4. Emulate focus in every attached tab so hidden background tabs aren't throttled.

Always rebuilds from coreBundle.js.orig; a missing anchor raises.
Re-run after any `npm install` in this folder.
"""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
BUNDLE = os.path.join(HERE, "node_modules/playwright-core/lib/coreBundle.js")

PATCHES = [
    (
        "/*tomer-patch:launcher*/",
        "        const href = url3.toString();\n",
        """        const href = url3.toString();/*tomer-patch:launcher*/
        {
          const sockPath = require("path").join(require("os").homedir(), ".local/state/playwright-launcher/launcher.sock");
          const reply = await new Promise((resolve) => {
            const sock = require("net").createConnection(sockPath);
            let buf = "";
            sock.setTimeout(40000, () => { sock.destroy(); resolve({ success: false, error: "launcher timeout" }); });
            sock.on("connect", () => sock.write(JSON.stringify({ url: href }) + "\\n"));
            sock.on("data", (d) => { buf += d; });
            sock.on("end", () => { try { resolve(JSON.parse(buf.trim())); } catch (e) { resolve({ success: false, error: "bad launcher reply" }); } });
            sock.on("error", (e) => resolve({ success: false, error: e.message }));
          });
          if (reply.success)
            return;
          throw new Error(`Playwright launcher (com.tomer.playwright-launcher) failed: ${reply.error}. Check ~/.local/state/playwright-launcher/launcher.log`);
        }
""",
    ),
    (
        "/*tomer-patch:list*/",
        """          case "list": {
            await context.ensureTab();
            break;
          }""",
        """          case "list": {/*tomer-patch:list*/
            await context.ensureBrowserContext();
            break;
          }""",
    ),
    (
        "/*tomer-patch:reuse-blank*/",
        """      async newTab(isolatedContext) {
        const browserContext = await this.ensureBrowserContext(isolatedContext);
        const page = await browserContext.newPage();
        this._setCurrentTab(this._tabs.find((t) => t.page === page));
        return this._currentTab;
      }""",
        """      async newTab(isolatedContext) {/*tomer-patch:reuse-blank*/
        const browserContext = await this.ensureBrowserContext(isolatedContext);
        // Reuse the session's initial blank tab (the extension's reused connect page)
        // instead of leaving it behind.
        const blank = this._tabs.find((t) => !t.__tomerUsed && t.page.context() === browserContext && t.page.url() === "about:blank");
        if (blank) {
          blank.__tomerUsed = true;
          this._setCurrentTab(blank);
          return blank;
        }
        const page = await browserContext.newPage();
        this._setCurrentTab(this._tabs.find((t) => t.page === page));
        if (this._currentTab)
          this._currentTab.__tomerUsed = true;
        return this._currentTab;
      }""",
    ),
    (
        "/*tomer-patch:focus-emulation*/",
        """async _attachTab(tabId) {
        const existing = this._tabSessions.get(tabId);
        if (existing)
          return existing;
        await this._extension.send("chrome.debugger.attach", [{ tabId }, "1.3"]);
        const result2 = await this._extension.send("chrome.debugger.sendCommand", [{ tabId }, "Target.getTargetInfo"]);""",
        """async _attachTab(tabId) {/*tomer-patch:focus-emulation*/
        // Background tabs are hidden, so Chrome throttles them (no animation frames,
        // dropped input) and actions time out. Emulate focus in every attached tab
        // (same fix as the unmerged microsoft/playwright#43658), and share a pending
        // attach instead of failing on a concurrent one.
        const existing = this._tabSessions.get(tabId);
        if (existing)
          return existing;
        this._tomerPendingAttach ??= new Map();
        const pending = this._tomerPendingAttach.get(tabId);
        if (pending)
          return pending;
        const attach = this._tomerAttachTab(tabId).finally(() => this._tomerPendingAttach.delete(tabId));
        this._tomerPendingAttach.set(tabId, attach);
        return attach;
      }
      async _tomerAttachTab(tabId) {
        await this._extension.send("chrome.debugger.attach", [{ tabId }, "1.3"]);
        const result2 = await this._extension.send("chrome.debugger.sendCommand", [{ tabId }, "Target.getTargetInfo"]);
        await this._extension.send("chrome.debugger.sendCommand", [{ tabId }, "Emulation.setFocusEmulationEnabled", { enabled: true }]).catch(() => {});""",
    ),
]


def main():
    bak = BUNDLE + ".orig"
    if not os.path.exists(bak):
        os.rename(BUNDLE, bak)
    s = open(bak).read()   # always patch from the pristine bundle
    changed = False
    for marker, anchor, repl in PATCHES:
        if marker in s:
            print("already applied:", marker)
            continue
        if s.count(anchor) != 1:
            sys.exit(f"anchor for {marker} found {s.count(anchor)} times; not patching")
        s = s.replace(anchor, repl)
        changed = True
        print("applied:", marker)
    open(BUNDLE, "w").write(s)


if __name__ == "__main__":
    main()
