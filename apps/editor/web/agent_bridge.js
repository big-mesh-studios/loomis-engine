// Optional outbound connection from the static web editor to an agent relay.
//
// Nothing here runs unless the page was opened with an explicit relay configuration. The
// built editor therefore still works as a plain static site (including GitHub Pages). The
// relay is a separate service; it does not serve the editor and has no special build step.
//
// Configure in the URL fragment so the token never reaches the static host:
//   #agentRelay=ws%3A%2F%2F127.0.0.1%3A8765%2Feditor&agentToken=...
(() => {
  "use strict";

  const STORAGE_KEY = "loomis.agentRelay";
  const MAX_MESSAGE_BYTES = 1024 * 1024;

  function readConfig() {
    const params = new URLSearchParams(window.location.hash.slice(1));
    const relay = params.get("agentRelay");
    const token = params.get("agentToken");
    if (relay && token) {
      const config = { relay, token };
      try {
        window.sessionStorage.setItem(STORAGE_KEY, JSON.stringify(config));
      } catch {}
      try {
        window.history.replaceState(null, "", window.location.pathname + window.location.search);
      } catch {}
      return config;
    }
    try {
      const stored = window.sessionStorage.getItem(STORAGE_KEY);
      if (!stored) return null;
      const parsed = JSON.parse(stored);
      if (parsed && typeof parsed.relay === "string" && typeof parsed.token === "string") return parsed;
    } catch {}
    return null;
  }

  const config = readConfig();
  if (!config) return;

  let relayUrl;
  try {
    relayUrl = new URL(config.relay);
  } catch {
    return;
  }
  if (relayUrl.protocol !== "ws:" && relayUrl.protocol !== "wss:") return;

  // The indicator itself is drawn by the Zig editor UI in the bottom status bar. This script
  // only reports the transport state; it creates no DOM and never covers editor controls.
  let relayState = "connecting";
  function show(state) {
    relayState = state;
    const editor = window.__loomisEditor;
    if (editor && typeof editor.setAgentRelayState === "function") editor.setAgentRelayState(state);
  }

  function sleep(ms) {
    return new Promise((resolve) => window.setTimeout(resolve, ms));
  }

  async function waitForEditor() {
    for (let attempt = 0; attempt < 600; attempt += 1) {
      const editor = window.__loomisEditor;
      if (editor && typeof editor.agentRequest === "function" && editor.frames > 0) {
        if (typeof editor.setAgentRelayState === "function") editor.setAgentRelayState(relayState);
        return editor;
      }
      await sleep(50);
    }
    return null;
  }

  function failure(message) {
    return JSON.stringify({
      api_version: 1,
      ok: false,
      error: { code: "unavailable", message },
    });
  }

  let socket = null;
  let stopped = false;
  let retryMs = 800;

  async function handleRequest(ws, editor, message) {
    let payload;
    let request = null;
    try {
      request = JSON.parse(message.payload);
    } catch {}
    try {
      if (request && request.name === "editor.capture_view") {
        const stateText = editor.agentRequest(JSON.stringify({ kind: "query", name: "editor.get_state", arguments: {} }));
        const state = JSON.parse(stateText);
        const revision = typeof state.revision === "number" ? state.revision : null;
        const options = request.arguments && typeof request.arguments === "object" ? request.arguments : {};
        const image = await editor.captureView({ viewport_only: Boolean(options.viewport_only) });
        payload = JSON.stringify({
          api_version: 1,
          ok: true,
          revision,
          data: {
            ...image,
            viewport_only: Boolean(options.viewport_only),
            revision,
            scene_name: state.ok && state.data ? state.data.scene_name : "",
          },
        });
      } else {
        payload = editor.agentRequest(message.payload);
      }
    } catch (error) {
      payload = failure(error && error.message ? error.message : "Editor request failed");
    }
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify({ type: "response", id: message.id, payload }));
    }
  }

  async function connect() {
    if (stopped) return;
    show("connecting");
    const editor = await waitForEditor();
    if (!editor) {
      show("unavailable");
      return;
    }
    if (stopped) return;

    const ws = new WebSocket(relayUrl.href);
    socket = ws;

    ws.addEventListener("open", () => {
      ws.send(JSON.stringify({
        type: "hello",
        token: config.token,
        page: window.location.origin + window.location.pathname,
        editor: "loomis-web",
      }));
    });

    ws.addEventListener("message", (event) => {
      if (typeof event.data !== "string" || event.data.length > MAX_MESSAGE_BYTES) return;
      let message;
      try {
        message = JSON.parse(event.data);
      } catch {
        return;
      }
      if (message.type === "ready") {
        retryMs = 800;
        show("connected");
        return;
      }
      if (message.type === "request" && typeof message.id === "string" && typeof message.payload === "string") {
        void handleRequest(ws, editor, message).catch((error) => {
          if (ws.readyState === WebSocket.OPEN) {
            ws.send(JSON.stringify({ type: "response", id: message.id, payload: failure(error && error.message ? error.message : "Editor request failed") }));
          }
        });
      }
    });

    ws.addEventListener("close", (event) => {
      if (socket === ws) socket = null;
      if (event.code === 1008 || event.code === 4401) {
        stopped = true;
        show("rejected");
        return;
      }
      if (stopped) return;
      show("reconnecting");
      window.setTimeout(connect, retryMs);
      retryMs = Math.min(retryMs * 2, 10000);
    });

    ws.addEventListener("error", () => {});
  }

  window.addEventListener("beforeunload", () => {
    stopped = true;
    if (socket && socket.readyState === WebSocket.OPEN) socket.close(1000, "editor closed");
  });

  connect();
})();
