// Optional browser smoke test for the RmlUi retained-UI spike.
//
// Install Playwright wherever you prefer and point NODE_PATH at it, or run from a directory
// that can resolve it. Set CHROME_PATH to select a Chromium executable. Start a server for
// zig-out/rmlui-spike-web first, for example:
//
//   python3 -m http.server 8786 --bind 127.0.0.1 --directory zig-out/rmlui-spike-web
//   LOOMIS_URL=http://127.0.0.1:8786/index.html CHROME_PATH=/usr/bin/google-chrome \
//     node spikes/rmlui/web/smoke.cjs
//
// The test drives the canvas entirely through pointer/keyboard input and checks retained state
// through the facade's read-only debug getters. It also checks that an idle page does not issue
// new animation frames.

const { chromium } = require("playwright");

const url = process.env.LOOMIS_URL || "http://127.0.0.1:8786/index.html";
const outDir = process.env.LOOMIS_SHOT_DIR || ".";

(async () => {
  const options = {
    headless: true,
    args: [
      "--use-gl=angle",
      "--use-angle=swiftshader",
      "--enable-webgl",
      "--ignore-gpu-blocklist",
    ],
  };
  if (process.env.CHROME_PATH) options.executablePath = process.env.CHROME_PATH;

  const browser = await chromium.launch(options);
  const errors = [];
  const page = await browser.newPage({
    viewport: { width: 1100, height: 700 },
    deviceScaleFactor: 1,
  });
  page.on("pageerror", (error) => errors.push(`pageerror: ${error.message}`));
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`console: ${message.text()}`);
  });

  await page.goto(url);
  await page.waitForFunction(() => window.__loomisUi && window.__loomisUi.state() !== null);
  await page.waitForTimeout(250);

  const domControls = await page.locator("input, textarea, select, button").count();
  if (domControls !== 0) errors.push(`expected no DOM controls, found ${domControls}`);

  const initial = await page.evaluate(() => window.__loomisUi.state());
  if (initial.selected !== 2 || initial.name !== "Reception Counter") {
    errors.push(`unexpected initial selection: ${JSON.stringify(initial)}`);
  }
  await page.screenshot({ path: `${outDir}/rmlui-desktop-initial.png` });

  // Event-driven redraw: no new frames while idle.
  const framesBeforeIdle = await page.evaluate(() => window.__loomisUi.frames);
  await page.waitForTimeout(450);
  const framesAfterIdle = await page.evaluate(() => window.__loomisUi.frames);
  if (framesAfterIdle !== framesBeforeIdle) {
    errors.push(`idle redraw detected: ${framesBeforeIdle} -> ${framesAfterIdle}`);
  }

  // Click the "Melty" row (8th row in the scene tree; desktop panel starts under the 44px bar).
  await page.mouse.click(120, 323);
  await page.waitForTimeout(120);
  let state = await page.evaluate(() => window.__loomisUi.state());
  if (state.selected !== 7 || state.name !== "Melty") {
    errors.push(`scene row click did not select Melty: ${JSON.stringify(state)}`);
  }

  // Edit the selected node's name via the inspector text field (right panel, first field).
  await page.mouse.click(960, 136);
  await page.keyboard.press("Control+A");
  await page.keyboard.type("Melty 2");
  await page.keyboard.press("Enter");
  await page.waitForTimeout(120);
  state = await page.evaluate(() => window.__loomisUi.state());
  if (state.name !== "Melty 2") errors.push(`text edit did not apply: ${JSON.stringify(state)}`);

  // Switch to Tools and choose Rotate gizmo.
  await page.mouse.click(800, 65);
  await page.waitForTimeout(80);
  await page.mouse.click(860, 202);
  await page.waitForTimeout(80);
  state = await page.evaluate(() => window.__loomisUi.state());
  if (state.gizmo !== 2) errors.push(`rotate gizmo not selected: ${JSON.stringify(state)}`);
  await page.screenshot({ path: `${outDir}/rmlui-desktop-edited.png` });

  // Mobile layout: viewport must remain full-screen while the drawer is closed.
  await page.setViewportSize({ width: 390, height: 780 });
  await page.waitForTimeout(200);
  state = await page.evaluate(() => window.__loomisUi.state());
  if (!state.mobile || state.drawer) errors.push(`unexpected mobile state: ${JSON.stringify(state)}`);
  await page.screenshot({ path: `${outDir}/rmlui-mobile-closed.png` });

  const mobileFrames = await page.evaluate(() => window.__loomisUi.frames);
  await page.mouse.click(30, 22); // Menu button in the mobile top bar.
  await page.waitForTimeout(150);
  state = await page.evaluate(() => window.__loomisUi.state());
  if (!state.drawer) errors.push(`mobile menu did not open drawer: ${JSON.stringify(state)}`);
  await page.screenshot({ path: `${outDir}/rmlui-mobile-drawer.png` });

  // Open the Inspector tab in the mobile drawer and edit a field.
  await page.mouse.click(204, 70);
  await page.waitForTimeout(120);
  await page.screenshot({ path: `${outDir}/rmlui-mobile-inspector.png` });
  await page.mouse.click(200, 145);
  await page.keyboard.press("Control+A");
  await page.keyboard.type("Melty Mobile");
  await page.keyboard.press("Enter");
  await page.waitForTimeout(120);
  state = await page.evaluate(() => window.__loomisUi.state());
  if (state.name !== "Melty Mobile") errors.push(`mobile text edit did not apply: ${JSON.stringify(state)}`);

  const mobileIdleA = await page.evaluate(() => window.__loomisUi.frames);
  await page.waitForTimeout(350);
  const mobileIdleB = await page.evaluate(() => window.__loomisUi.frames);
  if (mobileIdleB !== mobileIdleA) {
    errors.push(`mobile idle redraw detected: ${mobileIdleA} -> ${mobileIdleB}`);
  }
  if (mobileFrames <= 0) errors.push("no frames were rendered");

  console.log(`state: ${JSON.stringify(await page.evaluate(() => window.__loomisUi.state()))}`);
  console.log(`frames: ${await page.evaluate(() => window.__loomisUi.frames)}`);
  console.log(`errors: ${errors.length ? errors.join("\n") : "none"}`);

  await browser.close();
  process.exit(errors.length ? 1 : 0);
})();
