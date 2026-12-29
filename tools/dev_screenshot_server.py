#!/usr/bin/env python3
"""Serve a built web game with an in-page "send screenshot" button for device testing.

Usage:
    python3 tools/dev_screenshot_server.py [port] [web_dir]

Screenshots are saved under .dev-screenshots/ as PNG files plus a small JSON sidecar, and
.latest.png always points at the most recent upload. The overlay is only injected into the
top-level index.html; production files in web_dir are not modified.
"""

from __future__ import annotations

import json
import sys
import time
import urllib.parse
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / ".dev-screenshots"
MAX_UPLOAD_BYTES = 20 * 1024 * 1024
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

DEV_JS = r"""
(() => {
  "use strict";
  if (window.__loomisScreenshotOverlay) return;
  window.__loomisScreenshotOverlay = true;

  const style = document.createElement("style");
  style.textContent = `
    #loomis-shot-panel {
      position: fixed; z-index: 2147483647; left: 12px; bottom: 12px;
      display: flex; flex-direction: column; gap: 6px; align-items: flex-start;
      font: 14px/1.3 system-ui, sans-serif; color: #e8fbf7;
      background: rgba(6, 22, 28, 0.88); border: 1px solid rgba(120, 220, 210, 0.55);
      border-radius: 12px; padding: 10px; max-width: min(360px, calc(100vw - 24px));
      box-shadow: 0 4px 18px rgba(0,0,0,0.35); box-sizing: border-box;
    }
    #loomis-shot-panel input {
      width: 220px; max-width: 60vw; box-sizing: border-box; padding: 8px 9px;
      border-radius: 8px; border: 1px solid rgba(150,210,205,0.45);
      background: rgba(255,255,255,0.08); color: inherit; font: inherit;
    }
    #loomis-shot-panel button {
      min-height: 44px; padding: 9px 14px; border-radius: 9px; border: 0;
      background: #3eb8aa; color: #062126; font: 700 15px system-ui, sans-serif;
    }
    #loomis-shot-panel button:disabled { opacity: 0.55; }
    #loomis-shot-status { opacity: 0.9; overflow-wrap: anywhere; }
    #loomis-shot-panel.minimized { padding: 6px 8px; }
    #loomis-shot-panel.minimized input, #loomis-shot-panel.minimized #loomis-shot-status { display: none; }
    #loomis-shot-panel.minimized button.capture { display: none; }
  `;
  document.head.appendChild(style);

  const panel = document.createElement("div");
  panel.id = "loomis-shot-panel";
  panel.innerHTML = `
    <button type="button" class="toggle" aria-label="Show or hide screenshot controls">📷</button>
    <input id="loomis-shot-note" type="text" maxlength="240" placeholder="Optional note (what were you doing?)">
    <button type="button" class="capture">Send screenshot</button>
    <div id="loomis-shot-status">Ready</div>
  `;
  document.body.appendChild(panel);

  const toggle = panel.querySelector(".toggle");
  const capture = panel.querySelector(".capture");
  const note = panel.querySelector("#loomis-shot-note");
  const status = panel.querySelector("#loomis-shot-status");

  if (localStorage.getItem("loomis-shot-minimized") === "1") panel.classList.add("minimized");
  toggle.addEventListener("click", () => {
    panel.classList.toggle("minimized");
    localStorage.setItem("loomis-shot-minimized", panel.classList.contains("minimized") ? "1" : "0");
  });

  function setStatus(text) { status.textContent = text; }

  function captureCanvasBlob() {
    return new Promise((resolve) => {
      const canvas = document.getElementById("canvas") || document.querySelector("canvas");
      if (!canvas) { resolve(null); return; }
      requestAnimationFrame(() => {
        canvas.toBlob((blob) => resolve(blob), "image/png");
      });
    });
  }

  async function sendScreenshot() {
    capture.disabled = true;
    setStatus("Capturing...");
    try {
      const blob = await captureCanvasBlob();
      if (!blob) throw new Error("no canvas");
      const query = "?note=" + encodeURIComponent(note.value || "") + "&page=" + encodeURIComponent(location.href);
      const response = await fetch("/__dev_screenshot" + query, {
        method: "POST",
        headers: { "Content-Type": "image/png" },
        body: blob,
      });
      if (!response.ok) throw new Error("server " + response.status);
      const result = await response.json();
      setStatus("Sent #" + result.id + " (" + Math.round(blob.size / 1024) + " KB)");
      note.value = "";
    } catch (error) {
      setStatus("FAILED: " + (error && error.message ? error.message : String(error)));
    } finally {
      capture.disabled = false;
    }
  }

  capture.addEventListener("click", sendScreenshot);
  window.addEventListener("keydown", (event) => {
    if (event.key === "F9") { event.preventDefault(); sendScreenshot(); }
  });
})();
"""


class Handler(SimpleHTTPRequestHandler):
    server_version = "LoomisDevShot/1"

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store, max-age=0")
        super().end_headers()

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("[dev-shot] " + (fmt % args) + "\n")

    def do_GET(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path in ("/", "/index.html", "/dev"):
            self.serve_injected_index()
            return
        if parsed.path == "/__dev_screenshot.js":
            body = DEV_JS.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if parsed.path == "/latest.png":
            latest = OUT_DIR / "latest.png"
            if not latest.exists():
                self.send_error(404, "No screenshot uploaded yet")
                return
            data = latest.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if parsed.path == "/__dev_shots":
            shots = sorted(OUT_DIR.glob("shot-*.json"))
            items = []
            for item in shots[-30:]:
                try:
                    items.append(json.loads(item.read_text(encoding="utf-8")))
                except Exception:
                    pass
            body = json.dumps(items, indent=2).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def serve_injected_index(self) -> None:
        index = Path(self.directory) / "index.html"
        if not index.exists():
            self.send_error(404, "index.html not found; build animal-hospital-web first")
            return
        html = index.read_text(encoding="utf-8")
        tag = '<script src="/__dev_screenshot.js"></script>'
        if tag not in html:
            if "</body>" in html:
                html = html.replace("</body>", tag + "\n</body>", 1)
            else:
                html += tag
        body = html.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path != "/__dev_screenshot":
            self.send_error(404, "unknown upload endpoint")
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_error(400, "invalid content length")
            return
        if length <= 0 or length > MAX_UPLOAD_BYTES:
            self.send_error(413, "screenshot too large or empty")
            return
        payload = self.rfile.read(length)
        if not payload.startswith(PNG_SIGNATURE):
            self.send_error(415, "expected PNG image")
            return

        OUT_DIR.mkdir(parents=True, exist_ok=True)
        now = time.time()
        shot_id = time.strftime("%Y%m%d-%H%M%S", time.localtime(now))
        counter = 1
        while (OUT_DIR / f"shot-{shot_id}.png").exists():
            counter += 1
            shot_id = f"{time.strftime('%Y%m%d-%H%M%S', time.localtime(now))}-{counter}"
        image_path = OUT_DIR / f"shot-{shot_id}.png"
        image_path.write_bytes(payload)
        (OUT_DIR / "latest.png").write_bytes(payload)

        query = urllib.parse.parse_qs(parsed.query)
        meta = {
            "id": shot_id,
            "time": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now)),
            "note": (query.get("note") or [""])[0][:500],
            "page": (query.get("page") or [""])[0][:500],
            "user_agent": self.headers.get("User-Agent", "")[:500],
            "bytes": len(payload),
            "file": image_path.name,
        }
        (OUT_DIR / f"shot-{shot_id}.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
        (OUT_DIR / "latest.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
        sys.stderr.write(
            f"[dev-shot] saved {image_path} ({len(payload)} bytes) note={meta['note']!r}\n"
        )
        body = json.dumps({"ok": True, "id": shot_id, "file": image_path.name}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main() -> int:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8799
    web_dir = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else ROOT / "zig-out" / "animal-hospital-web"
    if not (web_dir / "index.html").exists():
        print(f"error: {web_dir}/index.html not found. Build with: zig build animal-hospital-web", file=sys.stderr)
        return 1
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    handler = lambda *args, **kwargs: Handler(*args, directory=str(web_dir), **kwargs)
    server = ThreadingHTTPServer(("0.0.0.0", port), handler)
    print(f"Animal Hospital dev screenshot server: http://0.0.0.0:{port}/")
    print(f"Serving: {web_dir}")
    print(f"Screenshots: {OUT_DIR} (latest.png is the newest upload)")
    print("In the page, tap 'Send screenshot' (or press F9). The button captures the game canvas only.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
