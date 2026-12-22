// Self-contained browser smoke test for the Loomis editor.
//
// Uses the Chrome DevTools Protocol directly with Node's built-in WebSocket/fetch, so it has
// no Playwright/Puppeteer dependency. Start a static server for zig-out/editor-web first:
//
//   python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
//   LOOMIS_URL=http://127.0.0.1:8787/index.html node apps/editor/web/smoke.cjs
//
// Optional: CHROME_PATH selects the Chromium/Chrome executable, LOOMIS_SHOT_DIR chooses where
// screenshots are written (default: current directory), LOOMIS_SERVED_PROJECT points at the
// served project folder for the hot-reload check (default: zig-out/editor-web/project).

const { spawn } = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");

const url = process.env.LOOMIS_URL || "http://127.0.0.1:8787/index.html";
const outDir = process.env.LOOMIS_SHOT_DIR || ".";
const chromePath = process.env.CHROME_PATH || "/usr/bin/google-chrome";
const debugPort = Number(process.env.LOOMIS_CDP_PORT || 9337);
const servedProject = process.env.LOOMIS_SERVED_PROJECT || "zig-out/editor-web/project";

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
      const detail = result.exceptionDetails.exception && result.exceptionDetails.exception.description;
      throw new Error(
        `evaluate failed: ${detail || result.exceptionDetails.text || JSON.stringify(result.exceptionDetails)}`,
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
    try {
      await cdp.send("Browser.grantPermissions", {
        origin: new URL(url).origin,
        permissions: ["clipboardReadWrite", "clipboardSanitizedWrite"],
      });
    } catch (error) {
      errors.push(`clipboard permissions grant failed: ${error.message}`);
    }
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 1280,
      height: 800,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await cdp.send("Page.navigate", { url });

    const state = () => cdp.evaluate("window.__loomisEditor.state()");
    const frames = () => cdp.evaluate("window.__loomisEditor.frames");
    const rect = (id) => cdp.evaluate(`window.__loomisEditor.rect(${JSON.stringify(id)})`);
    const gizmoArm = (axis) => cdp.evaluate(`window.__loomisEditor.gizmoArm(${axis})`);
    const gizmoRing = (axis) => cdp.evaluate(`window.__loomisEditor.gizmoRing(${axis})`);
    const playEntityY = (name) =>
      cdp.evaluate(`window.__loomisEditor.playEntityY(${JSON.stringify(name)})`);

    const waitForState = async (timeoutMs = 15000) => {
      const started = Date.now();
      while (Date.now() - started < timeoutMs) {
        const current = await cdp.evaluate(
          "(() => { try { return window.__loomisEditor && window.__loomisEditor.state ? window.__loomisEditor.state() : null; } catch (error) { return {__error: (error && error.stack) || String(error)}; } })()",
        );
        if (current && current.__error) throw new Error(current.__error);
        if (current) return current;
        await sleep(100);
      }
      const diagnostics = await cdp.evaluate(
        "JSON.stringify({href: location.href, ready: document.readyState, status: document.getElementById('status') ? document.getElementById('status').textContent : '', editor: typeof window.__loomisEditor})",
      );
      const runtimeErrors = cdp.events
        .filter(
          (event) =>
            event.method === "Runtime.exceptionThrown" ||
            (event.method === "Runtime.consoleAPICalled" && event.params.type === "error"),
        )
        .map((event) => JSON.stringify(event.params));
      throw new Error(
        `editor state not ready; diagnostics=${diagnostics}; console=${runtimeErrors.join(" | ")}`,
      );
    };

    const mouseEvent = async (type, x, y, extra = {}) => {
      await cdp.send("Input.dispatchMouseEvent", {
        type,
        x,
        y,
        button: "none",
        buttons: 0,
        clickCount: 0,
        ...extra,
      });
    };
    const click = async (x, y, button = "left") => {
      const buttons = button === "left" ? 1 : button === "right" ? 2 : 4;
      await mouseEvent("mouseMoved", x, y);
      await mouseEvent("mousePressed", x, y, { button, buttons, clickCount: 1 });
      await mouseEvent("mouseReleased", x, y, { button, buttons: 0, clickCount: 1 });
      await sleep(110);
    };
    const VIEWPORT_HEIGHT = 800;
    const boxOnScreen = (box) =>
      box.y >= 0 && box.y + box.height <= VIEWPORT_HEIGHT && box.cy >= 0 && box.cy <= VIEWPORT_HEIGHT;
    const clickId = async (id) => {
      let box = await rect(id);
      if (!box) throw new Error(`missing UI element: ${id}`);
      if (!boxOnScreen(box)) {
        await cdp.evaluate(`window.__loomisEditor.scrollIntoView(${JSON.stringify(id)})`);
        await sleep(150);
        box = await rect(id);
      }
      await click(box.cx, box.cy);
    };
    const rightDrag = async (x0, y0, x1, y1) => {
      await mouseEvent("mouseMoved", x0, y0);
      await mouseEvent("mousePressed", x0, y0, { button: "right", buttons: 2, clickCount: 1 });
      await sleep(30);
      await mouseEvent("mouseMoved", x1, y1, { button: "right", buttons: 2 });
      await sleep(60);
      await mouseEvent("mouseReleased", x1, y1, { button: "right", buttons: 0, clickCount: 1 });
      await sleep(110);
    };
    const wheel = async (x, y, deltaY) => {
      await mouseEvent("mouseMoved", x, y);
      await mouseEvent("mouseWheel", x, y, { deltaX: 0, deltaY });
      await sleep(110);
    };
    const dragBetween = async (x0, y0, x1, y1) => {
      await mouseEvent("mouseMoved", x0, y0);
      await sleep(20);
      await mouseEvent("mousePressed", x0, y0, { button: "left", buttons: 1, clickCount: 1 });
      await sleep(40);
      await mouseEvent("mouseMoved", x1, y1, { button: "left", buttons: 1 });
      await sleep(60);
      await mouseEvent("mouseReleased", x1, y1, { button: "left", buttons: 0, clickCount: 1 });
      await sleep(130);
    };
    const dragGizmoArm = async (axis, dragPixels) => {
      const points = await gizmoArm(axis);
      if (!points) throw new Error(`missing gizmo arm ${axis}`);
      const [fx, fy, tx, ty] = points;
      const dx = tx - fx;
      const dy = ty - fy;
      const length = Math.hypot(dx, dy);
      const ux = dx / length;
      const uy = dy / length;
      const sx = fx + ux * length * 0.35;
      const sy = fy + uy * length * 0.35;
      await dragBetween(sx, sy, sx + ux * dragPixels, sy + uy * dragPixels);
    };
    const dragGizmoRing = async (axis) => {
      const points = await gizmoRing(axis);
      if (!points) throw new Error(`missing gizmo ring ${axis}`);
      await dragBetween(points[0], points[1], points[2], points[3]);
    };
    const shortcut = async (key, code, modifiers = 0) => {
      const vk = key.toUpperCase().charCodeAt(0);
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyDown",
        key,
        code,
        modifiers,
        windowsVirtualKeyCode: vk,
        nativeVirtualKeyCode: vk,
      });
      await cdp.send("Input.dispatchKeyEvent", {
        type: "keyUp",
        key,
        code,
        modifiers,
        windowsVirtualKeyCode: vk,
        nativeVirtualKeyCode: vk,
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
      await sleep(100);
    };
    const selectAllAndType = async (text) => {
      await shortcut("a", "KeyA", 2);
      for (const character of text) {
        const isSpace = character === " ";
        const code = isSpace ? "Space" : `Key${character.toUpperCase()}`;
        const vk = character.toUpperCase().charCodeAt(0);
        await cdp.send("Input.dispatchKeyEvent", {
          type: "keyDown",
          key: character,
          code,
          text: character,
          unmodifiedText: character,
          windowsVirtualKeyCode: vk,
          nativeVirtualKeyCode: vk,
        });
        await cdp.send("Input.dispatchKeyEvent", {
          type: "keyUp",
          key: character,
          code,
          windowsVirtualKeyCode: vk,
          nativeVirtualKeyCode: vk,
        });
      }
      await sleep(90);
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
    check(current.nodes === 8, `8 authored nodes (got ${current.nodes})`);
    check((await rect("definition-row-0")) !== null, "definition tree lists built-in model definition");
    check((await rect("definition-row-1")) !== null, "definition tree lists project model definition");
    check(current.selected === -1, `no initial selection (got ${current.selected})`);
    check(current.meshesDrawn > 0, `real RHI viewport drew meshes (${current.meshesDrawn})`);
    check(current.scenes === 2, `2 project scenes loaded (got ${current.scenes})`);
    check(current.scripts === 2 && current.scriptInfos[0].ok && current.scriptInfos[1].ok, "project scripts loaded and valid");
    await screenshot("editor-desktop-initial.png");

    const idleA = await frames();
    await sleep(450);
    const idleB = await frames();
    check(idleA === idleB, `idle edit produces no redraw frames (${idleA} -> ${idleB})`);

    // Viewport picking: click the crate's projected body.
    const viewport = await rect("viewport");
    await click(
      viewport.x + viewport.width * 0.5,
      viewport.y + viewport.height * 0.44,
    );
    current = await state();
    check(
      current.selected === 3 && current.name === "Crate",
      `viewport click picks Crate (${JSON.stringify(current)})`,
    );

    await clickId("node-row-3");
    check((await rect("inp-mw")) === null, "model inspector hidden for non-model node");
    await clickId("inp-name");
    await selectAllAndType("Crate Renamed");
    await pressEnter();
    current = await state();
    check(current.name === "Crate Renamed", `inspector rename commits (${JSON.stringify(current)})`);
    check(current.dirty && current.canUndo, "rename marks dirty and builds history");

    await clickId("inp-x");
    await selectAllAndType("3.5");
    await pressEnter();
    current = await state();
    check(Math.abs(current.selectedX - 3.5) < 0.001, "transform edit updates authored preview");
    check(current.meshesDrawn > 0, "real RHI viewport still draws after edit");
    await clickId("btn-undo");
    current = await state();
    check(Math.abs(current.selectedX) < 0.001, "undo restores transform");
    await clickId("btn-redo");
    current = await state();
    check(Math.abs(current.selectedX - 3.5) < 0.001, "redo reapplies transform");
    await screenshot("editor-desktop-edited.png");

    // Model instance inspector: params, override creation, and snapshot undo.
    await clickId("node-row-6");
    current = await state();
    check(current.name === "Generated Box" && current.selectedModelWidth === 1.5, `model instance inspector loads params (${JSON.stringify(current)})`);
    await clickId("inp-mw");
    await selectAllAndType("2.0");
    await pressEnter();
    current = await state();
    check(Math.abs(current.selectedModelWidth - 2.0) < 0.001, "model param edit updates model document");
    await clickId("btn-undo");
    current = await state();
    check(Math.abs(current.selectedModelWidth - 1.5) < 0.001, "undo restores model param");
    await clickId("btn-redo");
    current = await state();
    check(Math.abs(current.selectedModelWidth - 2.0) < 0.001, "redo reapplies model param");
    await clickId("btn-undo");
    await clickId("btn-model-override-tint");
    current = await state();
    check(current.selectedModelOverrides === 1, `model tint override created (${JSON.stringify(current)})`);
    await clickId("btn-model-hide");
    current = await state();
    check(current.selectedModelRemoved, "model removed override toggled");
    await clickId("btn-model-clear-overrides");
    current = await state();
    check(current.selectedModelOverrides === 0 && !current.selectedModelRemoved, "model overrides cleared");

    // Generic parameter inspector for arbitrary .lmdef specs.
    check((await rect("inp-mp-3")) !== null, "generic .lmdef parameter field shown");
    await clickId("inp-mp-3");
    await selectAllAndType("0.25");
    await pressEnter();
    current = await state();
    const liftedParam = await cdp.evaluate("window.__loomisEditor.modelParam(3)");
    check(
      current.status.includes("Updated crate.lid_lift") && Math.abs(liftedParam - 0.25) < 0.001,
      `arbitrary .lmdef parameter edit commits (${current.status}, ${liftedParam})`,
    );
    await clickId("btn-undo");
    await sleep(100);
    const restoredParam = await cdp.evaluate("window.__loomisEditor.modelParam(3)");
    check(Math.abs(restoredParam) < 0.001, `undo restores arbitrary .lmdef parameter (${restoredParam})`);

    // Gizmo drags on Jelly Cube.
    await clickId("tab-tools");
    await clickId("gizmo-rotate-btn");
    current = await state();
    check(current.gizmo === 2, "rotate gizmo selected");
    await clickId("gizmo-move-btn");
    await clickId("node-row-4");
    current = await state();
    check(current.name === "Jelly Cube", "select Jelly Cube for gizmo drag");

    const beforeMoveX = current.selectedX;
    await dragGizmoArm(0, 26);
    current = await state();
    check(current.selectedX > beforeMoveX + 0.05, `gizmo move drag updates position (${JSON.stringify(current)})`);
    await clickId("btn-undo");
    current = await state();
    check(Math.abs(current.selectedX - beforeMoveX) < 0.01, "undo restores gizmo move");

    await clickId("gizmo-scale-btn");
    current = await state();
    const beforeScaleX = current.selectedScaleX;
    await dragGizmoArm(0, 18);
    current = await state();
    check(current.selectedScaleX > beforeScaleX + 0.02, `gizmo scale drag updates scale (${JSON.stringify(current)})`);
    await clickId("btn-undo");
    current = await state();
    check(Math.abs(current.selectedScaleX - beforeScaleX) < 0.01, "undo restores gizmo scale");

    await clickId("gizmo-rotate-btn");
    current = await state();
    const beforeYaw = current.selectedYaw;
    await dragGizmoRing(1);
    current = await state();
    check(Math.abs(current.selectedYaw - beforeYaw) > 5.0, `gizmo rotate ring updates yaw (${JSON.stringify(current)})`);
    await clickId("btn-undo");
    current = await state();
    check(Math.abs(current.selectedYaw - beforeYaw) < 0.1, "undo restores gizmo rotation");

    // Camera orbit, zoom, and reset view.
    const px = viewport.x + viewport.width * 0.5;
    const py = viewport.y + viewport.height * 0.5;
    const eyeBefore = current.cameraEyeX;
    await rightDrag(px, py, px + 45, py);
    current = await state();
    check(Math.abs(current.cameraEyeX - eyeBefore) > 0.1, "right-drag orbits viewport camera");
    await clickId("btn-reset-view");
    current = await state();
    check(Math.abs(current.cameraEyeX - eyeBefore) < 0.1, "reset view restores authored camera");
    await wheel(px, py, 60);
    current = await state();
    check(Math.abs(current.cameraEyeX - eyeBefore) > 0.05, "wheel zooms viewport camera");
    await clickId("btn-reset-view");

    // Camera management: add camera, undo, and make the selected camera active.
    await clickId("btn-add-camera");
    current = await state();
    check(
      current.nodes === 9 && current.name.startsWith("Camera"),
      `add camera creates camera node (${JSON.stringify(current)})`,
    );
    check(Math.abs(current.cameraEyeX - 8.0) < 0.2, "added camera becomes active viewport camera");
    await clickId("btn-undo");
    current = await state();
    check(
      current.nodes === 8 && Math.abs(current.cameraEyeX - 6.0) < 0.2,
      "undo add camera restores previous camera",
    );
    await clickId("node-row-1");
    await clickId("btn-use-camera");
    current = await state();
    check(current.status.includes("Active camera"), `use selected camera command (${current.status})`);

    // Add/delete/undo.
    await clickId("btn-add-cube");
    current = await state();
    check(current.nodes === 9 && current.name.startsWith("Cube"), "add cube creates and selects new node");
    await clickId("btn-delete-node");
    current = await state();
    check(current.nodes === 8, "delete removes selected node");
    await clickId("btn-undo");
    current = await state();
    check(current.nodes === 9, "undo restores deleted node");

    // Save and multi-scene switching.
    await clickId("tab-file");
    await clickId("btn-save");
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        current = await state();
        if (current && current.status.includes("Saved scenes/main.scene to browser storage")) break;
        await sleep(100);
      }
    }
    check(!current.dirty, "save clears dirty flag");
    check(current.status.includes("Saved scenes/main.scene to browser storage"), `save reports browser storage persistence (${current.status})`);
    const fallbackFiles = await cdp.evaluate(`(async () => {
      const root = await navigator.storage.getDirectory();
      const dir = await root.getDirectoryHandle("loomis-fallback-project");
      const names = ["loomis.project", "scenes/main.scene", "scripts/jelly.luau", "scripts/pickup.luau", "assets/pyramid.obj", "assets/blip.wav"];
      const result = {};
      for (const name of names) {
        const parts = name.split("/");
        let currentDir = dir;
        for (let i = 0; i < parts.length - 1; i += 1) currentDir = await currentDir.getDirectoryHandle(parts[i]);
        const handle = await currentDir.getFileHandle(parts[parts.length - 1]);
        const bytes = new Uint8Array(await (await handle.getFile()).arrayBuffer());
        result[name] = bytes.length;
      }
      return result;
    })()`);
    check(
      fallbackFiles["loomis.project"] > 0 && fallbackFiles["scenes/main.scene"] > 0 && fallbackFiles["scripts/jelly.luau"] > 0 && fallbackFiles["scripts/pickup.luau"] > 0 && fallbackFiles["assets/blip.wav"] > 0,
      `fallback browser storage persists complete project snapshot (${JSON.stringify(fallbackFiles)})`,
    );
    await clickId("scene-row-1");
    current = await state();
    check(current.activeScene === 1 && current.nodes === 5, "scene row opens second scene");
    check(current.meshesDrawn >= 3, `manifest OBJ mesh renders in second scene (${current.meshesDrawn})`);
    await clickId("scene-row-0");
    current = await state();
    check(current.activeScene === 0 && current.nodes === 9, "scene row switches back to main scene");

    // Scripts panel, typings, and live browser hot reload.
    await clickId("tab-scripts");
    await clickId("script-row-0");
    current = await state();
    check(current.selectedScript === 0 && current.scriptInfos[0].ok, "script row selects valid jelly script");
    await clickId("btn-generate-typings");
    current = await state();
    check(current.status.includes("Generated typings"), `generate typings command reports success (${current.status})`);
    await clickId("btn-script-reload");
    current = await state();
    check(current.status.includes("Reloaded script"), `manual script reload works (${current.status})`);
    await clickId("btn-script-copy-path");
    await sleep(120);
    current = await state();
    const copiedScriptPath = await cdp.evaluate(
      `navigator.clipboard.readText().catch((error) => "ERR:" + error.message)`,
    );
    check(
      current.status.includes("Copied script path: scripts/jelly.luau") && copiedScriptPath === "scripts/jelly.luau",
      `Copy Path copies script path to clipboard (${current.status}, ${copiedScriptPath})`,
    );
    await clickId("btn-script-ide");
    await sleep(120);
    current = await state();
    const ideClipboard = await cdp.evaluate(
      `navigator.clipboard.readText().catch((error) => "ERR:" + error.message)`,
    );
    check(
      current.status.includes("Copied script path for external IDE: scripts/jelly.luau") && ideClipboard === "scripts/jelly.luau",
      `browser Open in IDE falls back to copying the script path (${current.status})`,
    );

    const scriptFilePath = path.resolve(servedProject, "scripts/jelly.luau");
    if (fs.existsSync(scriptFilePath)) {
      const original = fs.readFileSync(scriptFilePath, "utf8");
      try {
        fs.writeFileSync(scriptFilePath, "return { update = function(\n");
        const started = Date.now();
        let bad = false;
        while (Date.now() - started < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.scriptInfos[0] && !current.scriptInfos[0].ok) {
            bad = true;
            break;
          }
        }
        check(bad, "browser hot reload surfaces invalid script diagnostic");
        await screenshot("editor-desktop-script-error.png");
        fs.writeFileSync(scriptFilePath, original);
        const restoreStart = Date.now();
        let restored = false;
        while (Date.now() - restoreStart < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.scriptInfos[0] && current.scriptInfos[0].ok) {
            restored = true;
            break;
          }
        }
        check(restored, "browser hot reload restores valid script");
      } finally {
        fs.writeFileSync(scriptFilePath, original);
      }
    } else {
      errors.push(`served script not found for hot reload check: ${scriptFilePath}`);
    }
    const textureFilePath = path.resolve(servedProject, "assets/reference.ppm");
    if (fs.existsSync(textureFilePath)) {
      const original = fs.readFileSync(textureFilePath);
      try {
        const modified = Buffer.from(original);
        modified[modified.length - 1] = modified[modified.length - 1] ^ 1;
        fs.writeFileSync(textureFilePath, modified);
        const started = Date.now();
        let reloaded = false;
        while (Date.now() - started < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.status.includes("Reloaded texture")) {
            reloaded = true;
            break;
          }
        }
        check(reloaded, `browser hot reload updates reference texture (${current ? current.status : ""})`);
      } finally {
        fs.writeFileSync(textureFilePath, original);
      }
      await sleep(900);
    } else {
      errors.push(`served texture not found for hot reload check: ${textureFilePath}`);
    }
    const modelFilePath = path.resolve(servedProject, "models/crate.lmdef");
    if (fs.existsSync(modelFilePath)) {
      const original = fs.readFileSync(modelFilePath, "utf8");
      try {
        fs.writeFileSync(modelFilePath, original + "\n# browser hot reload touch\n");
        const started = Date.now();
        let reloaded = false;
        while (Date.now() - started < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.status.includes("Reloaded model definition crate")) {
            reloaded = true;
            break;
          }
        }
        check(reloaded, `browser hot reload updates model definition (${current ? current.status : ""})`);
      } finally {
        fs.writeFileSync(modelFilePath, original);
      }
      await sleep(900);
    } else {
      errors.push(`served model definition not found for hot reload check: ${modelFilePath}`);
    }
    const meshFilePath = path.resolve(servedProject, "assets/pyramid.obj");
    if (fs.existsSync(meshFilePath)) {
      const original = fs.readFileSync(meshFilePath, "utf8");
      try {
        fs.writeFileSync(meshFilePath, original + "\n# browser hot reload touch\n");
        const started = Date.now();
        let reloaded = false;
        while (Date.now() - started < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.status.includes("Reloaded mesh assets/pyramid.obj")) {
            reloaded = true;
            break;
          }
        }
        check(reloaded, `browser hot reload updates mesh asset (${current ? current.status : ""})`);
      } finally {
        fs.writeFileSync(meshFilePath, original);
      }
      await sleep(900);
    } else {
      errors.push(`served mesh not found for hot reload check: ${meshFilePath}`);
    }
    await screenshot("editor-desktop-scripts.png");

    // Script-declared behavior vertical slice.
    await clickId("tab-inspector");
    await clickId("node-row-7");
    current = await state();
    check(current.name === "Coin", `Coin node selected for behavior smoke (${JSON.stringify(current)})`);
    const pickupChoiceId = await cdp.evaluate(`(() => {
      const buttons = [...document.querySelectorAll('[id^="component-choice-"]')];
      const button = buttons.find((entry) => (entry.textContent || '').includes('Pickup'));
      return button ? button.id : '';
    })()`);
    check(Boolean(pickupChoiceId), `Pickup appears in Add Component picker (${pickupChoiceId})`);
    await clickId(pickupChoiceId);
    current = await state();
    check(current.status.includes('Added behavior Pickup'), `Pickup attached (${current.status})`);

    const amountField = async () => cdp.evaluate(`(() => {
      const labels = [...document.querySelectorAll('.field-label')];
      const label = labels.find((entry) => (entry.textContent || '').trim().startsWith('Amount'));
      if (!label) return { input: '', reset: '' };
      const row = label.parentElement;
      const input = row ? row.querySelector('input') : null;
      const reset = row ? row.querySelector('button') : null;
      return { input: input ? input.id : '', reset: reset ? reset.id : '' };
    })()`);
    let amount = await amountField();
    check(Boolean(amount.input), `Pickup amount field rendered (${JSON.stringify(amount)})`);
    await clickId(amount.input);
    await selectAllAndType("3");
    await pressEnter();
    current = await state();
    check(current.status.includes('Updated Pickup.amount'), `Pickup amount override commits (${current.status})`);

    await clickId("btn-duplicate-node");
    current = await state();
    check(current.name === "Coin Copy", `duplicate selects Coin Copy (${JSON.stringify(current)})`);
    amount = await amountField();
    check(Boolean(amount.input), `duplicated node has Pickup amount field (${JSON.stringify(amount)})`);
    await clickId(amount.input);
    await selectAllAndType("7");
    await pressEnter();
    current = await state();
    check(current.status.includes('Updated Pickup.amount'), `duplicated Pickup override commits (${current.status})`);

    await clickId("btn-play");
    current = await state();
    check(current.playing, "play mode starts for behavior slice");
    await sleep(350);
    const coinY = await playEntityY("Coin");
    const coinCopyY = await playEntityY("Coin Copy");
    check(Math.abs(coinY - 3.5) < 0.25, `Coin Pickup amount drives play position (y=${coinY})`);
    check(Math.abs(coinCopyY - 7.5) < 0.25, `duplicated Coin keeps independent Pickup amount (y=${coinCopyY})`);
    await clickId("btn-play");
    current = await state();
    check(!current.playing, "behavior slice play stops");

    await clickId("node-row-7");
    current = await state();
    check(current.name === "Coin", `reselected Coin for default reset (${JSON.stringify(current)})`);
    amount = await amountField();
    check(Boolean(amount.reset), `Pickup amount reset button present (${JSON.stringify(amount)})`);
    await clickId(amount.reset);
    current = await state();
    check(current.status.includes('Reset Pickup.amount'), `Pickup amount reset to default (${current.status})`);

    const pickupFilePath = path.resolve(servedProject, "scripts/pickup.luau");
    if (fs.existsSync(pickupFilePath)) {
      const originalPickup = fs.readFileSync(pickupFilePath, "utf8");
      try {
        fs.writeFileSync(
          pickupFilePath,
          [
            "local base_y = nil",
            "return loomis.behavior {",
            "  name = \"Pickup\",",
            "  params = {",
            "    amount = { type = \"number\", default = 2, min = 0, step = 1, label = \"Amount\" },",
            "    sound = { type = \"sound\", default = \"blip\", label = \"Sound\" },",
            "  },",
            "  on_start = function(self)",
            "    local _, y = loomis.get_position3d(self.entity)",
            "    base_y = y or 0",
            "  end,",
            "  update = function(self, _dt)",
            "    if base_y == nil then",
            "      local _, y = loomis.get_position3d(self.entity)",
            "      base_y = y or 0",
            "    end",
            "    local x, _, z = loomis.get_position3d(self.entity)",
            "    if x == nil then return end",
            "    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)",
            "  end,",
            "}",
            "",
          ].join("\n"),
        );
        const started = Date.now();
        let reloaded = false;
        while (Date.now() - started < 4000) {
          await sleep(150);
          current = await state();
          if (current && current.status.includes("Reloaded script pickup")) {
            reloaded = true;
            break;
          }
        }
        check(reloaded, `browser hot reload updates Pickup behavior (${current ? current.status : ""})`);

        await clickId("btn-play");
        await sleep(350);
        const coinDefaultY = await playEntityY("Coin");
        const coinOverrideY = await playEntityY("Coin Copy");
        check(Math.abs(coinDefaultY - 2.5) < 0.25, `default-only Pickup change updates non-overridden instance (y=${coinDefaultY})`);
        check(Math.abs(coinOverrideY - 7.5) < 0.25, `explicit Pickup override survives hot reload (y=${coinOverrideY})`);
        await clickId("btn-play");
      } finally {
        fs.writeFileSync(pickupFilePath, originalPickup);
      }
      await sleep(900);
    } else {
      errors.push(`served pickup script not found for behavior hot reload check: ${pickupFilePath}`);
    }

    // Play mode with Luau script attached to Jelly Cube.
    await clickId("btn-play");
    current = await state();
    check(current.playing, "play mode starts forked world");
    check(current.scriptInstances >= 1, "play mode attaches Luau script");
    await sleep(350);
    const scriptedY = await playEntityY("Jelly Cube");
    check(
      scriptedY !== null && !Number.isNaN(scriptedY) && Math.abs(scriptedY - 0.75) > 0.02,
      `Luau script updates play world entity (y=${scriptedY})`,
    );
    await screenshot("editor-desktop-playing.png");
    await clickId("btn-play");
    current = await state();
    check(!current.playing, "play mode stops");
    check(current.scriptInstances === 0, "stopping play destroys script VMs");
    await sleep(150);
    const stopA = await frames();
    await sleep(350);
    const stopB = await frames();
    check(stopA === stopB, `stopping play returns to idle redraws (${stopA} -> ${stopB})`);

    // Phase 2 slice: Play Here and run controls (pause, step, slow motion, restart).
    await clickId("tab-file");
    await sleep(100);
    const beforeState = await state();
    await clickId("btn-play-here");
    await sleep(60);
    current = await state();
    check(current && current.playing, `Play Here starts play mode (${current ? current.status : "null"})`);
    check(current && Math.abs(current.cameraEyeX - beforeState.cameraEyeX) < 1e-6, "Play Here keeps authored camera");
    check(current && current.playRunning, "Play Here run is running");
    await clickId("btn-play-pause");
    await sleep(60);
    current = await state();
    check(current && current.paused, "pause marks play paused");
    check(current && !current.playRunning, "paused play is not running");
    const simBefore = current.simElapsed;
    await sleep(150);
    current = await state();
    check(current && Math.abs(current.simElapsed - simBefore) < 1e-6, "paused play freezes simulation time");
    await clickId("btn-play-pause");
    await sleep(60);
    current = await state();
    check(current && current.playRunning, "resume unpauses the play");
    await clickId("btn-play-step");
    await sleep(60);
    current = await state();
    check(current && current.paused, "single step forces paused");
    await clickId("btn-play-restart");
    await sleep(60);
    current = await state();
    check(current && current.playRunning, "restart resumes the run");
    await clickId("btn-play-slow");
    await sleep(60);
    current = await state();
    check(current && Math.abs(current.timeScale - 0.5) < 1e-6, "slow motion cycles to 0.5x");
    await clickId("btn-play-slow");
    await sleep(60);
    current = await state();
    check(current && Math.abs(current.timeScale - 0.25) < 1e-6, "slow motion cycles to 0.25x");
    await clickId("btn-play");
    await sleep(60);
    current = await state();
    check(!current.playing, "stopping Play Here discards the fork");

    await clickId("tab-reference");
    await screenshot("editor-desktop-reference.png");

    // Mobile: viewport-first with Menu drawer, row selection, and inspector edit.
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 390,
      height: 780,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(300);
    current = await state();
    check(current.mobile && !current.drawer, "narrow viewport is mobile with drawer closed");
    await screenshot("editor-mobile-closed.png");
    await clickId("btn-menu");
    current = await state();
    check(current.drawer, "mobile Menu opens drawer");
    await screenshot("editor-mobile-drawer.png");
    await clickId("node-row-4");
    current = await state();
    check(current.selected === 4 && current.name === "Jelly Cube", "mobile scene row selects Jelly Cube");
    await clickId("m-tab-inspect");
    await sleep(120);
    await screenshot("editor-mobile-inspector.png");
    await clickId("inp-name");
    await selectAllAndType("Jelly Mobile");
    await pressEnter();
    current = await state();
    check(current.name === "Jelly Mobile", `mobile inspector edit commits (${JSON.stringify(current)})`);
    await screenshot("editor-mobile-inspector-edited.png");

    // Folder-backed browser project via File System Access API (OPFS-backed handle in
    // headless Chromium, with the picker replaced by a test handle).
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 1280,
      height: 800,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(280);
    const prepared = await cdp.evaluate(`(async () => {
      const files = [
        "loomis.project",
        "scenes/main.scene",
        "scenes/level2.scene",
        "scripts/jelly.luau",
        "scripts/pickup.luau",
        "models/crate.lmdef",
        "assets/reference.ppm",
        "assets/tiles.png",
        "assets/island.tileset",
        "assets/island.tilemap",
        "assets/pyramid.obj",
        "assets/blip.wav",
      ];
      const base = new URL("./project/", location.href);
      const root = await navigator.storage.getDirectory();
      try { await root.removeEntry("smoke-project", { recursive: true }); } catch {}
      const dir = await root.getDirectoryHandle("smoke-project", { create: true });
      async function writeFile(directory, relative, data) {
        const parts = relative.split("/");
        let current = directory;
        for (let i = 0; i < parts.length - 1; i += 1) {
          current = await current.getDirectoryHandle(parts[i], { create: true });
        }
        const handle = await current.getFileHandle(parts[parts.length - 1], { create: true });
        const writable = await handle.createWritable();
        await writable.write(data);
        await writable.close();
      }
      const originals = {};
      for (const file of files) {
        const response = await fetch(new URL(file, base));
        const data = new Uint8Array(await response.arrayBuffer());
        originals[file] = data;
        await writeFile(dir, file, data);
      }
      window.__loomisSmokeOriginals = originals;
      window.showDirectoryPicker = async () => dir;
      return { files: files.length, directory: dir.name };
    })()`);
    check(prepared.files === 12, "OPFS test project prepared for folder mode");
    await clickId("tab-file");
    check((await rect("btn-connect-folder")) !== null, "Connect Folder button is present");
    await clickId("btn-connect-folder");
    let folderOpened = false;
    {
      const started = Date.now();
      while (Date.now() - started < 6000) {
        await sleep(150);
        current = await state();
        if (current && current.folder === "smoke-project") {
          folderOpened = true;
          break;
        }
      }
    }
    check(
      folderOpened && current.nodes === 8 && current.scenes === 2 && current.scripts === 2,
      `Connect Folder opens project through browser folder handle (${JSON.stringify(current)})`,
    );
    await screenshot("editor-desktop-folder.png");

    await clickId("node-row-3");
    await clickId("tab-inspector");
    await clickId("inp-name");
    await selectAllAndType("Folder Crate");
    await pressEnter();
    await clickId("tab-file");
    await clickId("btn-save");
    let savedToFolder = false;
    {
      const started = Date.now();
      while (Date.now() - started < 5000) {
        await sleep(150);
        current = await state();
        if (current && current.status.includes("Saved scenes/main.scene to project folder")) {
          savedToFolder = true;
          break;
        }
      }
    }
    check(savedToFolder && !current.dirty, `Save writes scene through folder handle (${current ? current.status : ""})`);
    const persisted = await cdp.evaluate(`(async () => {
      const root = await navigator.storage.getDirectory();
      const dir = await root.getDirectoryHandle("smoke-project");
      const scenes = await dir.getDirectoryHandle("scenes");
      const handle = await scenes.getFileHandle("main.scene");
      const bytes = new Uint8Array(await (await handle.getFile()).arrayBuffer());
      const original = new Uint8Array(window.__loomisSmokeOriginals["scenes/main.scene"]);
      let same = bytes.length === original.length;
      if (same) {
        for (let i = 0; i < bytes.length; i += 1) {
          if (bytes[i] !== original[i]) { same = false; break; }
        }
      }
      return { length: bytes.length, same };
    })()`);
    check(!persisted.same && persisted.length > 0, "folder Save updated the real scene file bytes");

    const storedHandle = await cdp.evaluate(`(async () => {
      return await new Promise((resolve) => {
        const request = indexedDB.open("loomis-editor", 1);
        request.onsuccess = () => {
          const db = request.result;
          const tx = db.transaction("handles", "readonly");
          const get = tx.objectStore("handles").get("project");
          get.onsuccess = () => resolve(get.result ? get.result.name : null);
          get.onerror = () => resolve(null);
        };
        request.onerror = () => resolve(null);
      });
    })()`);
    check(storedHandle === "smoke-project", "folder handle persisted in IndexedDB for reconnect");

    // Folder-handle hot reload for scripts.
    const touched = await cdp.evaluate(`(async () => {
      const root = await navigator.storage.getDirectory();
      const dir = await root.getDirectoryHandle("smoke-project");
      const scripts = await dir.getDirectoryHandle("scripts");
      const handle = await scripts.getFileHandle("jelly.luau", { create: true });
      const writable = await handle.createWritable();
      await writable.write("return { update = function(");
      await writable.close();
      return true;
    })()`);
    let folderScriptError = false;
    {
      const started = Date.now();
      while (Date.now() - started < 5000) {
        await sleep(150);
        current = await state();
        if (current && current.scriptInfos[0] && !current.scriptInfos[0].ok) {
          folderScriptError = true;
          break;
        }
      }
    }
    check(folderScriptError, "folder watcher hot reload surfaces script diagnostic");
    await cdp.evaluate(`(async () => {
      const root = await navigator.storage.getDirectory();
      const dir = await root.getDirectoryHandle("smoke-project");
      const scripts = await dir.getDirectoryHandle("scripts");
      const handle = await scripts.getFileHandle("jelly.luau", { create: true });
      const writable = await handle.createWritable();
      await writable.write(new Uint8Array(window.__loomisSmokeOriginals["scripts/jelly.luau"]));
      await writable.close();
      return true;
    })()`);
    let folderScriptRestored = false;
    {
      const started = Date.now();
      while (Date.now() - started < 5000) {
        await sleep(150);
        current = await state();
        if (current && current.scriptInfos[0] && current.scriptInfos[0].ok) {
          folderScriptRestored = true;
          break;
        }
      }
    }
    check(folderScriptRestored, "folder watcher hot reload restores valid script");
    await screenshot("editor-desktop-folder-saved.png");

    // High-DPI: physical canvas backing store, dp-scaled RmlUi layout, and pointer mapping.
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 1000,
      height: 700,
      deviceScaleFactor: 2,
      mobile: false,
    });
    await sleep(350);
    const hiDpi = await cdp.evaluate(`(() => {
      const c = document.getElementById("canvas");
      const top = window.__loomisEditor.rect("topbar");
      const row = window.__loomisEditor.rect("node-row-3");
      const s = window.__loomisEditor.state();
      return { cw: c.width, ch: c.height, cssw: c.clientWidth, cssh: c.clientHeight, top, row, mobile: s ? s.mobile : null, dpr: s ? s.dpr : 0 };
    })()`);
    check(hiDpi.cw === 2000 && hiDpi.ch === 1400, `high-DPI canvas backing store uses physical pixels (${hiDpi.cw}x${hiDpi.ch})`);
    check(hiDpi.dpr === 2 && hiDpi.mobile === false, "high-DPI logical viewport keeps desktop layout");
    check(
      hiDpi.top &&
        Math.abs(hiDpi.top.x - 24) <= 1 &&
        Math.abs(hiDpi.top.height - 86) <= 2 &&
        Math.abs(hiDpi.top.width - 2000) <= 2,
      `high-DPI RmlUi layout scales dp units to physical pixels (${JSON.stringify(hiDpi.top)})`,
    );
    if (hiDpi.row) await click(hiDpi.row.cx / 2, hiDpi.row.cy / 2);
    current = await state();
    check(current.selected === 3, `high-DPI pointer mapping picks scene row (${current.selected})`);
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 360,
      height: 640,
      deviceScaleFactor: 2,
      mobile: false,
    });
    await sleep(350);
    const hiDpiNarrow = await cdp.evaluate(`(() => {
      const c = document.getElementById("canvas");
      const s = window.__loomisEditor.state();
      return { cw: c.width, ch: c.height, mobile: s ? s.mobile : null, drawer: s ? s.drawer : null };
    })()`);
    check(hiDpiNarrow.cw === 720 && hiDpiNarrow.ch === 1280, `high-DPI narrow canvas backing store (${hiDpiNarrow.cw}x${hiDpiNarrow.ch})`);
    check(hiDpiNarrow.mobile === true && hiDpiNarrow.drawer === false, "high-DPI narrow logical viewport uses mobile layout");
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: 1280,
      height: 800,
      deviceScaleFactor: 1,
      mobile: false,
    });
    await sleep(350);
    current = await state();
    check(current.dpr === 1 && !current.mobile, "DPR reset restores logical 1280x800 desktop");

    // System clipboard copy/paste through RmlUi and the minimal browser host.
    await clickId("tab-inspector");
    await clickId("node-row-3");
    await clickId("inp-name");
    await selectAllAndType("Clipboard Source");
    await pressEnter();
    current = await state();
    check(current.name === "Clipboard Source", `clipboard setup renames node (${current.name})`);
    await clickId("inp-name");
    await shortcut("a", "KeyA", 2);
    await shortcut("c", "KeyC", 2);
    await sleep(220);
    const systemClipboard = await cdp.evaluate(
      `navigator.clipboard.readText().catch((error) => "ERR:" + error.message)`,
    );
    check(systemClipboard === "Clipboard Source", `Ctrl+C writes field selection to browser clipboard (${systemClipboard})`);
    await selectAllAndType("Clipboard Target");
    await pressEnter();
    await clickId("inp-name");
    await shortcut("a", "KeyA", 2);
    await shortcut("v", "KeyV", 2);
    await sleep(260);
    await pressEnter();
    current = await state();
    check(current.name === "Clipboard Source", `Ctrl+V pastes browser clipboard text (${current.name})`);
    await cdp.evaluate(`navigator.clipboard.writeText("External Clip")`);
    await clickId("inp-name");
    await shortcut("a", "KeyA", 2);
    await shortcut("v", "KeyV", 2);
    await sleep(260);
    await pressEnter();
    current = await state();
    check(current.name === "External Clip", `Ctrl+V reads externally copied clipboard text (${current.name})`);

    // IME composition and soft-keyboard input through the hidden nonvisual textarea.
    await clickId("inp-name");
    await shortcut("a", "KeyA", 2);
    const imeStart = await cdp.evaluate(`(() => {
      const input = document.querySelector("textarea");
      if (!input) return { error: "missing hidden input" };
      const style = getComputedStyle(input);
      input.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true, data: "" }));
      input.dispatchEvent(new CompositionEvent("compositionupdate", { bubbles: true, data: "にほ" }));
      return {
        active: window.__loomisEditor.textInputActive(),
        opacity: style.opacity,
        pointerEvents: style.pointerEvents,
        textareaCount: document.querySelectorAll("textarea").length,
        controlCount: document.querySelectorAll("input,select,button").length,
        preedit: window.__loomisEditor.textInputValue(),
      };
    })()`);
    check(imeStart.active === true, "focused field activates the RmlUi text input context");
    check(
      imeStart.opacity === "0" && imeStart.pointerEvents === "none" && imeStart.textareaCount === 1 && imeStart.controlCount === 0,
      `browser IME sink is one nonvisual textarea with no visible DOM controls (${JSON.stringify(imeStart)})`,
    );
    check(imeStart.preedit === "にほ", `IME compositionupdate renders preedit in RmlUi (${imeStart.preedit})`);
    const imeCommit = await cdp.evaluate(`(() => {
      const input = document.querySelector("textarea");
      input.dispatchEvent(new CompositionEvent("compositionupdate", { bubbles: true, data: "日本" }));
      const during = window.__loomisEditor.textInputValue();
      input.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "日本" }));
      return { during, after: window.__loomisEditor.textInputValue() };
    })()`);
    check(
      imeCommit.during === "日本" && imeCommit.after === "日本",
      `IME preedit updates and commits UTF-8 text (${JSON.stringify(imeCommit)})`,
    );
    await pressEnter();
    current = await state();
    check(current.name === "日本", `IME commit edits the inspector field (${current.name})`);

    await clickId("inp-name");
    await shortcut("a", "KeyA", 2);
    const softInput = await cdp.evaluate(`(() => {
      const input = document.querySelector("textarea");
      if (!input) return { ok: false };
      const event = new InputEvent("beforeinput", {
        bubbles: true,
        cancelable: true,
        inputType: "insertText",
        data: "Soft Keys",
      });
      const notCancelled = input.dispatchEvent(event);
      return { ok: true, prevented: !notCancelled, value: window.__loomisEditor.textInputValue() };
    })()`);
    check(
      softInput.ok && softInput.prevented && softInput.value === "Soft Keys",
      `soft-keyboard beforeinput edits the RmlUi field (${JSON.stringify(softInput)})`,
    );
    await pressEnter();
    current = await state();
    check(current.name === "Soft Keys", `soft-keyboard edit commits (${current.name})`);

    // Resizable/dockable desktop panels and virtualized scene list.
    const scenePanelBefore = await rect("scene-panel");
    const sceneSplitter = await rect("split-scene");
    check(scenePanelBefore !== null && sceneSplitter !== null, "desktop panel splitters are rendered");
    if (scenePanelBefore && sceneSplitter) {
      await dragBetween(sceneSplitter.cx, sceneSplitter.cy, sceneSplitter.cx + 44, sceneSplitter.cy);
      await sleep(180);
      const scenePanelAfter = await rect("scene-panel");
      check(
        scenePanelAfter && scenePanelAfter.width > scenePanelBefore.width + 30,
        `dragging scene splitter resizes scene panel (${scenePanelBefore.width} -> ${scenePanelAfter ? scenePanelAfter.width : "null"})`,
      );
    }
    await clickId("btn-dock-side");
    await sleep(180);
    const sideDockedLeft = await rect("side-panel");
    const sceneDockedLeft = await rect("scene-panel");
    check(
      sideDockedLeft && sceneDockedLeft && sideDockedLeft.x < sceneDockedLeft.x,
      `dock side panel left reorders workspace (${JSON.stringify([sideDockedLeft, sceneDockedLeft])})`,
    );
    await clickId("btn-dock-side");
    await sleep(180);
    const sideDockedRight = await rect("side-panel");
    const sceneDockedRight = await rect("scene-panel");
    check(
      sideDockedRight && sceneDockedRight && sideDockedRight.x > sceneDockedRight.x,
      `dock side panel returns right (${JSON.stringify([sideDockedRight, sceneDockedRight])})`,
    );
    await clickId("tab-tools");
    await clickId("btn-reset-layout");
    await sleep(180);
    const sceneResetPanel = await rect("scene-panel");
    check(sceneResetPanel && Math.abs(sceneResetPanel.width - 240) <= 4, `reset panels restores default widths (${sceneResetPanel ? sceneResetPanel.width : "null"})`);

    const nodeCountBeforeVirtual = (await state()).nodes;
    const addedVirtual = await cdp.evaluate("window.__loomisEditor.addNodes(140)");
    await sleep(220);
    current = await state();
    check(
      addedVirtual === 140 && current.nodes === nodeCountBeforeVirtual + 140,
      `large scene nodes added for virtualization test (${nodeCountBeforeVirtual} -> ${current.nodes})`,
    );
    const initialVirtualChildren = await cdp.evaluate(`window.__loomisEditor.childCount("scene-list")`);
    check(
      initialVirtualChildren > 0 && initialVirtualChildren < 60,
      `scene list virtualizes large scene (${initialVirtualChildren} rendered children)`,
    );
    check((await rect("node-row-0")) !== null, "virtualized scene list renders initial rows");
    const sceneListBox = await rect("scene-list");
    if (sceneListBox) {
      await wheel(sceneListBox.cx, sceneListBox.cy, 100);
      await sleep(180);
      check((await rect("node-row-0")) === null, "scrolling scene list updates virtual window");
      const scrolledVirtualChildren = await cdp.evaluate(`window.__loomisEditor.childCount("scene-list")`);
      check(scrolledVirtualChildren < 60, `scrolled scene list stays virtualized (${scrolledVirtualChildren} rendered children)`);
      const visibleVirtualRow = await cdp.evaluate(`(() => {
        const list = window.__loomisEditor.rect("scene-list");
        const total = window.__loomisEditor.state().nodes;
        if (!list) return null;
        for (let index = 1; index < total; index += 1) {
          const row = window.__loomisEditor.rect("node-row-" + index);
          if (!row) continue;
          if (row.cx >= list.x && row.cx <= list.x + list.width && row.cy >= list.y && row.cy <= list.y + list.height) {
            return { index, ...row };
          }
        }
        return null;
      })()`);
      check(visibleVirtualRow !== null, "scrolled scene list renders later virtual rows");
      if (visibleVirtualRow) {
        await click(visibleVirtualRow.cx, visibleVirtualRow.cy);
        await sleep(140);
        current = await state();
        check(
          current.selected === visibleVirtualRow.index && current.name.startsWith("Debug Node"),
          `selecting a virtualized row works (${current.selected} ${current.name})`,
        );
      }
    } else {
      errors.push("scene-list rect missing for virtualization test");
    }

    // Fallback persistence: OPFS reopen, Download ZIP, and Import Files.
    const fallbackOpened = await cdp.evaluate(`window.__loomisEditor.openFallbackProject()`);
    await sleep(280);
    current = await state();
    check(
      fallbackOpened === true && current.folder === "browser storage" && current.nodes === 8 && current.scenes === 2,
      `browser storage fallback project reopens persisted edits (${JSON.stringify({ fallbackOpened, folder: current.folder, nodes: current.nodes })})`,
    );
    await clickId("tab-file");
    check(
      (await rect("btn-import-project")) !== null && (await rect("btn-download-project")) !== null,
      "Import Files and Download ZIP controls are present",
    );
    await cdp.evaluate(`(() => {
      window.__loomisOriginalCreateObjectURL = URL.createObjectURL;
      window.__loomisOriginalAnchorClick = HTMLAnchorElement.prototype.click;
      window.__loomisDownload = null;
      URL.createObjectURL = (blob) => {
        window.__loomisDownloadBlob = blob;
        return window.__loomisOriginalCreateObjectURL.call(URL, blob);
      };
      HTMLAnchorElement.prototype.click = function () {
        window.__loomisDownload = { name: this.download, href: this.href };
      };
    })()`);
    await clickId("btn-download-project");
    await sleep(220);
    const zipInfo = await cdp.evaluate(`(async () => {
      const blob = window.__loomisDownloadBlob;
      const download = window.__loomisDownload;
      URL.createObjectURL = window.__loomisOriginalCreateObjectURL;
      HTMLAnchorElement.prototype.click = window.__loomisOriginalAnchorClick;
      if (!blob) return null;
      const bytes = new Uint8Array(await blob.arrayBuffer());
      const hasText = (needle) => {
        const encoded = new TextEncoder().encode(needle);
        outer: for (let i = 0; i + encoded.length <= bytes.length; i += 1) {
          for (let j = 0; j < encoded.length; j += 1) {
            if (bytes[i + j] !== encoded[j]) continue outer;
          }
          return true;
        }
        return false;
      };
      return {
        name: download ? download.name : "",
        size: bytes.length,
        signature: bytes[0] === 0x50 && bytes[1] === 0x4b && bytes[2] === 3 && bytes[3] === 4,
        manifest: hasText("loomis.project"),
        scene: hasText("scenes/main.scene"),
        script: hasText("scripts/jelly.luau"),
        mesh: hasText("assets/pyramid.obj"),
      };
    })()`);
    check(
      zipInfo && zipInfo.signature && zipInfo.name === "loomis-project.zip" && zipInfo.manifest && zipInfo.scene && zipInfo.script && zipInfo.mesh,
      `Download ZIP builds a project archive (${JSON.stringify(zipInfo)})`,
    );
    current = await state();
    check(current.status.includes("Prepared project ZIP download"), `Download ZIP reports archive summary (${current.status})`);

    const imported = await cdp.evaluate(`(async () => {
      const originals = window.__loomisSmokeOriginals || {};
      const entries = {};
      for (const [relative, bytes] of Object.entries(originals)) entries[relative] = Array.from(bytes);
      if (!entries["loomis.project"]) return { ok: false, reason: "missing originals" };
      const ok = await window.__loomisEditor.importProjectFiles(entries);
      return { ok, count: Object.keys(entries).length };
    })()`);
    await sleep(320);
    current = await state();
    check(
      imported.ok === true && current.folder === "browser storage" && current.nodes === 7 && current.scenes === 2 &&
        current.status.includes("Opened 10 project files"),
      `Import Files reopens a project folder in any browser (${JSON.stringify({ imported, status: current.status, nodes: current.nodes })})`,
    );

    // Optional world geometry: terrain appears only once an entity has render.Terrain3D.
    await cdp.evaluate("window.__loomisEditor.resetFrameStats()");
    await clickId("btn-add-terrain");
    const terrainStarted = Date.now();
    let terrainElapsedMs = 0;
    let terrainSettled = false;
    let terrainState = null;
    {
      const started = Date.now();
      while (Date.now() - started < 15000) {
        await sleep(150);
        terrainState = await state();
        if (
          terrainState &&
          terrainState.terrainChunks > 0 &&
          !terrainState.terrainBusy &&
          terrainState.terrainResident >= 40
        ) {
          terrainElapsedMs = Date.now() - terrainStarted;
          terrainSettled = true;
          break;
        }
      }
    }
    check(
      terrainSettled,
      `terrain streams and renders chunks (${JSON.stringify(terrainState && {
        drawn: terrainState.terrainChunks,
        resident: terrainState.terrainResident,
        triangles: terrainState.terrainTriangles,
        residentLods: terrainState.terrainResidentLods,
        busy: terrainState.terrainBusy,
      })})`,
    );
    check(
      terrainState && terrainState.terrainTriangles > 1000,
      `terrain draws real chunk triangle geometry (${terrainState ? terrainState.terrainTriangles : 0})`,
    );
    check(
      terrainState &&
        terrainState.terrainResidentLods[0] > 0 &&
        terrainState.terrainResidentLods[1] > 0 &&
        terrainState.terrainResidentLods[2] > 0,
      `terrain streams full, coarse, and far LOD rings (${terrainState ? terrainState.terrainResidentLods : "null"})`,
    );
    await screenshot("editor-desktop-terrain.png");
    await clickId("tab-inspector");
    check((await rect("inp-terrain-amplitude")) !== null, "terrain component inspector visible");
    const terrainBuildsBefore = terrainState ? terrainState.terrainBuilds : 0;
    await clickId("inp-terrain-amplitude");
    await selectAllAndType("10");
    await pressEnter();
    let terrainEditCommitted = false;
    let terrainSawBusy = false;
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        current = await state();
        if (current && current.status.includes("Updated terrain.amplitude")) {
          terrainEditCommitted = true;
          if (current.terrainBusy) terrainSawBusy = true;
          break;
        }
        await sleep(100);
      }
    }
    check(
      terrainEditCommitted,
      `terrain parameter edit commits (${current ? current.status : "null"})`,
    );
    let terrainRebuilt = false;
    {
      const started = Date.now();
      while (Date.now() - started < 15000) {
        await sleep(150);
        current = await state();
        if (
          current &&
          !current.terrainBusy &&
          current.terrainBuilds > terrainBuildsBefore &&
          current.terrainChunks > 0
        ) {
          terrainRebuilt = true;
          break;
        }
      }
    }
    check(
      terrainRebuilt && (terrainSawBusy || current.terrainBuilds > terrainBuildsBefore),
      `terrain parameter edit rebuilds resident chunks (${JSON.stringify(current && {
        buildsBefore: terrainBuildsBefore,
        buildsAfter: current.terrainBuilds,
        drawn: current.terrainChunks,
        sawBusy: terrainSawBusy,
      })})`,
    );

    // Optional SDF solid: geometry only appears once an entity has render.Sdf3D.
    await cdp.evaluate("window.__loomisEditor.resetFrameStats()");
    await clickId("btn-add-sdf");
    const sdfStarted = Date.now();
    let sdfElapsedMs = 0;
    let sdfSettled = false;
    let sdfState = null;
    {
      const started = Date.now();
      while (Date.now() - started < 20000) {
        await sleep(150);
        sdfState = await state();
        if (
          sdfState &&
          sdfState.sdfChunks > 0 &&
          sdfState.sdfTriangles > 100 &&
          !sdfState.sdfBusy
        ) {
          sdfElapsedMs = Date.now() - sdfStarted;
          sdfSettled = true;
          break;
        }
      }
    }
    check(
      sdfSettled,
      `sdf streams and renders surface-nets chunks (${JSON.stringify(sdfState && {
        drawn: sdfState.sdfChunks,
        resident: sdfState.sdfResident,
        triangles: sdfState.sdfTriangles,
        residentLods: sdfState.sdfResidentLods,
        busy: sdfState.sdfBusy,
      })})`,
    );
    await screenshot("editor-desktop-sdf.png");
    await clickId("tab-inspector");
    check((await rect("inp-sdf-operand-size")) !== null, "sdf component inspector visible");
    const sdfBuildsBefore = sdfState ? sdfState.sdfBuilds : 0;
    await clickId("inp-sdf-operand-size");
    await selectAllAndType("1.5");
    await pressEnter();
    let sdfEditCommitted = false;
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        current = await state();
        if (current && current.status.includes("Updated sdf.operand_size")) {
          sdfEditCommitted = true;
          break;
        }
        await sleep(100);
      }
    }
    check(sdfEditCommitted, `sdf parameter edit commits (${current ? current.status : "null"})`);
    let sdfRebuilt = false;
    {
      const started = Date.now();
      while (Date.now() - started < 20000) {
        await sleep(150);
        current = await state();
        if (
          current &&
          !current.sdfBusy &&
          current.sdfBuilds > sdfBuildsBefore &&
          current.sdfChunks > 0
        ) {
          sdfRebuilt = true;
          break;
        }
      }
    }
    check(
      sdfRebuilt,
      `sdf parameter edit rebuilds resident chunks (${JSON.stringify(current && {
        buildsBefore: sdfBuildsBefore,
        buildsAfter: current.sdfBuilds,
        drawn: current.sdfChunks,
      })})`,
    );

    // Optional voxel volume: geometry only appears once an entity has render.Voxel3D.
    await cdp.evaluate("window.__loomisEditor.resetFrameStats()");
    await clickId("btn-add-voxel");
    const voxelStarted = Date.now();
    let voxelElapsedMs = 0;
    let voxelSettled = false;
    let voxelState = null;
    {
      const started = Date.now();
      while (Date.now() - started < 20000) {
        await sleep(150);
        voxelState = await state();
        if (
          voxelState &&
          voxelState.voxelChunks > 0 &&
          voxelState.voxelTriangles > 0 &&
          !voxelState.voxelBusy
        ) {
          voxelElapsedMs = Date.now() - voxelStarted;
          voxelSettled = true;
          break;
        }
      }
    }
    check(
      voxelSettled,
      `voxel streams and renders greedy-meshed chunks (${JSON.stringify(voxelState && {
        drawn: voxelState.voxelChunks,
        resident: voxelState.voxelResident,
        triangles: voxelState.voxelTriangles,
        residentLods: voxelState.voxelResidentLods,
        busy: voxelState.voxelBusy,
      })})`,
    );
    await screenshot("editor-desktop-voxel.png");
    await clickId("tab-inspector");
    check((await rect("inp-voxel-size")) !== null, "voxel component inspector visible");
    const voxelBuildsBefore = voxelState ? voxelState.voxelBuilds : 0;
    await clickId("inp-voxel-size");
    await selectAllAndType("2.5");
    await pressEnter();
    let voxelEditCommitted = false;
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        current = await state();
        if (current && current.status.includes("Updated voxel.size")) {
          voxelEditCommitted = true;
          break;
        }
        await sleep(100);
      }
    }
    check(voxelEditCommitted, `voxel parameter edit commits (${current ? current.status : "null"})`);
    let voxelRebuilt = false;
    {
      const started = Date.now();
      while (Date.now() - started < 20000) {
        await sleep(150);
        current = await state();
        if (
          current &&
          !current.voxelBusy &&
          current.voxelBuilds > voxelBuildsBefore &&
          current.voxelChunks > 0
        ) {
          voxelRebuilt = true;
          break;
        }
      }
    }
    check(
      voxelRebuilt,
      `voxel parameter edit rebuilds resident chunks (${JSON.stringify(current && {
        buildsBefore: voxelBuildsBefore,
        buildsAfter: current.voxelBuilds,
        drawn: current.voxelChunks,
      })})`,
    );

    current = await state();
    check(current && current.profiler.includes("draws") && current.profiler.includes("frame"), `profiler overlay reports frame and draw stats (${current ? current.profiler : "null"})`);
    await clickId("btn-add-tilemap");
    let tilemapAdded = false;
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        await sleep(50);
        current = await state();
        if (current && current.status.includes("Added tilemap")) {
          tilemapAdded = true;
          break;
        }
      }
    }
    check(tilemapAdded, `add tilemap creates node (${current ? current.status : "null"})`);
    await clickId("tab-inspector");
    await sleep(100);
    check((await rect("inp-tilemap-dual-grid")) !== null, "tilemap component inspector visible");
    await clickId("inp-tilemap-dual-grid");
    await selectAllAndType("0");
    await pressEnter();
    let tilemapToggled = false;
    {
      const started = Date.now();
      while (Date.now() - started < 3000) {
        await sleep(50);
        current = await state();
        if (current && current.status.includes("Updated tilemap.dual_grid")) {
          tilemapToggled = true;
          break;
        }
      }
    }
    check(tilemapToggled, `tilemap dual-grid toggle commits (${current ? current.status : "null"})`);

    const waitForStatus = async (substr, timeoutMs = 3000) => {
      const started = Date.now();
      while (Date.now() - started < timeoutMs) {
        await sleep(50);
        current = await state();
        if (current && current.status.includes(substr)) return true;
      }
      return false;
    };

    // Slice 3a / 3b / 4: 2D scene creation, visual tileset palette, dual-grid mask mapping, Play Here.
    const scrollSideToElement = async (id) => {
      const panel = await rect("side-panel");
      if (!panel) return null;
      const sx = Math.round(panel.x + panel.width * 0.5);
      const sy = Math.round(panel.y + panel.height * 0.5);
      for (let step = 0; step < 8; step += 1) {
        const target = await rect(id);
        if (target && target.cy >= panel.y + 40 && target.cy <= panel.y + panel.height - 20) return target;
        const deltaY = target && target.cy < panel.y + 40 ? -240 : 240;
        await cdp.send("Input.dispatchMouseEvent", { type: "mouseWheel", x: sx, y: sy, deltaX: 0, deltaY });
        await sleep(80);
      }
      return rect(id);
    };

    await clickId("tab-tools");
    await sleep(120);
    await scrollSideToElement("tile-add-tileset");
    await clickId("tile-add-tileset");
    check(await waitForStatus("Created tileset"), `create tileset from atlas (${current ? current.status : "null"})`);
    await sleep(120);
    await clickId("btn-new-scene-2d");
    check(await waitForStatus("Created 2D scene"), `new 2D scene action (${current ? current.status : "null"})`);
    await sleep(150);
    const p1 = await scrollSideToElement("palette-tile-1");
    check(p1 !== null, "visual atlas palette tile 1 rendered");
    const p2 = await scrollSideToElement("palette-tile-2");
    check(p2 !== null, "visual atlas palette tile 2 rendered");
    await clickId("palette-tile-2");
    check(await waitForStatus("Palette tile 2"), `selecting visual palette tile updates state (${current ? current.status : "null"})`);

    await scrollSideToElement("tile-add-auto");
    await clickId("tile-add-auto");
    check(await waitForStatus("Added dual-grid layer"), `add dual-grid layer (${current ? current.status : "null"})`);
    await sleep(150);
    check((await scrollSideToElement("auto-set-btn-0")) !== null, "auto-tile material pill rendered");
    check((await scrollSideToElement("auto-mask-0")) !== null && (await scrollSideToElement("auto-mask-15")) !== null, "visual 4x4 auto-tile mask grid rendered");
    await screenshot("editor-desktop-tileset-2d.png");
    await scrollSideToElement("auto-mask-5");
    await clickId("auto-mask-5");
    await sleep(80);
    await scrollSideToElement("tile-auto-use-selected");
    await clickId("tile-auto-use-selected");
    check(await waitForStatus("Mapped mask 5 -> tile 2"), `assign selected palette tile to mask 5 (${current ? current.status : "null"})`);
    await scrollSideToElement("tile-auto-clear");
    await clickId("tile-auto-clear");
    check(await waitForStatus("Mapped mask 5 -> tile 0"), `clear mask 5 to transparent (${current ? current.status : "null"})`);
    await scrollSideToElement("tile-auto-use-selected");
    await clickId("tile-auto-use-selected");
    await waitForStatus("Mapped mask 5 -> tile 2");

    // A select-mode single-finger drag pans the 2D camera; a two-finger gesture pans and zooms.
    await clickId("tool-select");
    await sleep(80);
    const cameraBeforeTouchPan = await state();
    const touchViewport = await rect("viewport");
    if (touchViewport) {
      const tx = Math.round(touchViewport.x + touchViewport.width * 0.5);
      const ty = Math.round(touchViewport.y + touchViewport.height * 0.5);
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchStart",
        touchPoints: [{ x: tx, y: ty, id: 1 }],
      });
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchMove",
        touchPoints: [{ x: tx + 48, y: ty + 32, id: 1 }],
      });
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      await sleep(120);
    }
    const cameraAfterTouchPan = await state();
    check(
      cameraBeforeTouchPan && cameraAfterTouchPan &&
        (cameraAfterTouchPan.camera2dCenterX !== cameraBeforeTouchPan.camera2dCenterX ||
          cameraAfterTouchPan.camera2dCenterY !== cameraBeforeTouchPan.camera2dCenterY),
      `single-finger Select drag pans 2D camera (${cameraBeforeTouchPan && cameraBeforeTouchPan.camera2dCenterX},${cameraBeforeTouchPan && cameraBeforeTouchPan.camera2dCenterY} -> ${cameraAfterTouchPan && cameraAfterTouchPan.camera2dCenterX},${cameraAfterTouchPan && cameraAfterTouchPan.camera2dCenterY})`,
    );

    const cameraBeforePinch = await state();
    if (touchViewport) {
      const tx = Math.round(touchViewport.x + touchViewport.width * 0.5);
      const ty = Math.round(touchViewport.y + touchViewport.height * 0.5);
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchStart",
        touchPoints: [
          { x: tx - 40, y: ty, id: 2 },
          { x: tx + 40, y: ty, id: 3 },
        ],
      });
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchMove",
        touchPoints: [
          { x: tx - 75, y: ty - 20, id: 2 },
          { x: tx + 75, y: ty + 20, id: 3 },
        ],
      });
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      await sleep(120);
    }
    const cameraAfterPinch = await state();
    check(
      cameraBeforePinch && cameraAfterPinch && cameraAfterPinch.camera2dHalfHeight < cameraBeforePinch.camera2dHalfHeight,
      `two-finger pinch zooms 2D camera (${cameraBeforePinch && cameraBeforePinch.camera2dHalfHeight} -> ${cameraAfterPinch && cameraAfterPinch.camera2dHalfHeight})`,
    );

    // Touch-paint smoke check using brush tool in 2D viewport (simulated single-finger touch).
    await clickId("tool-brush");
    await sleep(80);
    const vp2d = await rect("viewport");
    if (vp2d) {
      const tx = Math.round(vp2d.x + vp2d.width * 0.5);
      const ty = Math.round(vp2d.y + vp2d.height * 0.5);
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchStart",
        touchPoints: [{ x: tx, y: ty, id: 1 }],
      });
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchMove",
        touchPoints: [{ x: tx + 18, y: ty + 10, id: 1 }],
      });
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchEnd",
        touchPoints: [],
      });
      await sleep(120);
    }

    // Play Here with Camera2D and authored tilemap, then stop back to zero idle redraws.
    await clickId("tab-file");
    await sleep(100);
    await clickId("btn-play-here");
    await sleep(250);
    current = await state();
    check(current && current.playing, `Play Here starts 2D scene (${current ? current.status : "null"})`);
    await clickId("btn-play");
    await sleep(200);
    current = await state();
    check(current && !current.playing, "Play Here stops cleanly");
    const idle2dA = await frames();
    await sleep(300);
    const idle2dB = await frames();
    check(idle2dA === idle2dB, `stopping 2D play returns to idle redraws (${idle2dA} -> ${idle2dB})`);

    const browserLoadBudgetMs = 20000;
    const browserAvgFrameBudgetMs = 600;
    const browserP95FrameBudgetMs = 1200;
    const terrainFrameAvg = terrainState ? terrainState.frameAvgMs : 0;
    const terrainFrameP95 = terrainState ? terrainState.frameP95Ms : 0;
    const terrainFrameSamples = terrainState ? terrainState.frameSamples : 0;
    const sdfFrameAvg = sdfState ? sdfState.frameAvgMs : 0;
    const sdfFrameP95 = sdfState ? sdfState.frameP95Ms : 0;
    const sdfFrameSamples = sdfState ? sdfState.frameSamples : 0;
    const voxelFrameAvg = voxelState ? voxelState.frameAvgMs : 0;
    const voxelFrameP95 = voxelState ? voxelState.frameP95Ms : 0;
    const voxelFrameSamples = voxelState ? voxelState.frameSamples : 0;
    console.log(
      `BENCH browser terrain_ms=${terrainElapsedMs} avg_frame_ms=${terrainFrameAvg.toFixed(1)} p95_frame_ms=${terrainFrameP95.toFixed(1)} ` +
      `sdf_ms=${sdfElapsedMs} avg_frame_ms=${sdfFrameAvg.toFixed(1)} p95_frame_ms=${sdfFrameP95.toFixed(1)} ` +
      `voxel_ms=${voxelElapsedMs} avg_frame_ms=${voxelFrameAvg.toFixed(1)} p95_frame_ms=${voxelFrameP95.toFixed(1)} ` +
      `budget_ms=${browserLoadBudgetMs} avg_budget_ms=${browserAvgFrameBudgetMs} p95_budget_ms=${browserP95FrameBudgetMs}`,
    );
    check(
      terrainElapsedMs > 0 && terrainElapsedMs < browserLoadBudgetMs &&
        sdfElapsedMs > 0 && sdfElapsedMs < browserLoadBudgetMs &&
        voxelElapsedMs > 0 && voxelElapsedMs < browserLoadBudgetMs,
      `browser streaming load budgets (terrain=${terrainElapsedMs}ms, sdf=${sdfElapsedMs}ms, voxel=${voxelElapsedMs}ms)`,
    );
    check(
      terrainFrameSamples > 0 && terrainFrameAvg < browserAvgFrameBudgetMs && terrainFrameP95 < browserP95FrameBudgetMs &&
        sdfFrameSamples > 0 && sdfFrameAvg < browserAvgFrameBudgetMs && sdfFrameP95 < browserP95FrameBudgetMs &&
        voxelFrameSamples > 0 && voxelFrameAvg < browserAvgFrameBudgetMs && voxelFrameP95 < browserP95FrameBudgetMs,
      `browser streaming frame budgets (avg=${terrainFrameAvg.toFixed(1)}/${sdfFrameAvg.toFixed(1)}/${voxelFrameAvg.toFixed(1)}ms, ` +
      `p95=${terrainFrameP95.toFixed(1)}/${sdfFrameP95.toFixed(1)}/${voxelFrameP95.toFixed(1)}ms)`,
    );

    const exceptionEvents = cdp.events.filter(
      (event) =>
        event.method === "Runtime.exceptionThrown" ||
        (event.method === "Runtime.consoleAPICalled" && event.params.type === "error"),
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
