#!/usr/bin/env python3
"""Relay between the static Loomis web editor and an MCP agent.

This is the separate service in the middle. It does not serve the editor:

    static editor (GitHub Pages or any static host)
          |  outbound WebSocket, authenticated with the editor token
          v
    this relay  <--- Streamable HTTP MCP --- agent
          ^
          |  forwards versioned query/command JSON to the editor tab

Only the editor can register on /editor and only an agent holding the separate agent token can
call /mcp. The editor tab must opt in with a relay URL and editor token in its URL fragment;
opening the normal static editor has no effect on it and opens no connection.

Start locally while serving the static editor on another port:

    ./serve-editor-mcp.sh

Example with a static editor on http://127.0.0.1:8000 and the relay on 8765:

    http://127.0.0.1:8000/#agentRelay=ws%3A%2F%2F127.0.0.1%3A8765%2Feditor&agentToken=...

For GitHub Pages use a TLS-terminating deployment of this relay and pass `--editor-url
https://user.github.io/repo/ --public-url https://relay.example` when starting it. Browsers
on HTTPS pages cannot connect to an insecure ws:// relay.
"""

from __future__ import annotations

import argparse
import base64
import fnmatch
import hashlib
import hmac
import json
import os
import secrets
import socket
import struct
import sys
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVER_NAME = "loomis-editor-relay"
SERVER_VERSION = "0.1.0"
PROTOCOL_VERSIONS = ("2025-06-18", "2025-03-26", "2024-11-05")
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MAX_BODY_BYTES = 1024 * 1024
MAX_WS_BYTES = 32 * 1024 * 1024
TOOL_TIMEOUT_SECONDS = 20.0


# ---------------------------------------------------------------------------------------------
# WebSocket plumbing (the relay is deliberately dependency-free)


class WebSocketClosed(Exception):
    pass


def _recv_exact(sock: socket.socket, count: int) -> bytes:
    chunks = []
    remaining = count
    while remaining > 0:
        chunk = sock.recv(remaining)
        if not chunk:
            raise WebSocketClosed()
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def ws_read_message(sock: socket.socket) -> tuple[int, bytes]:
    """Read one complete data message. Returns (opcode, payload)."""
    fragments = []
    message_opcode = None
    total = 0
    while True:
        first, second = _recv_exact(sock, 2)
        final = bool(first & 0x80)
        opcode = first & 0x0F
        masked = bool(second & 0x80)
        length = second & 0x7F
        if length == 126:
            length = struct.unpack("!H", _recv_exact(sock, 2))[0]
        elif length == 127:
            length = struct.unpack("!Q", _recv_exact(sock, 8))[0]
        if not masked or length > MAX_WS_BYTES:
            raise WebSocketClosed()
        mask = _recv_exact(sock, 4)
        payload = bytearray(_recv_exact(sock, length))
        for index in range(length):
            payload[index] ^= mask[index % 4]
        payload = bytes(payload)

        if opcode == 0x8:  # close
            return 0x8, payload
        if opcode == 0x9:  # ping
            ws_send_frame(sock, 0xA, payload)
            continue
        if opcode == 0xA:  # pong
            continue
        if opcode in (0x1, 0x2):
            if message_opcode is not None:
                raise WebSocketClosed()
            message_opcode = opcode
            fragments = [payload]
            total = len(payload)
        elif opcode == 0x0:
            if message_opcode is None:
                raise WebSocketClosed()
            fragments.append(payload)
            total += len(payload)
        else:
            raise WebSocketClosed()
        if total > MAX_WS_BYTES:
            raise WebSocketClosed()
        if final:
            return message_opcode, b"".join(fragments)


def ws_send_frame(sock: socket.socket, opcode: int, payload: bytes) -> None:
    header = bytearray([0x80 | opcode])
    length = len(payload)
    if length < 126:
        header.append(length)
    elif length < 65536:
        header.append(126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", length))
    sock.sendall(bytes(header) + payload)


# ---------------------------------------------------------------------------------------------
# Editor connections and request forwarding


class PendingRequest:
    def __init__(self) -> None:
        self.event = threading.Event()
        self.payload: str | None = None
        self.error: str | None = None


class EditorConnection:
    def __init__(self, connection_id: str, sock: socket.socket, origin: str | None) -> None:
        self.id = connection_id
        self.sock = sock
        self.origin = origin
        self.send_lock = threading.Lock()
        self.pending: dict[str, PendingRequest] = {}
        self.connected_at = time.time()

    def send_json(self, message: dict) -> None:
        data = json.dumps(message, separators=(",", ":")).encode("utf-8")
        with self.send_lock:
            ws_send_frame(self.sock, 0x1, data)


class Relay:
    def __init__(self, agent_token: str, editor_token: str, allowed_origins: list[str], editor_url: str | None) -> None:
        self.agent_token = agent_token
        self.editor_token = editor_token
        self.allowed_origins = allowed_origins
        self.editor_url = editor_url
        self.lock = threading.RLock()
        self.editors: dict[str, EditorConnection] = {}
        self.active_editor_id: str | None = None
        self.forward_lock = threading.Lock()

    def origin_allowed(self, origin: str | None) -> bool:
        if not self.allowed_origins:
            return True
        if not origin:
            return False
        return any(fnmatch.fnmatch(origin, pattern) for pattern in self.allowed_origins)

    def register(self, connection: EditorConnection) -> None:
        with self.lock:
            self.editors[connection.id] = connection
            self.active_editor_id = connection.id

    def unregister(self, connection: EditorConnection) -> None:
        with self.lock:
            self.editors.pop(connection.id, None)
            if self.active_editor_id == connection.id:
                self.active_editor_id = max(
                    self.editors,
                    key=lambda editor_id: self.editors[editor_id].connected_at,
                    default=None,
                )
            pending = list(connection.pending.values())
            for request in pending:
                request.error = "The editor tab disconnected"
                request.event.set()

    def resolve_response(self, connection: EditorConnection, request_id: str, payload: str) -> None:
        with self.lock:
            request = connection.pending.get(request_id)
            if request is None:
                return
            request.payload = payload
            request.event.set()

    def forward(self, payload: str, timeout: float = TOOL_TIMEOUT_SECONDS) -> dict:
        with self.forward_lock:
            with self.lock:
                connection = self.editors.get(self.active_editor_id) if self.active_editor_id else None
            if connection is None:
                return _control_error("no_editor", "No editor tab is connected to the relay. Open the editor with the relay link first.")

            request_id = uuid.uuid4().hex
            request = PendingRequest()
            with self.lock:
                connection.pending[request_id] = request
            try:
                try:
                    connection.send_json({"type": "request", "id": request_id, "payload": payload})
                except OSError:
                    request.error = "Could not send the request to the editor tab"
                    request.event.set()
                if not request.event.wait(timeout):
                    request.error = "The editor did not respond in time"
                if request.error:
                    return _control_error("unavailable", request.error)
                try:
                    response = json.loads(request.payload or "")
                except json.JSONDecodeError:
                    return _control_error("invalid_response", "The editor returned malformed JSON")
                if not isinstance(response, dict):
                    return _control_error("invalid_response", "The editor returned an unexpected response")
                return response
            finally:
                with self.lock:
                    connection.pending.pop(request_id, None)

    def fragment(self) -> str:
        public = self.editor_url or ""
        query = urllib.parse.urlencode(
            {
                "agentRelay": self.public_ws_url() + "/editor",
                "agentToken": self.editor_token,
            }
        )
        return f"{public}#{query}" if public else f"#{query}"

    def public_ws_url(self) -> str:
        parsed = urllib.parse.urlsplit(self.public_url)
        scheme = {"http": "ws", "https": "wss"}.get(parsed.scheme, parsed.scheme)
        return urllib.parse.urlunsplit((scheme, parsed.netloc, parsed.path.rstrip("/"), "", ""))

    public_url = ""


def _control_error(code: str, message: str) -> dict:
    return {
        "api_version": 1,
        "ok": False,
        "error": {"code": code, "message": message},
    }


# ---------------------------------------------------------------------------------------------
# MCP tool catalog. The descriptions are deliberately about the editor operations, not about
# the web transport. Edits require the revision returned by the most recent read.


def _obj(properties: dict, required: list[str] | None = None) -> dict:
    result = {"type": "object", "properties": properties, "additionalProperties": False}
    if required:
        result["required"] = required
    return result


VEC3 = {"type": "array", "items": {"type": "number"}, "minItems": 3, "maxItems": 3}
TRANSFORM = _obj({"position": VEC3, "rotation_degrees": VEC3, "scale": VEC3})
FULL_TRANSFORM = _obj({"position": VEC3, "rotation_degrees": VEC3, "scale": VEC3}, ["position", "rotation_degrees", "scale"])
REVISION = {"type": "integer", "minimum": 0}
NODE_ID = {"type": "string", "description": "32-character hexadecimal node id from a scene read."}

TOOLS = [
    {
        "name": "editor_get_state",
        "description": "Read the current scene name, document revision, dirty flag, selection, and undo/redo availability.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "editor.get_state",
    },
    {
        "name": "scene_get_tree",
        "description": "Read all nodes in the open scene with ids, parents, names, kinds, flags, and transforms.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "scene.get_tree",
    },
    {
        "name": "scene_get_node",
        "description": "Read one scene node by id.",
        "inputSchema": _obj({"id": NODE_ID}, ["id"]),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "scene.get_node",
    },
    {
        "name": "scene_create_group",
        "description": "Create an empty group node and select it. Read state first and pass its revision. The change is immediately visible and undoable.",
        "inputSchema": _obj(
            {
                "name": {"type": "string", "minLength": 1, "maxLength": 200},
                "parent_id": {"type": ["string", "null"], "description": "Optional parent node id; omit or null for a root-level group."},
                "transform": TRANSFORM,
                "expected_revision": REVISION,
            },
            ["name", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.create",
    },
    {
        "name": "scene_rename_node",
        "description": "Rename a regular scene node. Fails if the document revision is stale, the node is locked, or it belongs to a prefab instance tree.",
        "inputSchema": _obj(
            {"id": NODE_ID, "name": {"type": "string", "minLength": 1, "maxLength": 200}, "expected_revision": REVISION},
            ["id", "name", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.rename",
    },
    {
        "name": "scene_set_node_visible",
        "description": "Show or hide a regular scene node. Requires the latest document revision.",
        "inputSchema": _obj({"id": NODE_ID, "visible": {"type": "boolean"}, "expected_revision": REVISION}, ["id", "visible", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_visible",
    },
    {
        "name": "scene_set_node_locked",
        "description": "Lock or unlock a regular scene node. Unlocking is allowed; other edits to locked nodes fail.",
        "inputSchema": _obj({"id": NODE_ID, "locked": {"type": "boolean"}, "expected_revision": REVISION}, ["id", "locked", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_locked",
    },
    {
        "name": "scene_set_node_parent",
        "description": "Reparent a regular scene node. Set parent_id to null to make it a root node. Cycles are rejected.",
        "inputSchema": _obj({"id": NODE_ID, "parent_id": {"type": ["string", "null"]}, "expected_revision": REVISION}, ["id", "parent_id", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_parent",
    },
    {
        "name": "scene_delete_node",
        "description": "Delete a regular scene node and all of its descendants. Fails if any node in the subtree is locked or belongs to a prefab instance tree, or if it would remove the scene's last root. Undoable.",
        "inputSchema": _obj({"id": NODE_ID, "expected_revision": REVISION}, ["id", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.delete",
    },
    {
        "name": "project_save",
        "description": "Save the current project through the editor's normal save path (project folder, browser storage, or download depending on how the editor was opened). Requires the current revision.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "project.save",
    },
    {
        "name": "schema_list_components",
        "description": "List authorable components and their fields, kinds, defaults, limits, and enum choices. Values supplied to scene_set_component_field use these textual forms, or JSON numbers/booleans/arrays of numbers.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "schema.list_components",
    },
    {
        "name": "scene_add_component",
        "description": "Add a component with its catalog defaults to a regular scene node. Read scene_get_node or schema_list_components first.",
        "inputSchema": _obj({"id": NODE_ID, "component": {"type": "string"}, "expected_revision": REVISION}, ["id", "component", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.add_component",
    },
    {
        "name": "scene_remove_component",
        "description": "Remove a component from a regular scene node.",
        "inputSchema": _obj({"id": NODE_ID, "component": {"type": "string"}, "expected_revision": REVISION}, ["id", "component", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.remove_component",
    },
    {
        "name": "scene_set_component_field",
        "description": "Set one field on a component already attached to a regular scene node. Use schema_list_components for names and default textual forms; strings, numbers, booleans, and numeric arrays are accepted.",
        "inputSchema": _obj({"id": NODE_ID, "component": {"type": "string"}, "field": {"type": "string"}, "value": {}, "expected_revision": REVISION}, ["id", "component", "field", "value", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_field",
    },
    {
        "name": "scene_clear_component_field",
        "description": "Remove an explicit field override so the component field falls back to its default.",
        "inputSchema": _obj({"id": NODE_ID, "component": {"type": "string"}, "field": {"type": "string"}, "expected_revision": REVISION}, ["id", "component", "field", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.clear_field",
    },
    {
        "name": "scene_create_cube",
        "description": "Create a built-in mesh cube under the scene root (or parent_id) with the editor's default cube material and transform. Undoable.",
        "inputSchema": _obj({"name": {"type": "string", "maxLength": 200}, "parent_id": {"type": ["string", "null"]}, "transform": TRANSFORM, "expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.create_cube",
    },
    {
        "name": "scene_duplicate_node",
        "description": "Duplicate a regular node and its descendants. Prefab instances are rejected until prefab-aware duplication exists.",
        "inputSchema": _obj({"id": NODE_ID, "expected_revision": REVISION}, ["id", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.duplicate",
    },
    {
        "name": "prefab_get_edit_state",
        "description": "Read whether a prefab source is currently open as the editable document, its name, and whether its source buffer is dirty.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "prefab.get_edit_state",
    },
    {
        "name": "prefab_inspect_instance",
        "description": "List a prefab instance's source nodes and added nodes with their prefab-local ids, parent ids, names, kinds, and whether each is an addition. Use these local ids for prefab override commands.",
        "inputSchema": _obj({"id": NODE_ID}, ["id"]),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "prefab.inspect_instance",
    },
    {
        "name": "prefab_set_child_transform",
        "description": "Replace the transform of a source or added prefab child as an instance override. The transform is the child's effective transform in prefab-instance space; omitted components are rejected. Read prefab_inspect_instance first.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "transform": FULL_TRANSFORM, "expected_revision": REVISION}, ["instance_id", "local_id", "transform", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.set_child_transform",
    },
    {
        "name": "prefab_reset_child_transform",
        "description": "Remove a prefab child's transform override or reset an added child's transform to identity.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "expected_revision": REVISION}, ["instance_id", "local_id", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.reset_child_transform",
    },
    {
        "name": "prefab_set_child_visible",
        "description": "Set visibility for a prefab child as an instance override or added-child edit.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "visible": {"type": "boolean"}, "expected_revision": REVISION}, ["instance_id", "local_id", "visible", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.set_child_visible",
    },
    {
        "name": "prefab_remove_child",
        "description": "Remove a prefab source child from this instance via a removal override, or delete an added child from the instance. The source asset is not changed.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "expected_revision": REVISION}, ["instance_id", "local_id", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.remove_child",
    },
    {
        "name": "prefab_set_child_field",
        "description": "Set a component field override on a source prefab child or edit an added child's component field. Use schema_list_components for field names and value forms; the component must exist on the child.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "component": {"type": "string"}, "field": {"type": "string"}, "value": {}, "expected_revision": REVISION}, ["instance_id", "local_id", "component", "field", "value", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.set_child_field",
    },
    {
        "name": "prefab_clear_child_field",
        "description": "Clear a component field override on a source prefab child or reset an added child's field to its default.",
        "inputSchema": _obj({"instance_id": NODE_ID, "local_id": NODE_ID, "added": {"type": "boolean"}, "component": {"type": "string"}, "field": {"type": "string"}, "expected_revision": REVISION}, ["instance_id", "local_id", "component", "field", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.clear_child_field",
    },
    {
        "name": "prefab_open_source",
        "description": "Open an existing healthy prefab source as the editable document. The open scene is flushed first and restored when the prefab edit finishes. Use the normal node/component commands to edit the source, then prefab_finish_edit or prefab_save_edit.",
        "inputSchema": _obj({"name": {"type": "string"}, "expected_revision": REVISION}, ["name", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.open_source",
    },
    {
        "name": "prefab_finish_edit",
        "description": "Commit source changes into the prefab document, leave prefab editing, restore the open scene, update instances in memory, and revalidate. Persisting the prefab file still requires prefab_save_edit or project_save.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.finish_edit",
    },
    {
        "name": "prefab_save_edit",
        "description": "Save the currently open prefab source through the editor's normal prefab save path and update its in-memory source. The prefab remains open for further editing.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.save_edit",
    },
    {
        "name": "editor_set_playing",
        "description": "Start or stop Play mode through the editor's normal validation and forked-world path. The result reports whether the requested state was reached.",
        "inputSchema": _obj({"playing": {"type": "boolean"}}, ["playing"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "editor.set_playing",
    },
    {
        "name": "editor_reset_camera",
        "description": "Reset the editor viewport camera to its authored/default view.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "editor.reset_camera",
    },
    {
        "name": "editor_set_panel",
        "description": "Switch the visible editor side panel. Presentation only; does not alter the document revision.",
        "inputSchema": _obj({"panel": {"type": "string", "enum": ["scene", "tools", "inspector", "reference", "file", "scripts", "assets", "data"]}}, ["panel"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "editor.set_panel",
    },
    {
        "name": "editor_set_tool",
        "description": "Select an authoring tool in the editor.",
        "inputSchema": _obj({"tool": {"type": "string", "enum": ["select", "walls", "prop", "image", "brush", "eraser", "rectangle", "flood_fill", "eyedropper"]}}, ["tool"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "editor.set_tool",
    },
    {
        "name": "editor_set_gizmo",
        "description": "Select the transform gizmo mode.",
        "inputSchema": _obj({"mode": {"type": "string", "enum": ["none", "move", "rotate", "scale"]}}, ["mode"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "editor.set_gizmo",
    },
    {
        "name": "asset_list",
        "description": "List assets in the editor asset catalog with kind, name, path, load status, and diagnostic detail. Optionally filter by kind such as prefab, texture, mesh, model, script, tileset, tilemap, or level.",
        "inputSchema": _obj({"kind": {"type": "string"}}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "asset.list",
    },
    {
        "name": "asset_import_model",
        "description": "Import or replace a Loomis model-definition asset from .lmdef source text. New assets are written under models/<name>.lmdef and added to the project manifest. Replacing requires replace=true and cannot change parameter names/types while the model is loaded.",
        "inputSchema": _obj({"name": {"type": "string", "maxLength": 64}, "source": {"type": "string"}, "replace": {"type": "boolean"}, "expected_revision": REVISION}, ["name", "source", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "asset.import_model",
    },
    {
        "name": "asset_delete_model",
        "description": "Delete an imported model-definition asset, its source file, and its manifest entry. Refuses built-in models and definitions still referenced by any scene or prefab model instance.",
        "inputSchema": _obj({"name": {"type": "string"}, "expected_revision": REVISION}, ["name", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "asset.delete_model",
    },
    {
        "name": "tilemap_get_state",
        "description": "Read the active tilemap authoring state: active tilemap and tileset names, dimensions, active layer, palette tile, and layers.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "tilemap.get_state",
    },
    {
        "name": "tilemap_create_node",
        "description": "Create a tilemap scene node linked to the active/default authored tilemap and select it.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.create_node",
    },
    {
        "name": "tilemap_add_layer",
        "description": "Add a plain authoring layer to the active tilemap.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.add_layer",
    },
    {
        "name": "tilemap_set_active_layer",
        "description": "Choose the active layer index in the active tilemap for subsequent tile commands. Read tilemap_get_state for layer indexes.",
        "inputSchema": _obj({"layer": {"type": "integer", "minimum": 0}}, ["layer"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.set_active_layer",
    },
    {
        "name": "tilemap_set_tile",
        "description": "Set one cell on the active, visible, unlocked layer of the active tilemap. The value is a tileset tile id; use 0 to erase. Recorded as an undoable tilemap edit.",
        "inputSchema": _obj({"x": {"type": "integer", "minimum": 0}, "y": {"type": "integer", "minimum": 0}, "value": {"type": "integer", "minimum": 0}}, ["x", "y", "value"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.set_tile",
    },
    {
        "name": "tilemap_set_tile_flags",
        "description": "Set per-tile collision flags on a tileset (defaults to the active tileset). Bit 1 solid, bit 2 water, bit 4 hazard; flags 0..7. Invalidates cached tilemap collision masks and persists through normal project save.",
        "inputSchema": _obj({"tile": {"type": "integer", "minimum": 1}, "flags": {"type": "integer", "minimum": 0, "maximum": 7}, "tileset": {"type": "string"}}, ["tile", "flags"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.set_tile_flags",
    },
    {
        "name": "tilemap_set_palette_tile",
        "description": "Choose the active palette tile id used by interactive tile tools.",
        "inputSchema": _obj({"value": {"type": "integer", "minimum": 0}}, ["value"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "tilemap.set_palette_tile",
    },
    {
        "name": "pixel_editor_get_state",
        "description": "Read the open pixel document: asset name/path, dimensions, dirty flag, and pixel undo/redo availability.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "pixel_editor.get_state",
    },
    {
        "name": "pixel_editor_get_pixel",
        "description": "Read one RGBA pixel from the open pixel document.",
        "inputSchema": _obj({"x": {"type": "integer", "minimum": 0}, "y": {"type": "integer", "minimum": 0}}, ["x", "y"]),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "pixel_editor.get_pixel",
    },
    {
        "name": "pixel_editor_open",
        "description": "Open an existing texture or tileset image asset in the built-in pixel editor. Refuses to replace a dirty pixel document.",
        "inputSchema": _obj({"name": {"type": "string"}}, ["name"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.open",
    },
    {
        "name": "pixel_editor_set_pixel",
        "description": "Set one pixel RGBA value, or flood-fill the connected region when fill=true. Pixel edits are undoable in the pixel document but remain unsaved until pixel_editor_save.",
        "inputSchema": _obj({"x": {"type": "integer", "minimum": 0}, "y": {"type": "integer", "minimum": 0}, "color": {"type": "array", "items": {"type": "integer", "minimum": 0, "maximum": 255}, "minItems": 4, "maxItems": 4}, "fill": {"type": "boolean"}}, ["x", "y", "color"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.set_pixel",
    },
    {
        "name": "pixel_editor_undo",
        "description": "Undo one pixel-document edit.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.undo",
    },
    {
        "name": "pixel_editor_redo",
        "description": "Redo one pixel-document edit.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.redo",
    },
    {
        "name": "pixel_editor_save",
        "description": "Save the open pixel document as PNG through the editor's normal source path and refresh its texture preview.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.save",
    },
    {
        "name": "pixel_editor_close",
        "description": "Close the pixel editor. Fails if the document has unsaved changes unless discard=true.",
        "inputSchema": _obj({"discard": {"type": "boolean"}}),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "pixel_editor.close",
    },
    {
        "name": "prefab_place",
        "description": "Place an existing healthy prefab asset as a prefab-instance node under parent_id or the default scene root. The new instance is immediately visible and undoable.",
        "inputSchema": _obj({"name": {"type": "string"}, "parent_id": {"type": ["string", "null"]}, "position": VEC3, "expected_revision": REVISION}, ["name", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.place",
    },
    {
        "name": "prefab_promote",
        "description": "Promote an ordinary node subtree into a new prefab asset and replace the subtree with a prefab instance. The name must be lowercase letters, digits, underscores, or hyphens and must not already exist.",
        "inputSchema": _obj({"id": NODE_ID, "name": {"type": "string", "maxLength": 63}, "expected_revision": REVISION}, ["id", "name", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "prefab.promote",
    },
    {
        "name": "editor_capture_view",
        "description": "Capture the current rendered web editor as a PNG image for visual inspection. Returns the image plus revision, scene name, and dimensions. viewport_only=true crops to the 3D/2D viewport instead of the full editor UI.",
        "inputSchema": _obj({"viewport_only": {"type": "boolean"}}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "editor.capture_view",
        "_image": True,
    },
    {
        "name": "project_list_scenes",
        "description": "List project scenes with paths, active status, and dirty status.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "project.list_scenes",
    },
    {
        "name": "project_open_scene",
        "description": "Open another scene from the project by its path from project_list_scenes. Requires the current document revision; switching discards no changes, they remain dirty in the session.",
        "inputSchema": _obj({"path": {"type": "string"}, "expected_revision": REVISION}, ["path", "expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "project.open_scene",
    },
    {
        "name": "project_create_scene",
        "description": "Create a new scene with the editor's normal default root and switch to it. Requires the current document revision.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "project.create_scene",
    },
    {
        "name": "scene_set_node_transform",
        "description": "Change any supplied position, rotation_degrees, or scale vector on a scene node. Omitted components stay unchanged. Pass the revision from the latest read.",
        "inputSchema": _obj(
            {"id": NODE_ID, "transform": TRANSFORM, "expected_revision": REVISION},
            ["id", "transform", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_transform",
    },
    {
        "name": "scene_select_nodes",
        "description": "Change the visible editor selection without changing the document or its revision. Use this to show the user which nodes you are discussing.",
        "inputSchema": _obj({"ids": {"type": "array", "items": NODE_ID, "maxItems": 1024}}, ["ids"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.select",
    },
    {
        "name": "history_undo",
        "description": "Undo the latest editor command, whether it came from the user or an agent. Read state first; this can remove a newer user edit. Requires the current revision.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "history.undo",
    },
    {
        "name": "history_redo",
        "description": "Redo the latest undone editor command. Requires the current document revision.",
        "inputSchema": _obj({"expected_revision": REVISION}, ["expected_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "history.redo",
    },
    {
        "name": "script_list",
        "description": "List project scripts with name, path, selected state, validity, compile diagnostic, and declared behavior name when present.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "script.list",
    },
    {
        "name": "script_get",
        "description": "Read one script's metadata and full source. Omit name to read the currently selected script.",
        "inputSchema": _obj({"name": {"type": ["string", "null"]}}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "script.get",
    },
    {
        "name": "schema_list_behaviors",
        "description": "List behavior contracts declared by project scripts, including parameter ids, kinds, defaults, limits, choices, and owning script.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "schema.list_behaviors",
    },
    {
        "name": "code_editor_get_state",
        "description": "Read the Luau code editor state: open script, dirty flag, buffer revision, buffer length, caret position, saved compile status, Luau analysis diagnostics, and current buffer source. Line and column numbers are 1-based; buffer offsets are 0-based byte offsets.",
        "inputSchema": _obj({}),
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "query",
        "_command": "code_editor.get_state",
    },
    {
        "name": "script_create",
        "description": "Create a new Luau script under scripts/<name>.luau, add it to the project manifest, and select it. Optional source initializes the file; otherwise a starter comment is used. Names may contain only letters, numbers, '_' and '-'.",
        "inputSchema": _obj(
            {
                "name": {"type": "string", "minLength": 1, "maxLength": 96},
                "source": {"type": ["string", "null"]},
            },
            ["name"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "script.create",
    },
    {
        "name": "script_select",
        "description": "Select a project script in the Scripts panel. Fails if the code editor has unsaved changes on a different script.",
        "inputSchema": _obj({"name": {"type": "string"}}, ["name"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "script.select",
    },
    {
        "name": "script_reload",
        "description": "Reload a script from disk (native) or the current in-memory definition (browser) and recompute its Luau diagnostic. Omit name to reload the selected script.",
        "inputSchema": _obj({"name": {"type": ["string", "null"]}}),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "script.reload",
    },
    {
        "name": "code_editor_open",
        "description": "Open a project script in the built-in Luau code editor. Omit name to open the selected script. Fails if the editor already has unsaved changes on another script and returns the editor state including buffer_revision.",
        "inputSchema": _obj({"name": {"type": ["string", "null"]}}),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.open",
    },
    {
        "name": "code_editor_close",
        "description": "Close the Luau code editor. Requires the latest expected_buffer_revision. Fails while the buffer has unsaved changes unless discard=true is passed.",
        "inputSchema": _obj({"expected_buffer_revision": REVISION, "discard": {"type": "boolean"}}, ["expected_buffer_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.close",
    },
    {
        "name": "code_editor_save",
        "description": "Save the current code editor buffer through the host's normal script save path and hot-reload the script runtime. Requires the latest expected_buffer_revision. The result reports saved compile validity and diagnostics.",
        "inputSchema": _obj({"expected_buffer_revision": REVISION}, ["expected_buffer_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.save",
    },
    {
        "name": "code_editor_revert",
        "description": "Discard code editor buffer edits by reverting to the last saved/loaded snapshot. Requires the latest expected_buffer_revision.",
        "inputSchema": _obj({"expected_buffer_revision": REVISION}, ["expected_buffer_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.revert",
    },
    {
        "name": "code_editor_set_source",
        "description": "Replace the full code editor buffer with new Luau source. Changes are in-memory until code_editor_save. Requires the latest expected_buffer_revision; edit ranges must be valid UTF-8 and line endings normalize to LF.",
        "inputSchema": _obj({"source": {"type": "string"}, "expected_buffer_revision": REVISION}, ["source", "expected_buffer_revision"]),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.set_source",
    },
    {
        "name": "code_editor_replace_range",
        "description": "Replace the 0-based byte range [start, end) in the code editor buffer with text. Use start == end to insert. Offsets must fall on UTF-8 boundaries and line endings normalize to LF. Changes are in-memory until code_editor_save. Requires the latest expected_buffer_revision.",
        "inputSchema": _obj(
            {
                "start": {"type": "integer", "minimum": 0},
                "end": {"type": "integer", "minimum": 0},
                "text": {"type": "string"},
                "expected_buffer_revision": REVISION,
            },
            ["start", "end", "text", "expected_buffer_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "code_editor.replace_range",
    },
    {
        "name": "scene_set_node_script",
        "description": "Set or clear the script attached to a regular scene node. Pass script as a script name or null to clear it. Requires the latest document revision; locked nodes and prefab instance trees are rejected.",
        "inputSchema": _obj(
            {"id": NODE_ID, "script": {"type": ["string", "null"]}, "expected_revision": REVISION},
            ["id", "script", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_script",
    },
    {
        "name": "scene_add_behavior",
        "description": "Attach a script-declared behavior to a regular scene node. Read schema_list_behaviors for available behavior names. Requires the latest document revision.",
        "inputSchema": _obj(
            {"id": NODE_ID, "behavior": {"type": "string"}, "expected_revision": REVISION},
            ["id", "behavior", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.add_behavior",
    },
    {
        "name": "scene_remove_behavior",
        "description": "Remove a script-declared behavior from a regular scene node, including its parameter overrides. Requires the latest document revision.",
        "inputSchema": _obj(
            {"id": NODE_ID, "behavior": {"type": "string"}, "expected_revision": REVISION},
            ["id", "behavior", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.remove_behavior",
    },
    {
        "name": "scene_set_behavior_param",
        "description": "Set one behavior parameter override on a regular scene node. Use schema_list_behaviors for parameter names and default textual forms; strings, numbers and booleans are accepted. Requires the latest document revision.",
        "inputSchema": _obj(
            {"id": NODE_ID, "behavior": {"type": "string"}, "param": {"type": "string"}, "value": {}, "expected_revision": REVISION},
            ["id", "behavior", "param", "value", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.set_behavior_param",
    },
    {
        "name": "scene_clear_behavior_param",
        "description": "Remove an explicit behavior parameter override so the parameter falls back to its declared default. Requires the latest document revision.",
        "inputSchema": _obj(
            {"id": NODE_ID, "behavior": {"type": "string"}, "param": {"type": "string"}, "expected_revision": REVISION},
            ["id", "behavior", "param", "expected_revision"],
        ),
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False},
        "_kind": "command",
        "_command": "scene.node.clear_behavior_param",
    },
]

TOOLS_BY_NAME = {tool["name"]: tool for tool in TOOLS}


def public_tool(tool: dict) -> dict:
    return {key: value for key, value in tool.items() if not key.startswith("_")}


def tool_result(response: dict) -> dict:
    is_error = not bool(response.get("ok"))
    return {
        "content": [{"type": "text", "text": json.dumps(response, separators=(",", ":"))}],
        "isError": is_error,
    }


def call_tool(relay: Relay, name: str, arguments: object) -> dict:
    tool = TOOLS_BY_NAME.get(name)
    if tool is None:
        return {"content": [{"type": "text", "text": f"Unknown tool: {name}"}], "isError": True}
    if arguments is None:
        arguments = {}
    if not isinstance(arguments, dict):
        return {"content": [{"type": "text", "text": "Tool arguments must be an object"}], "isError": True}
    request = {
        "kind": tool["_kind"],
        "name": tool["_command"],
        "arguments": arguments,
    }
    response = relay.forward(json.dumps(request, separators=(",", ":")))
    if tool.get("_image") and response.get("ok") and isinstance(response.get("data"), dict):
        data = response["data"]
        image_data = data.get("data_base64")
        if isinstance(image_data, str) and image_data:
            metadata = {key: value for key, value in data.items() if key != "data_base64"}
            return {
                "content": [
                    {"type": "image", "data": image_data, "mimeType": data.get("mime_type", "image/png")},
                    {"type": "text", "text": json.dumps(metadata, separators=(",", ":"))},
                ],
                "isError": False,
            }
    return tool_result(response)


# ---------------------------------------------------------------------------------------------
# HTTP + WebSocket handler


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "LoomisEditorRelay/0.1"
    relay: Relay

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("[relay] " + (fmt % args) + "\n")

    def _send_bytes(self, status: int, body: bytes, content_type: str, extra_headers: dict[str, str] | None = None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in (extra_headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _send_json(self, status: int, value: object, extra_headers: dict[str, str] | None = None) -> None:
        self._send_bytes(status, json.dumps(value, separators=(",", ":")).encode("utf-8"), "application/json", extra_headers)

    def _bearer_token(self) -> str | None:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        return header[len("Bearer "):].strip()

    def do_GET(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if path == "/editor":
            self._upgrade_websocket()
            return
        if path == "/health":
            with self.relay.lock:
                connected = len(self.relay.editors)
            self._send_json(200, {"ok": True, "service": SERVER_NAME, "editors": connected})
            return
        if path == "/mcp":
            self._send_bytes(405, b"", "text/plain", {"Allow": "POST"})
            return
        self._send_json(404, {"ok": False, "error": "not_found"})

    def do_DELETE(self) -> None:
        if urllib.parse.urlsplit(self.path).path == "/mcp":
            self._send_bytes(405, b"", "text/plain", {"Allow": "POST"})
            return
        self._send_json(404, {"ok": False, "error": "not_found"})

    def do_POST(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if path != "/mcp":
            self._send_json(404, {"ok": False, "error": "not_found"})
            return
        token = self._bearer_token()
        if token is None or not hmac.compare_digest(token, self.relay.agent_token):
            self._send_bytes(401, b"", "text/plain", {"WWW-Authenticate": "Bearer"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, _rpc_error(None, -32700, "Invalid Content-Length"))
            return
        if length <= 0 or length > MAX_BODY_BYTES:
            self._send_json(413, _rpc_error(None, -32600, "Request body is empty or too large"))
            return
        body = self.rfile.read(length)
        try:
            message = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, _rpc_error(None, -32700, "Parse error"))
            return
        if not isinstance(message, dict) or message.get("jsonrpc") != "2.0" or not isinstance(message.get("method"), str):
            self._send_json(400, _rpc_error(None, -32600, "Invalid Request"))
            return

        method = message["method"]
        has_id = "id" in message
        request_id = message.get("id")
        if not has_id:
            # Notifications (including notifications/initialized) need no response body.
            self._send_bytes(202, b"", "text/plain")
            return

        if method == "initialize":
            requested = (message.get("params") or {}).get("protocolVersion") if isinstance(message.get("params"), dict) else None
            version = requested if requested in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0]
            result = {
                "protocolVersion": version,
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
                "instructions": (
                    "Controls a live Loomis editor session (browser tab or native editor). Read editor_get_state or scene_get_tree first. "
                    "Every edit requires expected_revision from the latest read; a conflict means the user "
                    "or another agent changed the document, so read again before retrying. Edits appear "
                    "immediately in the editor and share its undo history. Regular scene nodes, components, "
                    "script-declared behaviors, scripts, the Luau code editor, scene switching/creation, save, "
                    "asset catalog reads, placing/promoting prefabs, and viewport/play presentation are exposed; "
                    "prefab source sessions plus child transform/visibility/field/removal overrides, model asset import/replace/delete, tilemap and pixel editing, and rendered view capture are exposed; remaining asset kinds and advanced prefab operations are not exposed yet."
                ),
            }
            self._send_json(200, {"jsonrpc": "2.0", "id": request_id, "result": result}, {"Mcp-Session-Id": secrets.token_hex(16)})
            return
        if method == "ping":
            self._send_json(200, {"jsonrpc": "2.0", "id": request_id, "result": {}})
            return
        if method == "tools/list":
            tools = [public_tool(tool) for tool in TOOLS]
            self._send_json(200, {"jsonrpc": "2.0", "id": request_id, "result": {"tools": tools}})
            return
        if method == "tools/call":
            params = message.get("params")
            if not isinstance(params, dict) or not isinstance(params.get("name"), str):
                self._send_json(200, _rpc_error(request_id, -32602, "tools/call requires a tool name"))
                return
            result = call_tool(self.relay, params["name"], params.get("arguments"))
            self._send_json(200, {"jsonrpc": "2.0", "id": request_id, "result": result})
            return
        self._send_json(200, _rpc_error(request_id, -32601, "Method not found"))

    def _upgrade_websocket(self) -> None:
        upgrade = self.headers.get("Upgrade", "").lower()
        connection = self.headers.get("Connection", "").lower()
        key = self.headers.get("Sec-WebSocket-Key")
        origin = self.headers.get("Origin")
        if upgrade != "websocket" or "upgrade" not in connection or not key:
            self._send_bytes(400, b"WebSocket upgrade required", "text/plain")
            return
        if not self.relay.origin_allowed(origin):
            self._send_bytes(403, b"Origin is not allowed", "text/plain")
            return
        accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode("ascii")).digest()).decode("ascii")
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.wfile.flush()
        self.close_connection = True

        connection_id = uuid.uuid4().hex
        editor = EditorConnection(connection_id, self.connection, origin)
        registered = False
        try:
            hello = self._ws_read_json()
            if not isinstance(hello, dict) or hello.get("type") != "hello":
                ws_send_frame(self.connection, 0x8, struct.pack("!H", 1008) + b"hello required")
                return
            token = hello.get("token")
            if not isinstance(token, str) or not hmac.compare_digest(token, self.relay.editor_token):
                ws_send_frame(self.connection, 0x8, struct.pack("!H", 1008) + b"invalid editor token")
                return
            self.relay.register(editor)
            registered = True
            editor.send_json({"type": "ready"})
            while True:
                message = self._ws_read_json()
                if not isinstance(message, dict):
                    continue
                if message.get("type") == "response" and isinstance(message.get("id"), str) and isinstance(message.get("payload"), str):
                    self.relay.resolve_response(editor, message["id"], message["payload"])
        except (WebSocketClosed, OSError, ValueError):
            pass
        finally:
            if registered:
                self.relay.unregister(editor)
            try:
                self.connection.close()
            except OSError:
                pass

    def _ws_read_json(self) -> object:
        opcode, payload = ws_read_message(self.connection)
        if opcode == 0x8:
            raise WebSocketClosed()
        if opcode != 0x1:
            raise WebSocketClosed()
        return json.loads(payload.decode("utf-8"))


def _rpc_error(request_id: object, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


# ---------------------------------------------------------------------------------------------
# CLI


def main() -> None:
    parser = argparse.ArgumentParser(description="Relay a static Loomis editor to an MCP agent")
    parser.add_argument("--host", default="127.0.0.1", help="listen address (default: loopback only)")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--agent-token", default=os.environ.get("LOOMIS_MCP_AGENT_TOKEN"))
    parser.add_argument("--editor-token", default=os.environ.get("LOOMIS_MCP_EDITOR_TOKEN"))
    parser.add_argument("--editor-url", default=os.environ.get("LOOMIS_EDITOR_URL"), help="static editor URL to include in the printed pairing link")
    parser.add_argument("--public-url", default=os.environ.get("LOOMIS_RELAY_PUBLIC_URL"), help="URL agents/browsers use to reach this relay (needed behind a TLS proxy)")
    parser.add_argument("--allow-origin", action="append", default=[], help="allowed editor Origin pattern; may be repeated (default: any origin with the editor token)")
    args = parser.parse_args()

    agent_token = args.agent_token or secrets.token_urlsafe(24)
    editor_token = args.editor_token or secrets.token_urlsafe(24)
    if hmac.compare_digest(agent_token, editor_token):
        parser.error("agent and editor tokens must differ")

    public_url = args.public_url or f"http://{args.host}:{args.port}"
    relay = Relay(agent_token, editor_token, args.allow_origin, args.editor_url)
    relay.public_url = public_url

    class BoundHandler(Handler):
        pass

    BoundHandler.relay = relay
    server = ThreadingHTTPServer((args.host, args.port), BoundHandler)
    server.daemon_threads = True

    if args.host not in ("127.0.0.1", "::1", "localhost"):
        sys.stderr.write("[relay] warning: listening on a non-loopback address; put this behind TLS and firewall rules before sharing\n")

    print("Loomis editor relay is running. The static editor does not need this process to load.")
    print(f"MCP endpoint: {public_url.rstrip('/')}/mcp")
    print("MCP header:   Authorization: Bearer " + agent_token)
    print("Editor link:  " + relay.fragment())
    print("Native editor: ./run-editor-native.sh --agent-relay " + relay.public_ws_url() + "/editor --editor-token " + editor_token)
    print("Open the editor normally without the fragment to leave agent control disabled.")
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
