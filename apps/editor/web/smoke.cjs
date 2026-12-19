// Self-contained browser smoke test for the Loomis editor.
//
// Uses the Chrome DevTools Protocol directly with Node's built-in WebSocket/fetch, so it has
// no Playwright/Puppeteer dependency. Start a static server for zig-out/editor-web first:
//
//   python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
//   LOOMIS_URL=http://127.0.0.1:8787/index.html node apps/editor/web/smoke.cjs
//
// Optional: CHROME_PATH selects the Chromium/Chrome executable, LOOMIS_SHOT_DIR chooses where
// screenshots are written (default: current directory).

const { spawn } = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");

const url = process.env.LOOMIS_URL || "http://127.0.0.1:8787/index.html";
const outDir = process.env.LOOMIS_SHOT_DIR || ".";
const chromePath = process.env.CHROME_PATH || "/usr/bin/google-chrome";
const debugPort = Number(process.env.LOOMIS_CDP_PORT || 9337);

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function getJson(port, route) {
  return new Promise((resolve, reject) => {
    http
      .get({ host: "127.0.0.1", port, path: route }, (res) => {
        let data = "";
        res.on("data", (chunk) => (data += chunk));
        res.on("end", () => {
          try {
            resolve(JSON.parse(data));
          } catch (error) {
            reject(error);
          }
        });
      })
      .on("error", reject);
  });
}

async function waitForChrome(port, timeoutMs = 15000) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    try {
      const list = await getJson(port, "/json/list");
      const page = list.find((item) => item.type === "page");
      if (page && page.webSocketDebuggerUrl) return page;
    } catch {
      // Browser is still starting.
    }
    await sleep(100);
  }
  throw new Error("timed out waiting for Chrome DevTools");
}

class Cdp {
  constructor(socket) {
    this.socket = socket;
    this.nextId = 1;
    this.pending = new Map();
    this.events = [];
    socket.addEventListener("message", (event) => {
      const message = JSON.parse(event.data);
      if (message.id) {
        const entry = this.pending.get(message.id);
        if (!entry) return;
        this.pending.delete(message.id);
        if (message.error) entry.reject(new Error(`${message.error.message}`));
        else entry.resolve(message.result);
      } else if (message.method) {
        this.events.push(message);
      }
    });
  }

  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.socket.send(JSON.stringify({ id, method, params }));
    });
  }

  async evaluate(expression) {
    const result = await this.send("Runtime.evaluate", {
      expression,
      returnByValue: true,
      awaitPromise: true,
    });
    if (result.exceptionDetails) {
      throw new Error(
        `evaluate failed: ${result.exceptionDetails.text || JSON.stringify(result.exceptionDetails)}`,
      );
    }
    return result.result.value;
  }
}

async function connectPage(wsUrl) {
  const socket = new WebSocket(wsUrl);
  await new Promise((resolve, reject) => {
    socket.addEventListener("open", resolve, { once: true });
    socket.addEventListener("error", (event) => reject(new Error(`websocket error ${event.type}`)), {
      once: true,
    });
  });
  return new Cdp(socket);
}

(async () => {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "loomis-editor-smoke-"));
  const chrome = spawn(
    chromePath,
    [
      "--headless=new",
      "--no-sandbox",
      "--disable-dev-shm-usage",
      "--use-gl=angle",
      "--use-angle=swiftshader",
      "--enable-webgl",
      "--ignore-gpu-blocklist",
      "--enable-unsafe-swiftshader",
      "--window-size=1280,800",
      `--remote-debugging-port=${debugPort}`,
      `--user-data-dir=${profile}`,
      "about:blank",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  let chromeStderr = "";
  chrome.stderr.on("data", (chunk) => (chromeStderr += chunk.toString()));

  const errors = [];
  const checks = [];
  const check = (condition, message) => {
    checks.push({ ok: Boolean(condition), message });
    if (!condition) errors.push(message);
  };

  let cdp = null;
  try {
    const page = await waitForChrome(debugPort);
    cdp = await connectPage(page.webSocketDebuggerUrl);
    await cdp.send("Page.enable");
    await cdp.send("Runtime.enable");
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 1280,
      height: 800,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await cdp.send("Page.navigate", { url });

    const waitForState = async (timeoutMs = 15000) => {
      const started = Date.now();
      while (Date.now() - started < timeoutMs) {
        const state = await cdp.evaluate(
          "window.__loomisEditor && window.__loomisEditor.state ? window.__loomisEditor.state() : null",
        );
        if (state) return state;
        await sleep(100);
      }
      const diagnostics = await cdp.evaluate(
        "JSON.stringify({href: location.href, ready: document.readyState, status: document.getElementById('status') ? document.getElementById('status').textContent : '', editor: typeof window.__loomisEditor})",
      );
      const runtimeErrors = cdp.events
        .filter((event) => event.method === "Runtime.exceptionThrown" || (event.method === "Runtime.consoleAPICalled" && event.params.type === "error"))
        .map((event) => JSON.stringify(event.params));
      throw new Error(`editor state not ready; diagnostics=${diagnostics}; console=${runtimeErrors.join(" | ")}`);
    };

    const state = () => cdp.evaluate("window.__loomisEditor.state()");
    const frames = () => cdp.evaluate("window.__loomisEditor.frames");

    const mouse = async (type, x, y, extra = {}) => {
      await cdp.send("Input.dispatchMouseEvent", {
        type,
        x,
        y,
        button: type === "mouseMoved" ? "none" : "left",
        buttons: type === "mousePressed" ? 1 : 0,
        clickCount: type === "mousePressed" || type === "mouseReleased" ? 1 : 0,
        ...extra,
      });
    };
    const click = async (x, y) => {
      await mouse("mouseMoved", x, y);
      await mouse("mousePressed", x, y);
      await mouse("mouseReleased", x, y);
      await sleep(90);
    };
    const shortcut = async (key, code, modifiers = 0) => {
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyDown",
        key,
        code,
        modifiers,
        windowsVirtualKeyCode: key.toUpperCase().charCodeAt(0),
        nativeVirtualKeyCode: key.toUpperCase().charCodeAt(0),
      });
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyUp",
        key,
        code,
        modifiers,
        windowsVirtualKeyCode: key.toUpperCase().charCodeAt(0),
        nativeVirtualKeyCode: key.toUpperCase().charCodeAt(0),
      });
      await sleep(50);
    };
    const pressEnter = async () => {
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyDown",
        key: "Enter",
        code: "Enter",
        windowsVirtualKeyCode: 13,
        nativeVirtualKeyCode: 13,
      });
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyUp",
        key: "Enter",
        code: "Enter",
        windowsVirtualKeyCode: 13,
        nativeVirtualKeyCode: 13,
      });
      await sleep(70);
    };
    const selectAllAndType = async (text) => {
      await shortcut("a", "KeyA", 2);
      for (const character of text) {
        const isSpace = character === " ";
        await cdp.send("Input.dispatchKeyEvent", {
          type: "keyDown",
          key: character,
          code: isSpace ? "Space" : `Key${character.toUpperCase()}`,
          text: character,
          unmodifiedText: character,
          windowsVirtualKeyCode: character.toUpperCase().charCodeAt(0),
          nativeVirtualKeyCode: character.toUpperCase().charCodeAt(0),
        });
        await cdp.send("Input.dispatchKeyEvent", {
          type: "keyUp",
          key: character,
          code: isSpace ? "Space" : `Key${character.toUpperCase()}`,
          windowsVirtualKeyCode: character.toUpperCase().charCodeAt(0),
          nativeVirtualKeyCode: character.toUpperCase().charCodeAt(0),
        });
      }
      await sleep(70);
    };
    const screenshot = async (name) => {
      const result = await cdp.send("Page.captureScreenshot", { format: "png" });
      fs.writeFileSync(path.join(outDir, name), Buffer.from(result.data, "base64"));
    };

    let current = await waitForState();
    await sleep(250);
    check(
      (await cdp.evaluate("document.querySelectorAll('input,textarea,select,button').length")) === 0,
      "no DOM-rendered controls",
    );
    check(current.nodes === 6, `6 authored nodes (got ${current.nodes})`);
    check(current.selected === -1, `no initial selection (got ${current.selected})`);
    check(current.meshesDrawn > 0, `real RHI viewport drew meshes (${current.meshesDrawn})`);
    await screenshot("editor-desktop-initial.png");

    // Event-driven idle: no new animation frames while nothing changes.
    const idleA = await frames();
    await sleep(450);
    const idleB = await frames();
    check(idleA === idleB, `idle edit produces no redraw frames (${idleA} -> ${idleB})`);

    // Select the Crate row in the scene graph and edit its name via the inspector.
    await click(120, 192);
    current = await state();
    check(current.selected === 3 && current.name === "Crate", `row click selects Crate (${JSON.stringify(current)})`);

    await click(1120, 132);
    await selectAllAndType("Crate Renamed");
    await pressEnter();
    current = await state();
    check(current.name === "Crate Renamed", `inspector rename commits (${JSON.stringify(current)})`);
    check(current.dirty && current.canUndo, `rename marks dirty and builds history (${JSON.stringify(current)})`);

    // Edit transform X, verify preview world updated the authored value, then undo/redo.
    await click(1066, 279);
    await selectAllAndType("3.5");
    await pressEnter();
    current = await state();
    check(Math.abs(current.selectedX - 3.5) < 0.001, `transform edit updates authored preview (${JSON.stringify(current)})`);
    check(current.meshesDrawn > 0, `real RHI viewport still draws after edit (${JSON.stringify(current)})`);
    await click(1147, 22); // Undo
    current = await state();
    check(Math.abs(current.selectedX) < 0.001, `undo restores transform (${JSON.stringify(current)})`);
    await click(1201, 22); // Redo
    current = await state();
    check(Math.abs(current.selectedX - 3.5) < 0.001, `redo reapplies transform (${JSON.stringify(current)})`);
    await screenshot("editor-desktop-edited.png");

    // Tools tab + Rotate gizmo.
    await click(982, 66);
    await click(1069, 197);
    current = await state();
    check(current.gizmo === 2, `rotate gizmo selected (${JSON.stringify(current)})`);

    // Add a cube, then delete the selected cube; undo restores it.
    await click(60, 750);
    current = await state();
    check(current.nodes === 7 && current.name === "Cube 2", `add cube creates and selects new node (${JSON.stringify(current)})`);
    await click(178, 750);
    current = await state();
    check(current.nodes === 6, `delete removes selected node (${JSON.stringify(current)})`);
    await click(1147, 22);
    current = await state();
    check(current.nodes === 7, `undo restores deleted node (${JSON.stringify(current)})`);

    // File tab: save writes through the session (in-memory on web) and clears dirty.
    await click(1237, 66);
    await click(976, 135);
    current = await state();
    check(!current.dirty, `save clears dirty flag (${JSON.stringify(current)})`);
    check(current.status.includes("Saved scene"), `save reports session status (${current.status})`);

    // Play/Stop forks the runtime world and resumes event-driven idle when stopped.
    await click(1255, 22);
    current = await state();
    check(current.playing, `play mode starts forked world (${JSON.stringify(current)})`);
    const playA = await frames();
    await sleep(220);
    const playB = await frames();
    check(playB > playA, `play mode schedules frames (${playA} -> ${playB})`);
    await click(1255, 22);
    current = await state();
    check(!current.playing, `play mode stops (${JSON.stringify(current)})`);
    await sleep(120);
    const stopA = await frames();
    await sleep(350);
    const stopB = await frames();
    check(stopA === stopB, `stopping play returns to idle redraws (${stopA} -> ${stopB})`);

    // Reference panel: reference overlay is editor chrome and toggleable.
    await click(1152, 66);
    await screenshot("editor-desktop-reference.png");

    // Mobile: viewport-first with Menu drawer.
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 390,
      height: 780,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(300);
    current = await state();
    check(current.mobile && !current.drawer, `narrow viewport is mobile with drawer closed (${JSON.stringify(current)})`);
    await screenshot("editor-mobile-closed.png");
    await click(30, 22);
    current = await state();
    check(current.drawer, `mobile Menu opens drawer (${JSON.stringify(current)})`);
    await screenshot("editor-mobile-drawer.png");
    await click(120, 330); // Jelly Cube row in the Scene drawer tab.
    current = await state();
    check(current.selected === 4 && current.name === "Jelly Cube", `mobile scene row selects Jelly Cube (${JSON.stringify(current)})`);
    await click(187, 70); // Inspect mobile tab.
    await sleep(120);
    await screenshot("editor-mobile-inspector.png");
    await click(230, 150); // Mobile Name field.
    await selectAllAndType("Jelly Mobile");
    await pressEnter();
    current = await state();
    check(current.name === "Jelly Mobile", `mobile inspector edit commits (${JSON.stringify(current)})`);

    const exceptionEvents = cdp.events.filter(
      (event) => event.method === "Runtime.exceptionThrown" || (event.method === "Runtime.consoleAPICalled" && event.params.type === "error"),
    );
    for (const event of exceptionEvents) {
      errors.push(`browser runtime error: ${JSON.stringify(event.params)}`);
    }
  } catch (error) {
    errors.push(error instanceof Error ? error.stack || error.message : String(error));
  } finally {
    if (cdp) {
      try {
        await cdp.send("Browser.close");
      } catch {}
      cdp.socket.close();
    }
    chrome.kill("SIGTERM");
    await sleep(150);
    try {
      fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    } catch {}
  }

  for (const item of checks) {
    console.log(`${item.ok ? "PASS" : "FAIL"}  ${item.message}`);
  }
  if (errors.length > 0) {
    console.error(`\n${errors.length} failure(s):`);
    for (const error of errors) console.error(`- ${error}`);
    if (chromeStderr.trim()) console.error(`\nChrome stderr:\n${chromeStderr.slice(-2000)}`);
    process.exitCode = 1;
  } else {
    console.log("\neditor browser smoke passed");
  }
})();
