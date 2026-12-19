// Optional browser interaction smoke test for the Phase 0 spike.
//
// Playwright is test tooling only; it is not part of the engine build. Install it wherever
// you prefer and point NODE_PATH at it, or run this from a directory that can resolve it.
// Set CHROME_PATH to select a Chromium executable; otherwise Playwright's bundled browser is
// used. Start a server for zig-out/web first, for example:
//
//   python3 -m http.server 8765 --bind 127.0.0.1 --directory zig-out/web
//   LOOMIS_URL=http://127.0.0.1:8765/index.html CHROME_PATH=/usr/bin/google-chrome \
//     node spikes/platform/web/smoke.cjs
//
// The optional screenshot paths default to phase0-initial.png and phase0-edited.png in the
// current directory. The shared App tests cover buffer contents; this script proves the
// canvas host receives pointer and keyboard input without DOM input elements.

const { chromium } = require("playwright");

(async () => {
  const options = { headless: true, args: ["--use-gl=angle", "--use-angle=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"] };
  if (process.env.CHROME_PATH) options.executablePath = process.env.CHROME_PATH;

  const browser = await chromium.launch(options);
  const page = await browser.newPage({ viewport: { width: 960, height: 640 }, deviceScaleFactor: 1 });
  const errors = [];
  page.on("pageerror", (error) => errors.push(`pageerror: ${error.message}`));
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`console: ${message.text()}`);
  });

  await page.goto(process.env.LOOMIS_URL || "http://127.0.0.1:8765/index.html");
  await page.waitForTimeout(500);
  await page.screenshot({ path: process.env.LOOMIS_INITIAL_SHOT || "phase0-initial.png" });

  // Panel at 960x640: input field starts at (140, 264), button at (140, 354).
  await page.mouse.click(300, 294);
  await page.keyboard.type("Hello, Loomis!");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.type("X");
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Escape");
  await page.mouse.click(200, 382);
  await page.waitForTimeout(150);
  await page.screenshot({ path: process.env.LOOMIS_EDITED_SHOT || "phase0-edited.png" });

  const domInputs = await page.locator("input, textarea, select, button").count();
  if (domInputs !== 0) errors.push(`expected no DOM controls, found ${domInputs}`);

  console.log(`errors: ${errors.length ? errors.join("\n") : "none"}`);
  await browser.close();
  process.exit(errors.length ? 1 : 0);
})();
