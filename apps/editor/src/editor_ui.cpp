// Loomis editor retained-UI facade (RmlUi 6.3).
//
// Zig owns EditorState, ProjectSession, PlaySession, and the scene document. This C++ layer
// only renders a retained RmlUi shell from model sync calls and queues user actions as
// lightweight commands back to Zig. The engine RHI renders the real scene viewport first;
// RmlUi renders transparent-chrome panels over it without clearing the backbuffer.

#include <RmlUi/Core.h>
#include <RmlUi/Core/Elements/ElementFormControlInput.h>
#include <RmlUi/Core/StringUtilities.h>
#include <RmlUi/Core/TextInputContext.h>
#include <RmlUi/Core/TextInputHandler.h>
#ifndef LOOMIS_UI_HEADLESS
#include <RmlUi_Renderer_GL3.h>
#endif

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#include <emscripten/html5.h>
#elif !defined(__ANDROID__) && !defined(LOOMIS_UI_HEADLESS)
#include <SDL3/SDL.h>
#endif

#if defined(__ANDROID__)
extern "C" void loomis_android_ime_show(void);
extern "C" void loomis_android_ime_hide(void);
#endif

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#ifdef __EMSCRIPTEN__
// Clipboard is platform plumbing owned by the minimal JS host; the host keeps a
// synchronous cache while mirroring to the browser Clipboard API asynchronously.
EM_JS(void, loomis_js_clipboard_set, (const char* data, int length), {
  if (typeof globalThis !== "undefined" && typeof globalThis.__loomisClipboardSet === "function") {
    const bytes = HEAPU8.subarray(data, data + length);
    globalThis.__loomisClipboardSet(new TextDecoder().decode(bytes));
  }
});

EM_JS(char*, loomis_js_clipboard_get, (), {
  const text = (typeof globalThis !== "undefined" && typeof globalThis.__loomisClipboardGet === "function")
    ? (globalThis.__loomisClipboardGet() || "")
    : "";
  const bytes = new TextEncoder().encode(text);
  const pointer = _malloc(bytes.length + 1);
  if (!pointer) return 0;
  HEAPU8.set(bytes, pointer);
  HEAPU8[pointer + bytes.length] = 0;
  return pointer;
});
#endif

namespace {

const char* kDocumentRml = R"RML(<rml>
<head>
<title>Loomis Editor</title>
<style>
body {
  margin: 0;
  padding: 0;
  width: 100%;
  height: 100%;
  font-family: LatoLatin;
  font-size: 14dp;
  color: #e6ebf2;
  background-color: rgba(0, 0, 0, 0);
}
#app {
  display: flex;
  flex-direction: column;
  width: 100%;
  height: 100%;
  background-color: rgba(0, 0, 0, 0);
}
#topbar {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 0 0 44dp;
  height: 44dp;
  padding-left: 12dp;
  padding-right: 12dp;
  gap: 10dp;
  background-color: #111827;
  border-bottom: 1dp #263143;
  box-sizing: border-box;
  z-index: 20;
}
#btn-menu { display: none; }
#top-subtitle {
  font-size: 12dp;
  color: #7f90a8;
  white-space: nowrap;
}
#top-actions {
  display: flex;
  flex-direction: row;
  gap: 6dp;
  flex: none;
}
button {
  display: inline-block;
  min-height: 30dp;
  padding: 5dp 10dp;
  border: 1dp #30405a;
  border-radius: 4dp;
  background-color: #182335;
  color: #dbe4f0;
  font-size: 13dp;
  cursor: pointer;
  box-sizing: border-box;
  text-align: center;
}
button:hover {
  background-color: #22314a;
  border-color: #415675;
}
button.selected {
  background-color: #1d5f73;
  border-color: #4cc2dc;
  color: #ffffff;
}
button.primary {
  background-color: #1f6f4b;
  border-color: #38a86e;
  color: #ffffff;
}
button.danger {
  background-color: #5b2630;
  border-color: #9a4052;
  color: #ffffff;
}
button:disabled, button.disabled {
  background-color: #131b28;
  border-color: #1e293a;
  color: #5d6c82;
  cursor: default;
}
#workspace {
  display: flex;
  flex-direction: row;
  flex: 1;
  min-height: 0;
  background-color: rgba(0, 0, 0, 0);
}
.panel {
  display: flex;
  flex-direction: column;
  min-height: 0;
  background-color: #101724;
  box-sizing: border-box;
}
#scene-panel {
  width: 240dp;
  flex: 0 0 240dp;
  border-right: 1dp #263143;
}
#side-panel {
  width: 340dp;
  flex: 0 0 340dp;
  border-left: 1dp #263143;
}
#side-panel.docked-left {
  border-left-width: 0;
  border-right: 1dp #263143;
}
.splitter {
  flex: 0 0 5dp;
  width: 5dp;
  background-color: #162030;
  border-left: 1dp #0a1019;
  border-right: 1dp #263143;
  box-sizing: border-box;
  cursor: pointer;
}
.splitter:hover, .splitter.dragging { background-color: #3b6a80; }
#viewport {
  position: relative;
  flex: 1;
  min-width: 0;
  min-height: 0;
  background-color: rgba(0, 0, 0, 0);
  overflow: hidden;
}
#viewport-hud {
  position: absolute;
  left: 10dp;
  top: 10dp;
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8dp;
  z-index: 1;
}
.pill {
  display: inline-block;
  padding: 4dp 9dp;
  border: 1dp #263143;
  border-radius: 10dp;
  background-color: #0d1726cc;
  color: #c0cde0;
  font-size: 12dp;
  white-space: nowrap;
}
.pill.accent { border-color: #2d6f83; color: #7ed7ec; }
.pill.play { border-color: #2f8e61; color: #73dda8; }
#viewport-footer {
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  display: flex;
  flex-direction: row;
  align-items: center;
  justify-content: space-between;
  gap: 10dp;
  padding: 6dp 12dp;
  background-color: #0d1420cc;
  box-sizing: border-box;
  z-index: 1;
}
#viewport-hint { color: #98abc4; font-size: 12dp; }
#reference-overlay {
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  bottom: 0;
  display: none;
  align-items: center;
  justify-content: center;
  pointer-events: none;
  z-index: 0;
}
#reference-overlay.visible { display: flex; }
#reference-overlay-frame {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  width: 46%;
  height: 56%;
  border: 2dp #6fd0e6;
  border-radius: 4dp;
  background-color: #57b9d133;
  box-sizing: border-box;
}
#reference-overlay-label {
  padding: 4dp 10dp;
  border-radius: 4dp;
  background-color: #0d1726cc;
  color: #c9f3ff;
  font-size: 12dp;
}
#gizmo-legend { color: #b8c7dc; font-size: 12dp; white-space: nowrap; }
.legend-x { color: #e0584c; }
.legend-y { color: #6fbf4a; }
.legend-z { color: #4a86e0; }
.panel-head {
  flex: none;
  padding: 10dp 12dp 8dp 12dp;
  font-size: 11dp;
  font-weight: bold;
  color: #8fa2bd;
  letter-spacing: 1dp;
  border-bottom: 1dp #1d293b;
  box-sizing: border-box;
}
.panel-body {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 10dp;
  box-sizing: border-box;
}
.panel-body.scene-list-host {
  display: flex;
  flex-direction: column;
  overflow: hidden;
}
.virtual-list { overflow-y: auto; min-height: 0; }
.virtual-spacer { display: block; width: 100%; }
#scene-list { flex: 1; min-height: 0; }
.scene-list-host .hint { flex: none; }
#definition-list { max-height: 132dp; overflow-y: auto; }
#script-list { max-height: 150dp; overflow-y: auto; margin-bottom: 8dp; }
.panel-actions {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 6dp;
  flex: none;
  padding: 8dp;
  border-top: 1dp #1d293b;
  box-sizing: border-box;
}
.panel-actions button { flex: 1 1 44dp; }
.tree-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  height: 30dp;
  gap: 8dp;
  padding-right: 8dp;
  margin-bottom: 2dp;
  border-radius: 4dp;
  cursor: pointer;
  box-sizing: border-box;
}
.tree-row:hover { background-color: #182335; }
.tree-row.selected { background-color: #1d4f63; }
.indent-0 { padding-left: 6dp; }
.indent-1 { padding-left: 18dp; }
.indent-2 { padding-left: 30dp; }
.indent-3 { padding-left: 42dp; }
.indent-4 { padding-left: 54dp; }
.indent-5 { padding-left: 66dp; }
.row-icon {
  width: 14dp;
  height: 14dp;
  border-radius: 3dp;
  flex: none;
  background-color: #4b5f7d;
}
.row-icon.group { background-color: #5a7fa8; }
.row-icon.box { background-color: #4cb0c8; }
.row-icon.prop { background-color: #c9a34d; }
.row-icon.overlay { background-color: #8b7ad6; }
.row-name {
  flex: 1;
  font-size: 13dp;
  white-space: nowrap;
  overflow: hidden;
}
.row-kind {
  font-size: 10dp;
  color: #7586a0;
  white-space: nowrap;
}
.hint {
  margin-top: 10dp;
  padding: 8dp;
  border: 1dp #1d293b;
  border-radius: 4dp;
  background-color: #0d1420;
  color: #8496b0;
  font-size: 12dp;
  line-height: 17dp;
}
#side-tabs {
  display: flex;
  flex-direction: row;
  gap: 4dp;
  flex: none;
  padding: 8dp;
  border-bottom: 1dp #1d293b;
  box-sizing: border-box;
}
#side-tabs .tab {
  flex: 1;
  min-height: 32dp;
  padding: 4dp 5dp;
  font-size: 12dp;
}
.hidden { display: none; }
#pane-model.hidden { display: none; }
#pane-terrain.hidden { display: none; }
#pane-sdf.hidden { display: none; }
#pane-voxel.hidden { display: none; }
#pane-tilemap.hidden { display: none; }
.panel-body.compact {
  flex: 0 0 auto;
  max-height: 150dp;
  padding: 8dp 10dp;
  border-top: 1dp #1d293b;
  overflow: hidden;
}
.pane { display: none; }
body.tab-tools #pane-tools { display: block; }
body.tab-inspector #pane-inspector { display: block; }
body.tab-reference #pane-reference { display: block; }
body.tab-file #pane-file { display: block; }
body.tab-scripts #pane-scripts { display: block; }
.source-preview {
  max-height: 220dp;
  margin-bottom: 12dp;
  padding: 8dp;
  overflow-y: auto;
  border: 1dp #1d293b;
  border-radius: 4dp;
  background-color: #0a1019;
  color: #b8c7dc;
  font-size: 12dp;
  line-height: 16dp;
  white-space: pre-wrap;
  box-sizing: border-box;
}
.bar { display: block; margin-bottom: 12dp; }
.bar-label {
  display: block;
  margin-bottom: 6dp;
  font-size: 11dp;
  font-weight: bold;
  color: #8fa2bd;
  letter-spacing: 1dp;
}
.bar-actions {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 6dp;
}
.tile-controls {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 6dp;
}
.tile-controls button { flex: 1 1 72dp; }
.palette-grid {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 4dp;
  margin: 4dp 0 8dp;
}
.palette-grid button { flex: 1 1 36dp; min-width: 36dp; min-height: 36dp; padding: 3dp; }
.mask-grid {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 4dp;
  margin: 4dp 0 8dp;
}
.atlas-palette {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 4dp;
  margin: 4dp 0 8dp;
  max-height: 148dp;
  overflow-y: auto;
  padding: 4dp;
  border: 1dp #2a3a52;
  border-radius: 5dp;
  background-color: #0b111b;
}
.atlas-tile {
  width: 44dp;
  height: 44dp;
  min-width: 44dp;
  min-height: 44dp;
  padding: 2dp;
  border: 1dp #2b3c55;
  border-radius: 4dp;
  background-color: #141d2b;
  display: flex;
  align-items: center;
  justify-content: center;
  position: relative;
}
.atlas-tile.selected {
  border: 2dp #58d4ff;
  background-color: #1b364d;
}
.atlas-tile-img {
  width: 36dp;
  height: 36dp;
  display: block;
}
.tile-badge {
  position: absolute;
  right: 2dp;
  bottom: 1dp;
  font-size: 9dp;
  line-height: 10dp;
  color: #e6f0fc;
  background-color: rgba(8, 14, 22, 200);
  padding: 0 2dp;
  border-radius: 2dp;
}
.auto-set-strip {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 4dp;
  margin: 4dp 0 6dp;
}
.auto-set-strip button {
  flex: 0 0 auto;
  min-height: 30dp;
  padding: 3dp 10dp;
  font-size: 11dp;
}
.mask-slot {
  flex: 0 0 23%;
  width: 23%;
  min-width: 0;
  min-height: 48dp;
  padding: 3dp 2dp;
  border: 1dp #2b3c55;
  border-radius: 4dp;
  background-color: #131c29;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 2dp;
  box-sizing: border-box;
}
.mask-slot.selected {
  border: 2dp #58d4ff;
  background-color: #1b364d;
}
.mask-slot-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  justify-content: center;
  gap: 3dp;
}
.mask-slot-tile {
  width: 24dp;
  height: 24dp;
  display: block;
  border: 1dp #2a3a52;
}
.mask-slot-empty {
  width: 24dp;
  height: 24dp;
  line-height: 22dp;
  text-align: center;
  font-size: 10dp;
  color: #6b7f99;
  border: 1dp #2a3a52;
  background-color: #0d1420;
}
.mask-corner-img {
  width: 14dp;
  height: 14dp;
  display: block;
}
.mask-slot-label {
  font-size: 9dp;
  line-height: 10dp;
  color: #b4c4d9;
}
.tile-info { margin: 6dp 0; color: #9bacc3; font-size: 12dp; white-space: normal; }
.field-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8dp;
  margin-bottom: 8dp;
}
.field-label {
  display: block;
  width: 66dp;
  flex: none;
  color: #a9b8ce;
  font-size: 12dp;
}
.field-input {
  display: block;
  flex: 1;
  width: 100%;
  height: 34dp;
  padding: 4dp 7dp;
  background-color: #0a1019;
  border: 1dp #2b3a52;
  border-radius: 4dp;
  color: #eef2f8;
  font-size: 14dp;
  box-sizing: border-box;
  line-height: 22dp;
}
.field-input:focus {
  border-color: #4cc2dc;
  background-color: #0d1726;
}
.vec-row {
  display: flex;
  flex-direction: row;
  gap: 6dp;
  flex: 1;
}
.vec-cell {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 1;
  gap: 4dp;
}
.axis-tag {
  width: 12dp;
  flex: none;
  font-size: 11dp;
  font-weight: bold;
}
.axis-tag.x { color: #e0584c; }
.axis-tag.y { color: #6fbf4a; }
.axis-tag.z { color: #4a86e0; }
.check-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8dp;
  margin-top: 8dp;
  cursor: pointer;
}
input.checkbox {
  width: 22dp;
  height: 22dp;
  flex: none;
  border: 2dp #6f819c;
  border-radius: 4dp;
  background-color: #0a1019;
  box-sizing: border-box;
}
input.checkbox:hover { border-color: #9be7f7; }
input.checkbox:checked {
  background-color: #4cc2dc;
  border-color: #9be7f7;
}
input.range {
  height: 26dp;
  padding: 0;
  background-color: rgba(0, 0, 0, 0);
  border-width: 0;
  flex: 1;
}
input.range slidertrack {
  height: 6dp;
  background-color: #24354d;
  border-radius: 3dp;
}
input.range sliderbar {
  width: 18dp;
  background-color: #4cc2dc;
  border-radius: 4dp;
}
input.range sliderbar:hover { background-color: #7ed7ec; }
scrollbarvertical { width: 8dp; margin-left: 0; }
scrollbarvertical slidertrack { background-color: #0a1019; }
scrollbarvertical sliderbar {
  width: 8dp;
  min-height: 24dp;
  background-color: #3c506d;
  border-radius: 4dp;
}
scrollbarvertical sliderbar:hover { background-color: #587293; }
.muted {
  display: block;
  color: #7f90a8;
  font-size: 12dp;
  line-height: 17dp;
}
.component-card {
  display: block;
  margin-bottom: 10dp;
  padding: 8dp;
  border: 1dp #263143;
  border-radius: 4dp;
  background-color: #0c1320;
}
.component-head {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 6dp;
  margin-bottom: 8dp;
}
.component-title {
  display: block;
  flex: 1;
  color: #e6ebf2;
  font-size: 13dp;
  font-weight: bold;
  white-space: normal;
}
.component-name {
  display: block;
  color: #667892;
  font-size: 10dp;
  white-space: normal;
}
.component-note {
  margin: -4dp 0 8dp 0;
}
.component-field-reset {
  flex: none;
  min-width: 28dp;
  padding: 4dp 7dp;
  font-size: 11dp;
}
.component-picker {
  display: block;
  margin-top: 8dp;
  padding-top: 8dp;
  border-top: 1dp #263143;
}
.component-choice {
  display: block;
  width: 100%;
  margin-top: 5dp;
  text-align: left;
}
.log-line {
  display: block;
  width: 100%;
  margin-top: 10dp;
  padding: 8dp;
  min-height: 34dp;
  border: 1dp #263143;
  border-radius: 4dp;
  background-color: #0a1019;
  color: #93d7a8;
  font-size: 12dp;
  box-sizing: border-box;
}
#statusbar {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 0 0 26dp;
  height: 26dp;
  gap: 12dp;
  padding-left: 12dp;
  padding-right: 12dp;
  border-top: 1dp #263143;
  background-color: #0d1420;
  color: #7f90a8;
  font-size: 11dp;
  box-sizing: border-box;
  white-space: nowrap;
}
#status-message { flex: 1; color: #a9b8ce; }
#mobile-tabs {
  display: none;
  position: fixed;
  left: 0;
  right: 0;
  top: 44dp;
  height: 52dp;
  flex-direction: row;
  gap: 4dp;
  padding: 5dp 8dp;
  background-color: #0d1420;
  border-bottom: 1dp #263143;
  box-sizing: border-box;
  z-index: 15;
}
#mobile-tabs button {
  flex: 1;
  min-height: 40dp;
  padding: 4dp 3dp;
  font-size: 12dp;
}
body.mobile #btn-menu { display: inline-block; }
body.mobile .only-desktop { display: none; }
body.mobile #topbar { padding-left: 8dp; padding-right: 8dp; gap: 8dp; }
body.mobile #top-subtitle { display: none; }
body.mobile #btn-undo, body.mobile #btn-redo { display: none; }
body.mobile #statusbar { display: none; }
body.mobile #scene-panel, body.mobile #side-panel {
  position: fixed;
  left: 0;
  right: 0;
  top: 96dp;
  bottom: 0;
  width: auto;
  flex: none;
  border-left-width: 0;
  border-right-width: 0;
  display: none;
  overflow: hidden;
  z-index: 10;
}
body.mobile #side-tabs { display: none; }
body.mobile .splitter { display: none; }
body.mobile.drawer-open #mobile-tabs { display: flex; }
body.mobile.drawer-open.mp-scene #scene-panel { display: flex; }
body.mobile.drawer-open.mp-tools #side-panel,
body.mobile.drawer-open.mp-inspect #side-panel,
body.mobile.drawer-open.mp-reference #side-panel,
body.mobile.drawer-open.mp-file #side-panel,
body.mobile.drawer-open.mp-scripts #side-panel { display: flex; }
body.mobile .panel-body { padding: 10dp 14dp; }
body.mobile #scene-panel .panel-body.compact { max-height: 88dp; padding: 6dp 10dp; }
body.mobile #scene-panel .panel-actions { flex: 0 0 auto; padding: 8dp; }
body.mobile #scene-panel .panel-actions button { flex: 1 1 68dp; }
body.mobile #workspace { flex-direction: column; }
body.mobile #viewport-hud { left: 8dp; top: 8dp; gap: 6dp; }
body.mobile #viewport-footer { padding: 6dp 10dp; }
body.mobile .tree-row { height: 42dp; }
body.mobile .field-input { height: 42dp; font-size: 14dp; }
body.mobile button { min-height: 40dp; }
body.mobile .field-row { margin-bottom: 10dp; }
body.mobile .bar { margin-bottom: 16dp; }
</style>
</head>
<body id="doc">
<div id="app">
  <div id="topbar">
    <button id="btn-menu">Menu</button>
    <div id="top-subtitle" class="only-desktop">project</div>
    <div id="top-actions">
      <button id="btn-dock-side" class="only-desktop">Dock Left</button>
      <button id="btn-undo">Undo</button>
      <button id="btn-redo">Redo</button>
      <button id="btn-play" class="primary">Play</button>
      <button id="btn-play-pause">Pause</button>
      <button id="btn-play-step">Step</button>
      <button id="btn-play-slow">Slow</button>
      <button id="btn-play-restart">Restart</button>
    </div>
  </div>

  <div id="mobile-tabs">
    <button id="m-tab-scene">Scene</button>
    <button id="m-tab-tools">Tools</button>
    <button id="m-tab-inspect">Inspect</button>
    <button id="m-tab-reference">Ref</button>
    <button id="m-tab-file">File</button>
    <button id="m-tab-scripts">Scripts</button>
  </div>

  <div id="workspace">
    <aside id="scene-panel" class="panel">
      <div class="panel-head">SCENE GRAPH</div>
      <div class="panel-body scene-list-host">
        <div id="scene-list" class="virtual-list"></div>
        <div class="hint">Select a node, then edit it in Inspect or drag gizmo handles over the viewport.</div>
      </div>
      <div class="panel-head">DEFINITIONS</div>
      <div class="panel-body compact">
        <div id="definition-list" class="virtual-list"></div>
      </div>
      <div class="panel-actions">
        <button id="btn-new-scene-2d">New 2D</button>
        <button id="btn-add-cube">+ Cube</button>
        <button id="btn-add-terrain">+ Terrain</button>
        <button id="btn-add-sdf">+ SDF</button>
        <button id="btn-add-voxel">+ Voxel</button>
        <button id="btn-add-tilemap">+ Tile</button>
        <button id="btn-duplicate-node">Duplicate</button>
        <button id="btn-delete-node" class="danger">Delete</button>
      </div>
    </aside>

    <div id="split-scene" class="splitter only-desktop"></div>

    <section id="viewport">
      <div id="viewport-hud">
        <span id="view-mode" class="pill">EDIT MODE</span>
        <span id="view-selected" class="pill accent">Selected: —</span>
        <span id="view-gizmo" class="pill">Gizmo: Move</span>
      </div>
      <div id="viewport-footer">
        <span id="viewport-hint">Loomis RHI viewport · retained RmlUi chrome</span>
        <span id="gizmo-legend"><span class="legend-x">X</span> / <span class="legend-y">Y</span> / <span class="legend-z">Z</span></span>
      </div>
    </section>

    <div id="split-side" class="splitter only-desktop"></div>

    <aside id="side-panel" class="panel">
      <div id="side-tabs">
        <button id="tab-tools" class="tab">Tools</button>
        <button id="tab-inspector" class="tab selected">Inspect</button>
        <button id="tab-reference" class="tab">Reference</button>
        <button id="tab-file" class="tab">File</button>
        <button id="tab-scripts" class="tab">Scripts</button>
      </div>
      <div class="panel-body">
        <div id="pane-tools" class="pane">
          <div class="bar">
            <span class="bar-label">TOOL</span>
            <div class="bar-actions">
              <button id="tool-select" class="selected">Select</button>
              <button id="tool-walls">Walls</button>
              <button id="tool-prop">Prop</button>
              <button id="tool-image">Image</button>
              <button id="tool-brush">Brush</button>
              <button id="tool-eraser">Eraser</button>
              <button id="tool-rectangle">Rectangle</button>
              <button id="tool-fill">Fill</button>
              <button id="tool-eyedropper">Eyedropper</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">GIZMO</span>
            <div class="bar-actions">
              <button id="gizmo-move-btn" class="selected">Move</button>
              <button id="gizmo-rotate-btn">Rotate</button>
              <button id="gizmo-scale-btn">Scale</button>
              <button id="gizmo-off-btn">None</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">CAMERA</span>
            <div class="bar-actions">
              <button id="btn-reset-view">Reset View</button>
              <button id="btn-add-camera">+ Camera</button>
              <button id="btn-add-camera-2d">+ Camera 2D</button>
              <button id="btn-fit-camera">Fit</button>
              <button id="btn-use-camera">Use Selected</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">LAYOUT</span>
            <div class="bar-actions">
              <button id="btn-reset-layout">Reset Panels</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">PROFILER</span>
            <div id="profiler-stats" class="log-line">Profiler idle</div>
            <div class="muted">CPU frame time plus draw calls, mesh culling, and chunk job/build counts for the active preview/play world.</div>
          </div>
          <div class="bar" id="tile-authoring">
            <span class="bar-label">TILE AUTHORING</span>
            <div id="tile-authoring-info" class="tile-info">No tilemap asset</div>
            <div class="tile-controls">
              <button id="tile-add-tileset">Create Tileset</button>
              <button id="tile-add-plain">+ Plain Layer</button>
              <button id="tile-add-auto">+ Dual Grid</button>
            </div>
            <div class="field-row">
              <span class="field-label">Tile ID</span>
              <input id="inp-palette-tile" type="text" class="field-input" value="1"/>
              <button id="tile-palette-apply">Select</button>
            </div>
            <div class="muted">Atlas palette (tap a tile to select)</div>
            <div id="atlas-palette" class="atlas-palette">
              <button id="palette-tile-1" class="selected">1</button><button id="palette-tile-2">2</button><button id="palette-tile-3">3</button><button id="palette-tile-4">4</button>
              <button id="palette-tile-5">5</button><button id="palette-tile-6">6</button><button id="palette-tile-7">7</button><button id="palette-tile-8">8</button>
              <button id="palette-tile-9">9</button><button id="palette-tile-10">10</button><button id="palette-tile-11">11</button><button id="palette-tile-12">12</button>
              <button id="palette-tile-13">13</button><button id="palette-tile-14">14</button><button id="palette-tile-15">15</button><button id="palette-tile-16">16</button>
            </div>
            <div class="field-row">
              <span class="field-label">Slice W / H</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-slice-width" type="text" class="field-input" value="16"/></div>
                <div class="vec-cell"><input id="inp-slice-height" type="text" class="field-input" value="16"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Margin / Gap</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-slice-margin" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-slice-spacing" type="text" class="field-input" value="0"/></div>
              </div>
            </div>
            <div class="muted">Auto-tile material</div>
            <div id="auto-set-strip" class="auto-set-strip"></div>
            <div class="field-row">
              <span class="field-label">Mask / Tile</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-auto-mask" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-auto-tile" type="text" class="field-input" value="1"/></div>
              </div>
              <button id="tile-auto-apply">Set</button>
            </div>
            <div class="tile-controls">
              <button id="tile-auto-use-selected">Assign Selected Tile</button>
              <button id="tile-auto-clear">Clear Mask</button>
            </div>
            <div class="muted">Corner mask (1=TL, 2=TR, 4=BL, 8=BR)</div>
            <div id="auto-mask-grid" class="mask-grid"></div>
            <div class="tile-controls">
              <button id="tile-layer-prev">Prev Layer</button>
              <button id="tile-layer-next">Next Layer</button>
              <button id="tile-layer-up">Move Up</button>
              <button id="tile-layer-down">Move Down</button>
              <button id="tile-layer-visible">Visibility</button>
              <button id="tile-layer-lock">Lock</button>
              <button id="tile-layer-solo">Solo</button>
              <button id="tile-layer-remove" class="danger">Remove Layer</button>
            </div>
            <div class="muted">Brush and eraser paint plain cells or dual-grid samples. Rectangle, fill, and eyedropper use the selected tile.</div>
          </div>
          <div class="hint">Drag the colored gizmo handles to move, rotate, or scale the selected node. Right-drag the viewport to orbit, middle-drag to pan, wheel to zoom. Scene edits are command-driven and undoable.</div>
        </div>

        <div id="pane-inspector" class="pane">
          <div class="bar">
            <span class="bar-label">NODE</span>
            <div class="field-row">
              <span class="field-label">Name</span>
              <input id="inp-name" type="text" class="field-input" value=""/>
            </div>
            <div class="field-row">
              <span class="field-label">Script</span>
              <input id="inp-script" type="text" class="field-input" value=""/>
            </div>
            <label class="check-row">
              <input id="inp-visible" type="checkbox" checked="checked"/>
              <span>Visible</span>
            </label>
          </div>
          <div id="pane-components" class="bar">
            <span class="bar-label">COMPONENTS</span>
            <div id="authoring-components"></div>
          </div>
          <div id="pane-model" class="bar hidden">
            <span class="bar-label">MODEL INSTANCE</span>
            <div id="model-name" class="muted"></div>
            <div id="model-params"></div>
            <div class="bar-actions">
              <button id="btn-model-apply" class="primary">Apply Params</button>
              <button id="btn-model-override-tint">Override Tint</button>
              <button id="btn-model-hide">Hide / Show</button>
              <button id="btn-model-clear-overrides">Clear Overrides</button>
            </div>
            <div id="model-info" class="muted"></div>
            <div id="model-overrides" class="log-line"></div>
          </div>
          <div id="pane-terrain" class="bar hidden">
            <span class="bar-label">TERRAIN COMPONENT</span>
            <div class="field-row">
              <span class="field-label">Amplitude</span>
              <input id="inp-terrain-amplitude" type="text" class="field-input" value="7.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Frequency</span>
              <input id="inp-terrain-frequency" type="text" class="field-input" value="0.032"/>
            </div>
            <div class="field-row">
              <span class="field-label">Base H</span>
              <input id="inp-terrain-base" type="text" class="field-input" value="0.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Seed</span>
              <input id="inp-terrain-seed" type="text" class="field-input" value="1337"/>
            </div>
            <div class="field-row">
              <span class="field-label">Radius</span>
              <input id="inp-terrain-radius" type="text" class="field-input" value="4"/>
            </div>
            <div class="field-row">
              <span class="field-label">Chunk</span>
              <input id="inp-terrain-chunk" type="text" class="field-input" value="32"/>
            </div>
            <div class="field-row">
              <span class="field-label">Edit X / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-terrain-edit-x" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-terrain-edit-z" type="text" class="field-input" value="0"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Edit Delta</span>
              <input id="inp-terrain-edit-delta" type="text" class="field-input" value="0.00"/>
            </div>
            <div class="muted">Chunked heightfield with full / coarse / far LOD rings and anchored height edits; changes rebuild resident chunks with undo.</div>
          </div>
          <div id="pane-sdf" class="bar hidden">
            <span class="bar-label">SDF COMPONENT</span>
            <div class="field-row">
              <span class="field-label">Base (0s/1b/2cyl/3cap/4tor)</span>
              <input id="inp-sdf-base-shape" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Base Size</span>
              <input id="inp-sdf-base-size" type="text" class="field-input" value="2.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Base Secondary</span>
              <input id="inp-sdf-base-secondary" type="text" class="field-input" value="1.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Base X / Y / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-sdf-base-x" type="text" class="field-input" value="0.00"/></div>
                <div class="vec-cell"><input id="inp-sdf-base-y" type="text" class="field-input" value="2.00"/></div>
                <div class="vec-cell"><input id="inp-sdf-base-z" type="text" class="field-input" value="0.00"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Op Shape (0-4/-)</span>
              <input id="inp-sdf-operand-shape" type="text" class="field-input" value="0"/>
            </div>
            <div class="field-row">
              <span class="field-label">Op (0u/1-/2i)</span>
              <input id="inp-sdf-operand-op" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Op Size</span>
              <input id="inp-sdf-operand-size" type="text" class="field-input" value="1.25"/>
            </div>
            <div class="field-row">
              <span class="field-label">Op Secondary</span>
              <input id="inp-sdf-operand-secondary" type="text" class="field-input" value="0.35"/>
            </div>
            <div class="field-row">
              <span class="field-label">Op X / Y / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-sdf-operand-x" type="text" class="field-input" value="0.80"/></div>
                <div class="vec-cell"><input id="inp-sdf-operand-y" type="text" class="field-input" value="2.60"/></div>
                <div class="vec-cell"><input id="inp-sdf-operand-z" type="text" class="field-input" value="0.80"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Cell Size</span>
              <input id="inp-sdf-cell-size" type="text" class="field-input" value="0.50"/>
            </div>
            <div class="field-row">
              <span class="field-label">Chunk Cells</span>
              <input id="inp-sdf-chunk-cells" type="text" class="field-input" value="16"/>
            </div>
            <div class="field-row">
              <span class="field-label">View Radius</span>
              <input id="inp-sdf-radius" type="text" class="field-input" value="3"/>
            </div>
            <div class="field-row">
              <span class="field-label">Sharp Edges</span>
              <input id="inp-sdf-sharp" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Edit Active / Op</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-sdf-edit-active" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-sdf-edit-op" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-sdf-edit-shape" type="text" class="field-input" value="0"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Edit Size / Sec</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-sdf-edit-size" type="text" class="field-input" value="0.80"/></div>
                <div class="vec-cell"><input id="inp-sdf-edit-secondary" type="text" class="field-input" value="0.35"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Edit X / Y / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-sdf-edit-x" type="text" class="field-input" value="-1.20"/></div>
                <div class="vec-cell"><input id="inp-sdf-edit-y" type="text" class="field-input" value="2.00"/></div>
                <div class="vec-cell"><input id="inp-sdf-edit-z" type="text" class="field-input" value="-1.20"/></div>
              </div>
            </div>
            <div class="muted">Chunked signed-distance solid with Surface Nets, CSG operands/edits, distance LODs, QEF sharp edges, and budgeted streaming.</div>
          </div>
          <div id="pane-voxel" class="bar hidden">
            <span class="bar-label">VOXEL COMPONENT</span>
            <div class="field-row">
              <span class="field-label">Shape (0s/1b)</span>
              <input id="inp-voxel-shape" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Size</span>
              <input id="inp-voxel-size" type="text" class="field-input" value="2.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Center X / Y / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-voxel-x" type="text" class="field-input" value="0.00"/></div>
                <div class="vec-cell"><input id="inp-voxel-y" type="text" class="field-input" value="2.00"/></div>
                <div class="vec-cell"><input id="inp-voxel-z" type="text" class="field-input" value="0.00"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Voxel Size</span>
              <input id="inp-voxel-voxel-size" type="text" class="field-input" value="0.50"/>
            </div>
            <div class="field-row">
              <span class="field-label">Chunk Voxels</span>
              <input id="inp-voxel-chunk-voxels" type="text" class="field-input" value="8"/>
            </div>
            <div class="field-row">
              <span class="field-label">View Radius</span>
              <input id="inp-voxel-radius" type="text" class="field-input" value="4"/>
            </div>
            <div class="field-row">
              <span class="field-label">Greedy (0/1)</span>
              <input id="inp-voxel-greedy" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Edit Active / Solid</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-voxel-edit-active" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-voxel-edit-solid" type="text" class="field-input" value="1"/></div>
                <div class="vec-cell"><input id="inp-voxel-edit-material" type="text" class="field-input" value="0"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Edit X / Y / Z</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-voxel-edit-x" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-voxel-edit-y" type="text" class="field-input" value="0"/></div>
                <div class="vec-cell"><input id="inp-voxel-edit-z" type="text" class="field-input" value="0"/></div>
              </div>
            </div>
            <div class="muted">Chunked voxel volume with greedy face merging, padding-ring face culling, anchored voxel edits, distance LODs, and budgeted streaming.</div>
          </div>
          <div id="pane-tilemap" class="bar hidden">
            <span class="bar-label">TILEMAP COMPONENT</span>
            <div class="field-row">
              <span class="field-label">Dual Grid (0/1)</span>
              <input id="inp-tilemap-dual-grid" type="text" class="field-input" value="1"/>
            </div>
            <div class="field-row">
              <span class="field-label">Tile Size</span>
              <input id="inp-tilemap-tile-size" type="text" class="field-input" value="1.00"/>
            </div>
            <div class="field-row">
              <span class="field-label">Atlas Cols / Rows</span>
              <div class="vec-row">
                <div class="vec-cell"><input id="inp-tilemap-atlas-cols" type="text" class="field-input" value="4"/></div>
                <div class="vec-cell"><input id="inp-tilemap-atlas-rows" type="text" class="field-input" value="4"/></div>
              </div>
            </div>
            <div class="muted">Dual-grid corner samples use the 16-tile corner mask atlas; toggle dual-grid or tune the atlas/tile layout here. Use a 2D camera scene to view the tilemap.</div>
          </div>
          <div class="bar">
            <span class="bar-label">TRANSFORM</span>
            <div class="field-row">
              <span class="field-label">Position</span>
              <div class="vec-row">
                <div class="vec-cell"><span class="axis-tag x">X</span><input id="inp-x" type="text" class="field-input" value="0.00"/></div>
                <div class="vec-cell"><span class="axis-tag y">Y</span><input id="inp-y" type="text" class="field-input" value="0.00"/></div>
                <div class="vec-cell"><span class="axis-tag z">Z</span><input id="inp-z" type="text" class="field-input" value="0.00"/></div>
              </div>
            </div>
            <div class="field-row">
              <span class="field-label">Yaw (deg)</span>
              <input id="inp-yaw" type="text" class="field-input" value="0"/>
            </div>
            <div class="field-row">
              <span class="field-label">Scale</span>
              <div class="vec-row">
                <div class="vec-cell"><span class="axis-tag x">X</span><input id="inp-sx" type="text" class="field-input" value="1.00"/></div>
                <div class="vec-cell"><span class="axis-tag y">Y</span><input id="inp-sy" type="text" class="field-input" value="1.00"/></div>
                <div class="vec-cell"><span class="axis-tag z">Z</span><input id="inp-sz" type="text" class="field-input" value="1.00"/></div>
              </div>
            </div>
            <div class="bar-actions">
              <button id="btn-apply" class="primary">Apply</button>
              <button id="btn-reset">Reset Transform</button>
            </div>
          </div>
          <div class="muted">Values are populated from the authored scene document; edits update the real runtime preview and undo history.</div>
        </div>

        <div id="pane-reference" class="pane">
          <div class="bar">
            <span class="bar-label">TRACING OVERLAY</span>
            <div class="bar-actions">
              <button id="btn-reference-choose">Choose Image</button>
              <button id="btn-reference-clear" class="danger">Clear</button>
            </div>
          </div>
          <div class="bar">
            <div class="field-row">
              <span class="field-label">Opacity</span>
              <input id="inp-opacity" type="range" min="0" max="100" step="5" value="50" class="field-input"/>
            </div>
            <label class="check-row">
              <input id="ref-show" type="checkbox"/>
              <span>Show reference image</span>
            </label>
          </div>
          <div class="log-line" id="ref-label">No reference image</div>
          <div class="muted">Reference image placement is editor-only annotation stored with the scene document.</div>
        </div>

        <div id="pane-file" class="pane">
          <div class="bar">
            <span class="bar-label">SCENES</span>
            <div id="project-scene-list"></div>
          </div>
          <div class="bar">
            <div class="bar-actions">
              <button id="btn-new-scene">+ Scene</button>
              <button id="btn-tool-new-scene-2d">+ 2D Scene</button>
              <button id="btn-save-all">Save All</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">PROJECT</span>
            <div class="bar-actions">
              <button id="btn-save">Save</button>
              <button id="btn-play-here" class="primary">Play Here</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">PROJECT FOLDER</span>
            <div class="bar-actions">
              <button id="btn-connect-folder">Open Folder</button>
              <button id="btn-import-project">Import Files</button>
              <button id="btn-download-project">Download ZIP</button>
            </div>
          </div>
          <div class="muted">Open Folder switches to a project folder: on desktop native it opens a folder from disk, on Android it copies the chosen folder into app storage, and in browsers it connects a writable folder through the File System Access API. Without it, Import Files and Download ZIP work in any browser and saves persist in browser storage.</div>
          <div id="log-line" class="log-line">ready</div>
        </div>

        <div id="pane-scripts" class="pane">
          <div class="bar">
            <span class="bar-label">CREATE SCRIPT</span>
            <div class="field-row">
              <span class="field-label">Name</span>
              <input id="inp-new-script-name" type="text" class="field-input" value="new_script"/>
              <button id="btn-new-script">New</button>
            </div>
          </div>
          <div class="bar">
            <span class="bar-label">PROJECT SCRIPTS</span>
            <div id="script-list" class="virtual-list"></div>
          </div>
          <div class="bar">
            <div class="bar-actions">
              <button id="btn-script-reload">Reload</button>
              <button id="btn-script-ide">Open in IDE</button>
              <button id="btn-script-copy-path">Copy Path</button>
              <button id="btn-generate-typings" class="primary">Generate Typings</button>
            </div>
          </div>
          <div id="script-name" class="log-line">No scripts</div>
          <div id="script-path" class="muted"></div>
          <div id="script-diagnostic" class="log-line">OK</div>
          <div id="typing-status" class="muted"></div>
          <div class="bar">
            <span class="bar-label">SOURCE PREVIEW (READ-ONLY)</span>
            <div id="script-source" class="source-preview"></div>
          </div>
          <div class="muted">Edit script files in your external IDE; saves hot reload on both native and browser targets. Generated typings live under .loomis/generated/.</div>
        </div>
      </div>
    </aside>
  </div>

  <div id="statusbar">
    <span id="status-mode">EDITING</span>
    <span id="status-message">ready</span>
    <span id="status-right">RmlUi 6.3</span>
  </div>
</div>
</body>
</rml>)RML";

enum CommandKind {
    NONE = 0,
    SELECT_NODE = 1,
    RENAME_NODE = 2,
    SET_TRANSFORM = 3,
    SET_SCRIPT = 4,
    SET_VISIBLE = 5,
    SET_TOOL = 6,
    SET_GIZMO = 7,
    SET_PANEL = 8,
    SET_MOBILE_PANEL = 9,
    TOGGLE_DRAWER = 10,
    TOGGLE_PLAY = 11,
    SAVE = 12,
    UNDO = 13,
    REDO = 14,
    ADD_NODE = 15,
    REMOVE_NODE = 16,
    SET_REFERENCE_VISIBLE = 17,
    SET_REFERENCE_OPACITY = 18,
    CHOOSE_REFERENCE = 19,
    CLEAR_REFERENCE = 20,
    RESET_TRANSFORM = 21,
    RESET_CAMERA = 22,
    SELECT_SCENE = 23,
    NEW_SCENE = 24,
    SAVE_ALL = 25,
    SELECT_SCRIPT = 26,
    RELOAD_SCRIPT = 27,
    OPEN_SCRIPT_IDE = 28,
    GENERATE_TYPINGS = 29,
    SET_MODEL_PARAMS = 30,
    OVERRIDE_MODEL_TINT = 31,
    REMOVE_MODEL_GENERATED = 32,
    CLEAR_MODEL_OVERRIDES = 33,
    ADD_CAMERA = 34,
    USE_CAMERA = 35,
    CONNECT_FOLDER = 36,
    DOCK_SIDE = 37,
    RESET_PANEL_LAYOUT = 38,
    IMPORT_PROJECT = 39,
    DOWNLOAD_PROJECT = 40,
    COPY_SCRIPT_PATH = 41,
    SET_MODEL_PARAM = 42,
    ADD_TERRAIN = 43,
    SET_TERRAIN_FIELD = 44,
    ADD_SDF = 45,
    SET_SDF_FIELD = 46,
    ADD_VOXEL = 47,
    SET_VOXEL_FIELD = 48,
    ADD_TILEMAP = 49,
    SET_TILEMAP_FIELD = 50,
    ADD_CAMERA_2D = 51,
    SET_CAMERA2D_FIELD = 52,
    FIT_CAMERA = 53,
    ADD_TILESET = 54,
    ADD_TILEMAP_LAYER = 55,
    SET_TILEMAP_ASSET_FIELD = 56,
    SET_ACTIVE_LAYER = 57,
    SET_LAYER_FLAG = 58,
    MOVE_LAYER = 59,
    REMOVE_LAYER = 60,
    SELECT_PALETTE_TILE = 61,
    SET_TILESET_FIELD = 62,
    ADD_AUTO_TILE_SET = 63,
    SET_AUTO_TILE_SLOT = 64,
    SET_ACTIVE_TILESET = 65,
    SET_ACTIVE_TILEMAP = 66,
    NEW_SCENE_2D = 67,
    NEW_SCRIPT = 68,
    SET_AUTO_TILE_SET = 69,
    ADD_COMPONENT = 70,
    REMOVE_COMPONENT = 71,
    SET_COMPONENT_FIELD = 72,
    RESET_COMPONENT_FIELD = 73,
    DUPLICATE_NODE = 74,
    PLAY_HERE = 75,
    PLAY_PAUSE = 76,
    PLAY_STEP = 77,
    PLAY_SLOW = 78,
    PLAY_RESTART = 79,
};

struct NodeRow {
    std::string name;
    int kind = 0;
    int depth = 0;
    bool selected = false;
};

struct SceneRow {
    std::string path;
    bool active = false;
    bool dirty = false;
};

struct ScriptRow {
    std::string name;
    std::string path;
    bool ok = true;
    bool selected = false;
};

struct DefinitionRow {
    std::string name;
    std::string summary;
};

struct ModelParamRow {
    std::string name;
    std::string input_id;
    int kind = 0;
    std::string value;
};

struct AuthoringFieldRow {
    int component_index = 0;
    int field_index = 0;
    int kind = 0;
    std::string label;
    std::string value;
    bool overridden = false;
    bool can_reset = false;
    bool reset_clears = false;
};

struct AuthoringComponentRow {
    int schema_index = 0;
    std::string name;
    std::string label;
    bool removable = false;
    std::string reason;
    std::vector<AuthoringFieldRow> fields;
};

struct AvailableComponentRow {
    int schema_index = 0;
    std::string name;
    std::string label;
    std::string category;
};

struct Command {
    int kind = 0;
    int index = 0;
    int flag = 0;
    double values[8] = {0, 0, 0, 0, 0, 0, 0, 0};
    std::string text;
};

class Listener : public Rml::EventListener {
public:
    explicit Listener(std::function<void(Rml::Event&)> callback) : callback(std::move(callback)) {}
    void ProcessEvent(Rml::Event& event) override {
        if (callback) callback(event);
    }

private:
    std::function<void(Rml::Event&)> callback;
};

class LoomisSystemInterface : public Rml::SystemInterface {
public:
    double GetElapsedTime() override {
        const auto now = std::chrono::steady_clock::now();
        return std::chrono::duration<double>(now - start_time).count();
    }

    bool LogMessage(Rml::Log::Type type, const Rml::String& message) override {
        if (type == Rml::Log::LT_ERROR || type == Rml::Log::LT_ASSERT) {
            std::fprintf(stderr, "[editor-ui] %s\n", message.c_str());
        } else {
            std::printf("[editor-ui] %s\n", message.c_str());
        }
        return true;
    }

    void SetMouseCursor(const Rml::String&) override {}
    void SetClipboardText(const Rml::String& text) override;
    void GetClipboardText(Rml::String& text) override;
    void ActivateKeyboard(Rml::Vector2f caret_position, float line_height) override;
    void DeactivateKeyboard() override;

private:
    std::chrono::steady_clock::time_point start_time = std::chrono::steady_clock::now();
    Rml::String clipboard;
};

// Bridges RmlUi's text-input context to native SDL IME events and the browser's hidden
// nonvisual input element (composition events), so preedit text is rendered by RmlUi.
class LoomisTextInputHandler : public Rml::TextInputHandler {
public:
    void OnActivate(Rml::TextInputContext* input_context) override;
    void OnDeactivate(Rml::TextInputContext* input_context) override;
    void OnDestroy(Rml::TextInputContext* input_context) override;

    Rml::TextInputContext* activeContext() const { return context; }
    void beginComposition();
    void updateComposition(const char* data, int length);
    void commitComposition(const char* data, int length);
    void cancelComposition();
    void handleSdlEdit(const char* data, int length, int cursor_start, int cursor_length);

private:
    Rml::TextInputContext* context = nullptr;
    int start = 0;
    int end = 0;
    bool composing = false;
};

struct UiState {
    int width = 1100;
    int height = 700;
    bool initialized = false;
    bool syncing = false;
    bool dirty = true;

    std::string project = "Loomis Editor";
    std::string scene = "";
    std::string status = "ready";
    bool playing = false;
    bool paused = false;
    double speed = 1.0;
    bool document_dirty = false;
    bool can_undo = false;
    bool can_redo = false;

    std::vector<NodeRow> nodes;
    bool has_selection = false;
    std::string sel_name;
    std::string sel_script;
    double sel_x = 0, sel_y = 0, sel_z = 0, sel_yaw = 0;
    double sel_sx = 1, sel_sy = 1, sel_sz = 1;
    bool sel_visible = true;

    std::string ref_path;
    double ref_opacity = 0.5;
    bool ref_visible = false;

    std::vector<SceneRow> scenes;
    std::vector<ScriptRow> scripts;
    std::string script_name;
    std::string script_path;
    std::string script_source;
    std::string script_diagnostic;
    std::string typing_status;
    bool script_ok = true;
    bool has_terrain = false;
    double terrain_amplitude = 7.0;
    double terrain_frequency = 0.032;
    double terrain_base_height = 0.0;
    double terrain_seed = 1337.0;
    double terrain_view_radius = 4.0;
    double terrain_chunk_size = 32.0;
    double terrain_edit_x = 0.0;
    double terrain_edit_z = 0.0;
    double terrain_edit_delta = 0.0;
    bool has_sdf = false;
    double sdf_base_shape = 1.0;
    double sdf_base_size = 2.0;
    double sdf_base_secondary = 1.0;
    double sdf_base_x = 0.0;
    double sdf_base_y = 2.0;
    double sdf_base_z = 0.0;
    double sdf_operand_shape = 0.0;
    double sdf_operand_op = 1.0;
    double sdf_operand_size = 1.25;
    double sdf_operand_secondary = 0.35;
    double sdf_operand_x = 0.8;
    double sdf_operand_y = 2.6;
    double sdf_operand_z = 0.8;
    double sdf_cell_size = 0.5;
    double sdf_chunk_cells = 16.0;
    double sdf_view_radius = 3.0;
    double sdf_sharp_edges = 1.0;
    double sdf_edit_active = 0.0;
    double sdf_edit_op = 0.0;
    double sdf_edit_shape = 0.0;
    double sdf_edit_size = 0.8;
    double sdf_edit_secondary = 0.35;
    double sdf_edit_x = -1.2;
    double sdf_edit_y = 2.0;
    double sdf_edit_z = -1.2;
    bool has_voxel = false;
    double voxel_shape = 1.0;
    double voxel_size = 2.0;
    double voxel_center_x = 0.0;
    double voxel_center_y = 2.0;
    double voxel_center_z = 0.0;
    double voxel_voxel_size = 0.5;
    double voxel_chunk_voxels = 8.0;
    double voxel_view_radius = 4.0;
    double voxel_greedy = 1.0;
    double voxel_edit_active = 0.0;
    double voxel_edit_x = 0.0;
    double voxel_edit_y = 0.0;
    double voxel_edit_z = 0.0;
    double voxel_edit_solid = 1.0;
    double voxel_edit_material = 0.0;
    bool has_tilemap = false;
    double tilemap_dual_grid = 1.0;
    double tilemap_tile_size = 1.0;
    double tilemap_atlas_cols = 4.0;
    double tilemap_atlas_rows = 4.0;
    int active_tile_layer = 0;
    int tile_layer_count = 0;
    int palette_tile = 1;
    int auto_mask = 0;
    std::string tile_authoring_info = "No tilemap asset";
    double slice_tile_width = 16.0;
    double slice_tile_height = 16.0;
    double slice_margin = 0.0;
    double slice_spacing = 0.0;
    std::string atlas_key;
    uint32_t atlas_generation = 0;
    int atlas_width = 0;
    int atlas_height = 0;
    int atlas_tile_width = 0;
    int atlas_tile_height = 0;
    int atlas_margin = 0;
    int atlas_spacing = 0;
    int atlas_tile_count = 0;
    std::vector<Rml::byte> atlas_rgba;
    std::vector<std::string> atlas_texture_uris;
    std::string rendered_atlas_signature;
    std::string active_auto_set_name;
    std::vector<std::string> auto_set_names;
    std::array<int, 16> auto_slots{};
    bool active_layer_is_auto = false;
    std::string rendered_auto_signature;
    std::string rendered_auto_set_signature;

    std::vector<DefinitionRow> definitions;
    bool has_model = false;
    std::string model_name;
    std::string model_info;
    std::string model_overrides;
    std::vector<ModelParamRow> model_params;
    std::vector<std::unique_ptr<Listener>> model_param_listeners;
    bool has_authoring_components = false;
    std::vector<AvailableComponentRow> available_components;
    std::vector<AuthoringComponentRow> authoring_components;
    std::string component_filter;
    std::string rendered_authoring_signature;
    std::vector<std::unique_ptr<Listener>> authoring_component_listeners;

    int tool = 0;
    int gizmo = 1;
    int panel = 2;        // Panel enum: scene0, tools1, inspector2, reference3, file4
    int mobile_panel = 0;
    bool drawer_open = false;
    bool mobile = false;
    float left_panel_width = 240.0f;
    float right_panel_width = 340.0f;
    int side_dock = 0;    // 0 = right, 1 = left
    bool syncing_scroll = false;

    std::vector<Command> commands;
    Command active_command;

    float dp_ratio = 1.0f;
    void* native_window = nullptr;
    Rml::Context* context = nullptr;
    Rml::ElementDocument* document = nullptr;
    std::vector<Rml::byte> font_buffer;
    std::unique_ptr<LoomisSystemInterface> system_interface;
#ifdef LOOMIS_UI_HEADLESS
    std::unique_ptr<Rml::RenderInterface> render_interface;
#else
    std::unique_ptr<RenderInterface_GL3> render_interface;
#endif
    std::unique_ptr<LoomisTextInputHandler> text_input_handler;
    std::vector<std::unique_ptr<Listener>> listeners;
    int frame_count = 0;
#ifdef __EMSCRIPTEN__
    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE webgl_context = 0;
#endif
};

UiState g_ui;
Rml::Element* g_touch_scroll_element = nullptr;
Rml::Vector2f g_touch_scroll_position;

Rml::Element* scrollableElementAt(double x, double y) {
    if (!g_ui.context) return nullptr;
    Rml::Element* element = g_ui.context->GetElementAtPoint(
        Rml::Vector2f(static_cast<float>(x), static_cast<float>(y)));
    while (element) {
        if (element->GetScrollHeight() > element->GetClientHeight() + 1.0f)
            return element;
        element = element->GetParentNode();
    }
    return nullptr;
}
std::string g_profiler_text = "Profiler idle";

void LoomisSystemInterface::SetClipboardText(const Rml::String& text) {
    clipboard = text;
#ifdef __EMSCRIPTEN__
    loomis_js_clipboard_set(text.data(), static_cast<int>(text.size()));
#elif defined(__ANDROID__)
    // Android clipboard bridging is handled by the host when available; keep the in-process
    // cache so copy/paste inside the editor works without a Java glue layer.
#elif !defined(LOOMIS_UI_HEADLESS)
    SDL_SetClipboardText(text.c_str());
#endif
}

void LoomisSystemInterface::GetClipboardText(Rml::String& text) {
#ifdef __EMSCRIPTEN__
    if (char* raw = loomis_js_clipboard_get()) {
        text = raw;
        std::free(raw);
        clipboard = text;
        return;
    }
#elif !defined(__ANDROID__) && !defined(LOOMIS_UI_HEADLESS)
    if (char* raw = SDL_GetClipboardText()) {
        text = raw;
        SDL_free(raw);
        clipboard = text;
        return;
    }
#endif
    text = clipboard;
}

void LoomisSystemInterface::ActivateKeyboard(Rml::Vector2f caret_position, float line_height) {
#ifdef __EMSCRIPTEN__
    (void)caret_position;
    (void)line_height;
#elif defined(__ANDROID__)
    (void)caret_position;
    (void)line_height;
    loomis_android_ime_show();
#elif !defined(LOOMIS_UI_HEADLESS)
    if (!g_ui.native_window) return;
    SDL_Window* window = static_cast<SDL_Window*>(g_ui.native_window);
    SDL_Rect rect{
        static_cast<int>(std::lround(caret_position.x)),
        static_cast<int>(std::lround(caret_position.y)),
        1,
        std::max(1, static_cast<int>(std::lround(line_height))),
    };
    SDL_SetTextInputArea(window, &rect, 0);
    SDL_StartTextInput(window);
#else
    (void)caret_position;
    (void)line_height;
#endif
}

void LoomisSystemInterface::DeactivateKeyboard() {
#if defined(__EMSCRIPTEN__)
#elif defined(__ANDROID__)
    loomis_android_ime_hide();
#elif !defined(LOOMIS_UI_HEADLESS)
    if (g_ui.native_window) SDL_StopTextInput(static_cast<SDL_Window*>(g_ui.native_window));
#endif
}

static int utf8CodepointCount(const char* data, int length) {
    if (!data || length <= 0) return 0;
    const char* begin = data;
    const char* finish = data + length;
    return static_cast<int>(Rml::StringUtilities::LengthUTF8(Rml::StringView(begin, finish)));
}

static Rml::StringView stringViewOf(const Rml::String& text) {
    return Rml::StringView(text.data(), text.data() + text.size());
}

void LoomisTextInputHandler::OnActivate(Rml::TextInputContext* input_context) {
    context = input_context;
    start = 0;
    end = 0;
    composing = false;
    g_ui.dirty = true;
}

void LoomisTextInputHandler::OnDeactivate(Rml::TextInputContext* input_context) {
    if (context == input_context) {
        context = nullptr;
        composing = false;
    }
    g_ui.dirty = true;
}

void LoomisTextInputHandler::OnDestroy(Rml::TextInputContext* input_context) {
    if (context == input_context) {
        context = nullptr;
        composing = false;
    }
}

void LoomisTextInputHandler::beginComposition() {
    if (!context) return;
    context->GetSelectionRange(start, end);
    composing = true;
}

void LoomisTextInputHandler::updateComposition(const char* data, int length) {
    if (!context) return;
    if (!composing) beginComposition();
    const Rml::String text(data && length > 0 ? data : "", data && length > 0 ? static_cast<size_t>(length) : 0);
    const int count = utf8CodepointCount(text.data(), static_cast<int>(text.size()));
    context->SetText(stringViewOf(text), start, end);
    end = start + count;
    context->SetCompositionRange(start, end);
    context->SetCursorPosition(end);
    composing = true;
    g_ui.dirty = true;
}

void LoomisTextInputHandler::commitComposition(const char* data, int length) {
    if (!context) return;
    if (!composing) beginComposition();
    // Remove the preview text (or selected text) then insert the committed string through the
    // normal textinput path so length limits and change handling stay consistent.
    const Rml::String empty;
    context->SetText(stringViewOf(empty), start, end);
    context->SetCompositionRange(start, start);
    context->SetCursorPosition(start);
    composing = false;
    if (data && length > 0 && g_ui.context) {
        g_ui.context->ProcessTextInput(Rml::String(data, static_cast<size_t>(length)));
    }
    g_ui.dirty = true;
}

void LoomisTextInputHandler::cancelComposition() {
    if (!context) return;
    if (composing) {
        const Rml::String empty;
        context->SetText(stringViewOf(empty), start, end);
        context->SetCompositionRange(start, start);
        context->SetCursorPosition(start);
        composing = false;
    }
    g_ui.dirty = true;
}

void LoomisTextInputHandler::handleSdlEdit(const char* data, int length, int cursor_start, int cursor_length) {
    if (!context) return;
    const Rml::String text(data && length > 0 ? data : "", data && length > 0 ? static_cast<size_t>(length) : 0);
    const int count = utf8CodepointCount(text.data(), static_cast<int>(text.size()));
    const bool was_composing = start != end;
    if (!was_composing) context->GetSelectionRange(start, end);
    if (was_composing || count > 0) context->SetText(stringViewOf(text), start, end);
    end = start + count;
    context->SetCompositionRange(start, end);
    if (count > 0 && cursor_start >= 0 && cursor_length >= 0) {
        context->SetSelectionRange(start + cursor_start, start + cursor_start + cursor_length);
    } else if (was_composing) {
        context->SetCursorPosition(end);
    }
    if (was_composing && count == 0) {
        // Commit/cancel: RmlUi's SDL flow clears the preedit here and inserts final text from
        // the following SDL_EVENT_TEXT_INPUT event.
        composing = false;
        start = 0;
        end = 0;
    }
    g_ui.dirty = true;
}

Rml::Element* byId(const char* id) {
    if (!g_ui.document) return nullptr;
    return g_ui.document->GetElementById(id);
}

Rml::ElementFormControlInput* inputById(const char* id) {
    Rml::Element* element = byId(id);
    if (!element) return nullptr;
    return static_cast<Rml::ElementFormControlInput*>(element);
}

void addListenerById(const char* id, Rml::EventId event_id, std::function<void(Rml::Event&)> callback, bool capture = false) {
    Rml::Element* element = byId(id);
    if (!element) {
        std::fprintf(stderr, "[editor-ui] missing element '%s'\n", id);
        return;
    }
    auto listener = std::make_unique<Listener>(std::move(callback));
    element->AddEventListener(event_id, listener.get(), capture);
    g_ui.listeners.push_back(std::move(listener));
}

// RmlUi text inputs emit `change` on every character insertion/deletion. Editor history is
// semantic, so commit text/numeric fields on Enter or focus loss instead of on each keystroke.
void addTextCommitListeners(const char* id, std::function<void()> commit) {
    addListenerById(id, Rml::EventId::Keydown, [commit](Rml::Event& event) {
        if (g_ui.syncing) return;
        const int key = event.GetParameter<int>("key_identifier", 0);
        if (key == Rml::Input::KI_RETURN || key == Rml::Input::KI_NUMPADENTER) commit();
    });
    addListenerById(id, Rml::EventId::Blur, [commit](Rml::Event&) {
        if (g_ui.syncing) return;
        commit();
    });
}

void pushCommand(int kind, int index = 0, int flag = 0, double v0 = 0, double v1 = 0, double v2 = 0, double v3 = 0, double v4 = 0, double v5 = 0, double v6 = 0, const std::string& text = "") {
    Command command;
    command.kind = kind;
    command.index = index;
    command.flag = flag;
    command.values[0] = v0;
    command.values[1] = v1;
    command.values[2] = v2;
    command.values[3] = v3;
    command.values[4] = v4;
    command.values[5] = v5;
    command.values[6] = v6;
    command.text = text;
    g_ui.commands.push_back(std::move(command));
    g_ui.dirty = true;
}

std::string escapeRml(const std::string& input) {
    std::string output;
    output.reserve(input.size());
    for (char character : input) {
        switch (character) {
        case '&': output += "&amp;"; break;
        case '<': output += "&lt;"; break;
        case '>': output += "&gt;"; break;
        case '"': output += "&quot;"; break;
        default: output.push_back(character); break;
        }
    }
    return output;
}

std::string kindLabel(int kind) {
    switch (kind) {
    case 0: return "Group";
    case 1: return "Mesh";
    case 2: return "Camera2D";
    case 3: return "Camera3D";
    case 4: return "Script";
    case 5: return "Model";
    case 6: return "Ref";
    case 7: return "Sprite";
    case 8: return "Tilemap";
    case 9: return "Prop";
    case 10: return "Terrain";
    case 11: return "SDF";
    case 12: return "Voxel";
    default: return "Node";
    }
}

std::string kindClass(int kind) {
    switch (kind) {
    case 0: return "group";
    case 2:
    case 3: return "overlay";
    case 5:
    case 6:
    case 7: return "overlay";
    case 1:
    case 8:
    case 9:
    case 10:
    case 11:
    case 12: return "box";
    default: return "prop";
    }
}

void commitModelParamById(const std::string& input_id) {
    if (g_ui.syncing) return;
    for (size_t index = 0; index < g_ui.model_params.size(); ++index) {
        if (g_ui.model_params[index].input_id != input_id) continue;
        auto* input = inputById(input_id.c_str());
        if (!input) return;
        pushCommand(SET_MODEL_PARAM, static_cast<int>(index), 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        return;
    }
}

#ifdef LOOMIS_UI_HEADLESS
class NoopRenderInterface : public Rml::RenderInterface {
public:
    Rml::CompiledGeometryHandle CompileGeometry(Rml::Span<const Rml::Vertex>, Rml::Span<const int>) override { return 1; }
    void RenderGeometry(Rml::CompiledGeometryHandle, Rml::Vector2f, Rml::TextureHandle) override {}
    void ReleaseGeometry(Rml::CompiledGeometryHandle) override {}
    Rml::TextureHandle LoadTexture(Rml::Vector2i& texture_dimensions, const Rml::String&) override {
        texture_dimensions = Rml::Vector2i(1, 1);
        return 1;
    }
    Rml::TextureHandle GenerateTexture(Rml::Span<const Rml::byte>, Rml::Vector2i) override { return 1; }
    void ReleaseTexture(Rml::TextureHandle) override {}
    void EnableScissorRegion(bool) override {}
    void SetScissorRegion(Rml::Rectanglei) override {}
};
#else
class LoomisRenderInterface : public RenderInterface_GL3 {
public:
    Rml::TextureHandle LoadTexture(Rml::Vector2i& texture_dimensions, const Rml::String& source) override;
};
#endif

int atlasColumns(int width, int tile_width, int margin, int spacing) {
    const long long usable = static_cast<long long>(width) - static_cast<long long>(margin) * 2;
    const long long stride = static_cast<long long>(tile_width) + static_cast<long long>(spacing);
    if (tile_width <= 0 || stride <= 0 || usable < tile_width) return 0;
    return static_cast<int>((usable + spacing) / stride);
}

std::vector<Rml::byte> buildCheckerTileThumbnail(int tile_id, int& out_w, int& out_h) {
    const int tw = g_ui.atlas_tile_width;
    const int th = g_ui.atlas_tile_height;
    const int cols = atlasColumns(g_ui.atlas_width, tw, g_ui.atlas_margin, g_ui.atlas_spacing);
    if (tile_id <= 0 || cols <= 0 || tw <= 0 || th <= 0 || g_ui.atlas_rgba.empty()) return {};
    const int idx = tile_id - 1;
    const int src_x = g_ui.atlas_margin + (idx % cols) * (tw + g_ui.atlas_spacing);
    const int src_y = g_ui.atlas_margin + (idx / cols) * (th + g_ui.atlas_spacing);
    if (src_x < 0 || src_y < 0 || src_x + tw > g_ui.atlas_width || src_y + th > g_ui.atlas_height) return {};
    const int max_dim = std::max(tw, th);
    const int scale = std::max(1, std::min(4, 48 / max_dim));
    out_w = tw * scale;
    out_h = th * scale;
    std::vector<Rml::byte> out(static_cast<size_t>(out_w) * static_cast<size_t>(out_h) * 4, 0);
    const int check_size = std::max(4, out_w / 4);
    for (int y = 0; y < out_h; ++y) {
        const int sy = src_y + y / scale;
        for (int x = 0; x < out_w; ++x) {
            const int sx = src_x + x / scale;
            const size_t src_off = (static_cast<size_t>(sy) * static_cast<size_t>(g_ui.atlas_width) + static_cast<size_t>(sx)) * 4;
            const bool light = (((x / check_size) + (y / check_size)) & 1) == 0;
            const unsigned br = light ? 44u : 28u;
            const unsigned bg = light ? 56u : 37u;
            const unsigned bb = light ? 74u : 51u;
            const unsigned sr = g_ui.atlas_rgba[src_off + 0];
            const unsigned sg = g_ui.atlas_rgba[src_off + 1];
            const unsigned sb = g_ui.atlas_rgba[src_off + 2];
            const unsigned sa = g_ui.atlas_rgba[src_off + 3];
            const unsigned inv = 255u - sa;
            const size_t dst_off = (static_cast<size_t>(y) * static_cast<size_t>(out_w) + static_cast<size_t>(x)) * 4;
            out[dst_off + 0] = static_cast<Rml::byte>((sr * sa + br * inv + 127u) / 255u);
            out[dst_off + 1] = static_cast<Rml::byte>((sg * sa + bg * inv + 127u) / 255u);
            out[dst_off + 2] = static_cast<Rml::byte>((sb * sa + bb * inv + 127u) / 255u);
            out[dst_off + 3] = 255;
        }
    }
    return out;
}

std::vector<Rml::byte> buildCornerMaskGlyph(int mask) {
    constexpr int size = 16;
    std::vector<Rml::byte> out(size * size * 4, 255);
    for (int y = 0; y < size; ++y) {
        for (int x = 0; x < size; ++x) {
            const bool is_gap = (x == 7 || x == 8 || y == 7 || y == 8);
            const bool right = x >= 8;
            const bool bottom = y >= 8;
            const int bit = (bottom ? (right ? 8 : 4) : (right ? 2 : 1));
            const bool on = !is_gap && ((mask & bit) != 0);
            const size_t off = (static_cast<size_t>(y) * size + static_cast<size_t>(x)) * 4;
            if (is_gap) {
                out[off + 0] = 14;
                out[off + 1] = 21;
                out[off + 2] = 33;
            } else if (on) {
                out[off + 0] = 112;
                out[off + 1] = 212;
                out[off + 2] = 255;
            } else {
                out[off + 0] = 30;
                out[off + 1] = 43;
                out[off + 2] = 61;
            }
            out[off + 3] = 255;
        }
    }
    return out;
}

#ifndef LOOMIS_UI_HEADLESS
Rml::TextureHandle LoomisRenderInterface::LoadTexture(Rml::Vector2i& texture_dimensions, const Rml::String& source) {
    if (source.rfind("loomis-tile:", 0) == 0) {
        const size_t sep = source.find(':', 12);
        if (sep == Rml::String::npos) return {};
        const unsigned long gen = std::strtoul(source.c_str() + 12, nullptr, 10);
        const int tile_id = std::atoi(source.c_str() + sep + 1);
        if (gen != g_ui.atlas_generation || tile_id <= 0) return {};
        int out_w = 0;
        int out_h = 0;
        std::vector<Rml::byte> pixels = buildCheckerTileThumbnail(tile_id, out_w, out_h);
        if (pixels.empty() || out_w <= 0 || out_h <= 0) return {};
        texture_dimensions.x = out_w;
        texture_dimensions.y = out_h;
        return GenerateTexture({pixels.data(), pixels.size()}, texture_dimensions);
    }
    if (source.rfind("loomis-mask:", 0) == 0) {
        const int mask = std::clamp(std::atoi(source.c_str() + 12), 0, 15);
        std::vector<Rml::byte> pixels = buildCornerMaskGlyph(mask);
        texture_dimensions.x = 16;
        texture_dimensions.y = 16;
        return GenerateTexture({pixels.data(), pixels.size()}, texture_dimensions);
    }
    return RenderInterface_GL3::LoadTexture(texture_dimensions, source);
}
#endif

void releaseTrackedAtlasTextures() {
    if (!g_ui.render_interface) {
        g_ui.atlas_texture_uris.clear();
        return;
    }
    for (const std::string& uri : g_ui.atlas_texture_uris) {
        Rml::ReleaseTexture(uri, g_ui.render_interface.get());
    }
    g_ui.atlas_texture_uris.clear();
}

void syncAtlasPaletteToDocument() {
    Rml::Element* container = byId("atlas-palette");
    if (!container) return;
    const bool has_atlas = !g_ui.atlas_rgba.empty() && g_ui.atlas_tile_count > 0 && g_ui.atlas_tile_width > 0 && g_ui.atlas_tile_height > 0;
    const int count = has_atlas ? std::min(g_ui.atlas_tile_count, 256) : 16;
    const std::string sig = std::to_string(g_ui.atlas_generation) + ":" + (has_atlas ? "1" : "0") + ":" + std::to_string(count);
    if (sig != g_ui.rendered_atlas_signature) {
        g_ui.rendered_atlas_signature = sig;
        std::string rml;
        rml.reserve(static_cast<size_t>(count) * 140);
        for (int tile = 1; tile <= count; ++tile) {
            const std::string selected = (tile == g_ui.palette_tile) ? " selected" : "";
            if (has_atlas) {
                const std::string uri = "loomis-tile:" + std::to_string(g_ui.atlas_generation) + ":" + std::to_string(tile);
                g_ui.atlas_texture_uris.push_back(uri);
                rml += "<button id=\"palette-tile-" + std::to_string(tile) + "\" class=\"atlas-tile" + selected + "\">";
                rml += "<img class=\"atlas-tile-img\" src=\"" + uri + "\"/>";
                rml += "<span class=\"tile-badge\">" + std::to_string(tile) + "</span></button>";
            } else {
                rml += "<button id=\"palette-tile-" + std::to_string(tile) + "\"" + (selected.empty() ? "" : " class=\"selected\"") + ">" + std::to_string(tile) + "</button>";
            }
        }
        container->SetInnerRML(rml);
    } else {
        for (int tile = 1; tile <= count; ++tile) {
            const std::string id = "palette-tile-" + std::to_string(tile);
            if (Rml::Element* element = byId(id.c_str())) element->SetClass("selected", tile == g_ui.palette_tile);
        }
    }
}

void syncAutoTileUiToDocument() {
    if (Rml::Element* strip = byId("auto-set-strip")) {
        std::string set_sig = g_ui.active_auto_set_name + "|";
        for (const std::string& name : g_ui.auto_set_names) {
            set_sig += name;
            set_sig += "\n";
        }
        if (set_sig != g_ui.rendered_auto_set_signature) {
            g_ui.rendered_auto_set_signature = set_sig;
            std::string rml;
            if (g_ui.auto_set_names.empty()) {
                rml = "<span class=\"muted\">No auto-tile set yet (add a Dual Grid layer)</span>";
            } else {
                for (size_t i = 0; i < g_ui.auto_set_names.size(); ++i) {
                    const std::string& name = g_ui.auto_set_names[i];
                    const bool active = (name == g_ui.active_auto_set_name);
                    rml += "<button id=\"auto-set-btn-" + std::to_string(i) + "\"" + (active ? " class=\"selected\"" : "") + ">" + escapeRml(name) + "</button>";
                }
            }
            strip->SetInnerRML(rml);
        }
    }
    if (Rml::Element* grid = byId("auto-mask-grid")) {
        const bool has_atlas = !g_ui.atlas_rgba.empty() && g_ui.atlas_tile_count > 0 && g_ui.atlas_tile_width > 0 && g_ui.atlas_tile_height > 0;
        std::string sig = std::to_string(g_ui.atlas_generation) + ":" + (has_atlas ? "1" : "0") + ":" + g_ui.active_auto_set_name + ":";
        for (int mask = 0; mask < 16; ++mask) sig += std::to_string(g_ui.auto_slots[mask]) + ",";
        if (sig != g_ui.rendered_auto_signature) {
            g_ui.rendered_auto_signature = sig;
            std::string rml;
            rml.reserve(2400);
            for (int mask = 0; mask < 16; ++mask) {
                const int tile_id = g_ui.auto_slots[mask];
                const bool selected = (mask == g_ui.auto_mask);
                rml += "<button id=\"auto-mask-" + std::to_string(mask) + "\" class=\"mask-slot" + (selected ? " selected" : "") + "\">";
                rml += "<div class=\"mask-slot-row\">";
                rml += "<img class=\"mask-corner-img\" src=\"loomis-mask:" + std::to_string(mask) + "\"/>";
                if (has_atlas && tile_id > 0 && tile_id <= g_ui.atlas_tile_count) {
                    const std::string uri = "loomis-tile:" + std::to_string(g_ui.atlas_generation) + ":" + std::to_string(tile_id);
                    rml += "<img class=\"mask-slot-tile\" src=\"" + uri + "\"/>";
                } else {
                    rml += "<span class=\"mask-slot-empty\">" + (tile_id > 0 ? std::to_string(tile_id) : std::string("-")) + "</span>";
                }
                rml += "</div>";
                rml += "<span class=\"mask-slot-label\">m" + std::to_string(mask) + (tile_id > 0 ? (" #" + std::to_string(tile_id)) : "") + "</span>";
                rml += "</button>";
            }
            grid->SetInnerRML(rml);
        } else {
            for (int mask = 0; mask < 16; ++mask) {
                const std::string id = "auto-mask-" + std::to_string(mask);
                if (Rml::Element* element = byId(id.c_str())) element->SetClass("selected", mask == g_ui.auto_mask);
            }
        }
    }
}

void syncModelParamsToDocument() {
    Rml::Element* container = byId("model-params");
    if (!container) return;
    std::string rml;
    for (const ModelParamRow& param : g_ui.model_params) {
        rml += "<div class=\"field-row\"><span class=\"field-label\">" + escapeRml(param.name) + "</span>";
        rml += "<input id=\"" + param.input_id + "\" type=\"text\" class=\"field-input\" value=\"" + escapeRml(param.value) + "\"/></div>";
    }
    if (rml.empty()) rml = "<div class=\"muted\">No parameters</div>";
    container->SetInnerRML(rml);
    g_ui.model_param_listeners.clear();
    for (const ModelParamRow& param : g_ui.model_params) {
        Rml::Element* input = byId(param.input_id.c_str());
        if (!input) continue;
        const std::string input_id = param.input_id;
        auto key_listener = std::make_unique<Listener>([input_id](Rml::Event& event) {
            if (g_ui.syncing) return;
            const int key = event.GetParameter<int>("key_identifier", 0);
            if (key == Rml::Input::KI_RETURN || key == Rml::Input::KI_NUMPADENTER) commitModelParamById(input_id);
        });
        input->AddEventListener(Rml::EventId::Keydown, key_listener.get());
        g_ui.model_param_listeners.push_back(std::move(key_listener));
        auto blur_listener = std::make_unique<Listener>([input_id](Rml::Event&) {
            commitModelParamById(input_id);
        });
        input->AddEventListener(Rml::EventId::Blur, blur_listener.get());
        g_ui.model_param_listeners.push_back(std::move(blur_listener));
    }
    g_ui.dirty = true;
}

void renderAuthoringPicker() {
    Rml::Element* container = byId("component-picker-list");
    if (!container) return;
    std::string needle = g_ui.component_filter;
    for (char& character : needle) character = static_cast<char>(std::tolower(static_cast<unsigned char>(character)));
    std::string rml;
    for (const AvailableComponentRow& row : g_ui.available_components) {
        if (!needle.empty()) {
            std::string haystack = row.label + " " + row.name + " " + row.category;
            for (char& character : haystack) character = static_cast<char>(std::tolower(static_cast<unsigned char>(character)));
            if (haystack.find(needle) == std::string::npos) continue;
        }
        const std::string display_label = row.label.empty() ? (row.name.empty() ? std::string("Component") : row.name) : row.label;
        rml += "<button id=\"component-choice-" + std::to_string(row.schema_index) + "\" class=\"component-choice\">";
        rml += escapeRml(display_label) + "<span class=\"component-name\"> " + escapeRml(row.category) + " · " + escapeRml(row.name) + "</span>";
        rml += "</button>";
    }
    if (rml.empty()) rml = "<div class=\"muted\">" + std::string(g_ui.available_components.empty() ? "All authorable components are on this node." : "No matching components.") + "</div>";
    container->SetInnerRML(rml);
}

static void appendSignaturePart(std::string& out, const std::string& value) {
    out.append(std::to_string(value.size()));
    out.push_back(':');
    out.append(value);
    out.push_back(';');
}

static void appendSignaturePart(std::string& out, int value) {
    out.append(std::to_string(value));
    out.push_back(';');
}

static std::string authoringComponentsSignature() {
    std::string out;
    appendSignaturePart(out, g_ui.has_selection ? 1 : 0);
    appendSignaturePart(out, g_ui.component_filter);
    appendSignaturePart(out, static_cast<int>(g_ui.available_components.size()));
    for (const AvailableComponentRow& row : g_ui.available_components) {
        appendSignaturePart(out, row.schema_index);
        appendSignaturePart(out, row.name);
        appendSignaturePart(out, row.label);
        appendSignaturePart(out, row.category);
    }
    appendSignaturePart(out, static_cast<int>(g_ui.authoring_components.size()));
    for (const AuthoringComponentRow& component : g_ui.authoring_components) {
        appendSignaturePart(out, component.schema_index);
        appendSignaturePart(out, component.name);
        appendSignaturePart(out, component.label);
        appendSignaturePart(out, component.removable ? 1 : 0);
        appendSignaturePart(out, component.reason);
        appendSignaturePart(out, static_cast<int>(component.fields.size()));
        for (const AuthoringFieldRow& field : component.fields) {
            appendSignaturePart(out, field.component_index);
            appendSignaturePart(out, field.field_index);
            appendSignaturePart(out, field.kind);
            appendSignaturePart(out, field.label);
            appendSignaturePart(out, field.value);
            appendSignaturePart(out, field.overridden ? 1 : 0);
            appendSignaturePart(out, field.can_reset ? 1 : 0);
            appendSignaturePart(out, field.reset_clears ? 1 : 0);
        }
    }
    return out;
}

void syncAuthoringComponentsToDocument() {
    Rml::Element* root = byId("authoring-components");
    if (!root) return;
    const std::string signature = authoringComponentsSignature();
    if (signature == g_ui.rendered_authoring_signature) return;

    std::string rml;
    if (!g_ui.has_selection) {
        rml = "<div class=\"muted\">Select a node to add or edit components.</div>";
        root->SetInnerRML(rml);
        g_ui.authoring_component_listeners.clear();
        g_ui.rendered_authoring_signature = signature;
        g_ui.dirty = true;
        return;
    }
    for (const AuthoringComponentRow& component : g_ui.authoring_components) {
        rml += "<div class=\"component-card\">";
        const std::string component_label = component.label.empty() ? (component.name.empty() ? std::string("Component") : component.name) : component.label;
        rml += "<div class=\"component-head\"><div class=\"component-title\">" + escapeRml(component_label) +
            "<span class=\"component-name\">" + escapeRml(component.name) + "</span></div>";
        rml += "<button id=\"component-remove-" + std::to_string(component.schema_index) + "\" class=\"danger component-field-reset" +
            std::string(component.removable ? "\">Remove" : " disabled\" disabled=\"disabled\">Remove") + "</button></div>";
        if (!component.reason.empty()) {
            rml += "<div class=\"muted component-note\">" + escapeRml(component.reason) + "</div>";
        }
        for (const AuthoringFieldRow& field : component.fields) {
            const std::string input_id = "cf-" + std::to_string(field.component_index) + "-" + std::to_string(field.field_index);
            const std::string reset_id = "cf-reset-" + std::to_string(field.component_index) + "-" + std::to_string(field.field_index);
            rml += "<div class=\"field-row\"><span class=\"field-label\">" + escapeRml(field.label) + "</span>";
            if (field.kind == 3) {
                rml += "<input id=\"" + input_id + "\" type=\"checkbox\" class=\"field-input\"" + (field.value == "true" ? " checked=\"checked\"" : "") + "/>";
            } else {
                rml += "<input id=\"" + input_id + "\" type=\"text\" class=\"field-input\" value=\"" + escapeRml(field.value) + "\"/>";
            }
            rml += "<button id=\"" + reset_id + "\" class=\"component-field-reset" + (field.can_reset ? "\">Def" : " disabled\" disabled=\"disabled\">Def") + "</button>";
            rml += "</div>";
        }
        rml += "</div>";
    }
    rml += "<div class=\"component-picker\"><span class=\"bar-label\">ADD COMPONENT</span>";
    rml += "<div class=\"field-row\"><input id=\"inp-component-filter\" type=\"text\" class=\"field-input\" value=\"" + escapeRml(g_ui.component_filter) + "\" placeholder=\"Search components\"/></div>";
    rml += "<div id=\"component-picker-list\"></div></div>";
    root->SetInnerRML(rml);
    g_ui.authoring_component_listeners.clear();

    for (const AuthoringComponentRow& component : g_ui.authoring_components) {
        for (const AuthoringFieldRow& field : component.fields) {
            const std::string input_id = "cf-" + std::to_string(field.component_index) + "-" + std::to_string(field.field_index);
            Rml::Element* input = byId(input_id.c_str());
            if (!input) continue;
            const int component_index = field.component_index;
            const int field_index = field.field_index;
            const std::string snapshot = field.value;
            if (field.kind == 3) {
                auto listener = std::make_unique<Listener>([component_index, field_index, snapshot](Rml::Event& event) {
                    if (g_ui.syncing) return;
                    const bool checked = event.GetParameter<bool>("checked", false);
                    if ((checked ? std::string("true") : std::string("false")) == snapshot) return;
                    pushCommand(SET_COMPONENT_FIELD, component_index, field_index, 0, 0, 0, 0, 0, 0, 0, checked ? "true" : "false");
                });
                input->AddEventListener(Rml::EventId::Change, listener.get());
                g_ui.authoring_component_listeners.push_back(std::move(listener));
            } else {
                auto commit = [input_id, component_index, field_index, snapshot]() {
                    if (g_ui.syncing) return;
                    auto* current = inputById(input_id.c_str());
                    if (!current) return;
                    const std::string value = current->GetValue().c_str();
                    if (value == snapshot) return;
                    pushCommand(SET_COMPONENT_FIELD, component_index, field_index, 0, 0, 0, 0, 0, 0, 0, value);
                };
                auto key_listener = std::make_unique<Listener>([commit](Rml::Event& event) {
                    const int key = event.GetParameter<int>("key_identifier", 0);
                    if (key == Rml::Input::KI_RETURN || key == Rml::Input::KI_NUMPADENTER) commit();
                });
                input->AddEventListener(Rml::EventId::Keydown, key_listener.get());
                g_ui.authoring_component_listeners.push_back(std::move(key_listener));
                auto blur_listener = std::make_unique<Listener>([commit](Rml::Event&) { commit(); });
                input->AddEventListener(Rml::EventId::Blur, blur_listener.get());
                g_ui.authoring_component_listeners.push_back(std::move(blur_listener));
            }
        }
    }
    if (Rml::Element* filter = byId("inp-component-filter")) {
        auto apply_filter = []() {
            auto* input = inputById("inp-component-filter");
            if (!input) return;
            std::string next = input->GetValue().c_str();
            if (next == g_ui.component_filter) return;
            g_ui.component_filter = std::move(next);
            renderAuthoringPicker();
            g_ui.dirty = true;
        };
        auto change_listener = std::make_unique<Listener>([apply_filter](Rml::Event&) { apply_filter(); });
        filter->AddEventListener(Rml::EventId::Change, change_listener.get());
        g_ui.authoring_component_listeners.push_back(std::move(change_listener));
        auto key_listener = std::make_unique<Listener>([apply_filter](Rml::Event& event) {
            const int key = event.GetParameter<int>("key_identifier", 0);
            if (key == Rml::Input::KI_RETURN || key == Rml::Input::KI_NUMPADENTER) apply_filter();
        });
        filter->AddEventListener(Rml::EventId::Keydown, key_listener.get());
        g_ui.authoring_component_listeners.push_back(std::move(key_listener));
    }
    renderAuthoringPicker();
    g_ui.rendered_authoring_signature = signature;
    g_ui.dirty = true;
}

std::string formatNumber(double value, int decimals);

void applyPanelLayout() {
    Rml::Element* workspace = byId("workspace");
    if (!workspace) return;

    static const char* ids[5] = {"scene-panel", "split-scene", "viewport", "split-side", "side-panel"};
    static const int order_right[5] = {0, 1, 2, 3, 4};
    static const int order_left[5] = {4, 3, 0, 1, 2};
    const bool dock_left = g_ui.side_dock == 1;
    const int* order = dock_left ? order_left : order_right;

    bool order_matches = true;
    int seen = 0;
    for (Rml::Element* child = workspace->GetFirstChild(); child != nullptr; child = child->GetNextSibling()) {
        const Rml::String& child_id = child->GetId();
        if (child_id.empty()) continue;
        if (seen >= 5 or child_id != ids[order[seen]]) {
            order_matches = false;
            break;
        }
        seen += 1;
    }
    if (!order_matches or seen != 5) {
        Rml::ElementPtr owned[5];
        for (int index = 0; index < 5; ++index) {
            Rml::Element* element = byId(ids[index]);
            if (element) owned[index] = workspace->RemoveChild(element);
        }
        for (int slot = 0; slot < 5; ++slot) {
            const int index = order[slot];
            if (owned[index]) workspace->AppendChild(std::move(owned[index]));
        }
    }

    auto setPanelWidth = [](const char* id, float width) {
        Rml::Element* panel = byId(id);
        if (!panel) return;
        const std::string value = formatNumber(std::max(width, 100.0f), 0) + "dp";
        panel->SetProperty("width", value);
        panel->SetProperty("flex", "0 0 " + value);
    };
    setPanelWidth("scene-panel", g_ui.left_panel_width);
    setPanelWidth("side-panel", g_ui.right_panel_width);
    if (Rml::Element* side = byId("side-panel")) {
        side->SetClass("docked-left", dock_left);
    }
}

template <typename AppendRow>
void syncVirtualList(
    const char* list_id,
    size_t count,
    int row_height_dp,
    int gap_dp,
    int selected_index,
    bool ensure_selected,
    const char* empty_rml,
    AppendRow append_row) {
    Rml::Element* list = byId(list_id);
    if (!list) return;

    if (count == 0) {
        list->SetInnerRML(empty_rml);
        g_ui.dirty = true;
        return;
    }

    const float scale = g_ui.dp_ratio > 0.0f ? g_ui.dp_ratio : 1.0f;
    const int stride_dp = std::max(row_height_dp + gap_dp, 1);
    const float stride_px = static_cast<float>(stride_dp) * scale;
    const bool previous_sync = g_ui.syncing_scroll;
    g_ui.syncing_scroll = true;

    float list_height_px = list->GetClientHeight();
    if (!(list_height_px > 1.0f)) list_height_px = 560.0f * scale;

    if (ensure_selected and selected_index >= 0 and static_cast<size_t>(selected_index) < count) {
        const float row_top_px = static_cast<float>(selected_index) * stride_px;
        const float row_bottom_px = row_top_px + static_cast<float>(row_height_dp) * scale;
        const float scroll_top = list->GetScrollTop();
        if (row_top_px < scroll_top) {
            list->SetScrollTop(row_top_px);
        } else if (row_bottom_px > scroll_top + list_height_px) {
            list->SetScrollTop(row_bottom_px - list_height_px);
        }
    }

    const float scroll_top = list->GetScrollTop();
    const float scroll_dp = scroll_top / scale;
    const float viewport_dp = list_height_px / scale;
    constexpr size_t overscan = 4;
    size_t first = scroll_dp > 0.0f ? static_cast<size_t>(scroll_dp / static_cast<float>(stride_dp)) : 0;
    if (first > overscan) first -= overscan;
    else first = 0;
    const size_t visible_rows = static_cast<size_t>(std::ceil(viewport_dp / static_cast<float>(stride_dp))) + 1;
    size_t last = std::min(count, first + visible_rows + overscan * 2);
    if (first >= count) {
        first = count > visible_rows ? count - visible_rows : 0;
        last = count;
    }

    std::string rml;
    if (first > 0) {
        rml += "<div class=\"virtual-spacer\" style=\"height: " + formatNumber(static_cast<double>(first * stride_dp), 0) + "dp\"></div>";
    }
    for (size_t index = first; index < last; ++index) {
        append_row(index, rml);
    }
    if (last < count) {
        rml += "<div class=\"virtual-spacer\" style=\"height: " + formatNumber(static_cast<double>((count - last) * stride_dp), 0) + "dp\"></div>";
    }
    list->SetInnerRML(rml);
    g_ui.syncing_scroll = previous_sync;
    g_ui.dirty = true;
}

int rowHeightDp() {
    return g_ui.mobile ? 42 : 30;
}

void syncNodesToDocument(bool ensure_selected = true) {
    int selected = -1;
    for (size_t index = 0; index < g_ui.nodes.size(); ++index) {
        if (g_ui.nodes[index].selected) {
            selected = static_cast<int>(index);
            break;
        }
    }
    syncVirtualList(
        "scene-list",
        g_ui.nodes.size(),
        rowHeightDp(),
        2,
        selected,
        ensure_selected,
        "<div class=\"muted\">No nodes in this scene.</div>",
        [](size_t index, std::string& rml) {
            const NodeRow& node = g_ui.nodes[index];
            const int depth = std::min(std::max(node.depth, 0), 5);
            rml += "<div id=\"node-row-" + std::to_string(index) + "\" class=\"tree-row indent-" + std::to_string(depth);
            if (node.selected) rml += " selected";
            rml += "\"><span class=\"row-icon " + kindClass(node.kind) + "\"></span>";
            rml += "<span class=\"row-name\">" + escapeRml(node.name) + "</span>";
            rml += "<span class=\"row-kind\">" + kindLabel(node.kind) + "</span></div>";
        });
}

void syncScenesToDocument() {
    Rml::Element* list = byId("project-scene-list");
    if (!list) return;
    std::string rml;
    for (size_t index = 0; index < g_ui.scenes.size(); ++index) {
        const SceneRow& scene = g_ui.scenes[index];
        rml += "<div id=\"scene-row-" + std::to_string(index) + "\" class=\"tree-row";
        if (scene.active) rml += " selected";
        rml += "\"><span class=\"row-icon overlay\"></span>";
        rml += "<span class=\"row-name\">" + escapeRml(scene.path) + "</span>";
        if (scene.dirty) rml += "<span class=\"row-kind\">unsaved</span>";
        rml += "</div>";
    }
    if (rml.empty()) rml = "<div class=\"muted\">No scenes in this project.</div>";
    list->SetInnerRML(rml);
}

void syncScriptsToDocument(bool ensure_selected = true) {
    int selected = -1;
    for (size_t index = 0; index < g_ui.scripts.size(); ++index) {
        if (g_ui.scripts[index].selected) {
            selected = static_cast<int>(index);
            break;
        }
    }
    syncVirtualList(
        "script-list",
        g_ui.scripts.size(),
        rowHeightDp(),
        2,
        selected,
        ensure_selected,
        "<div class=\"muted\">No scripts declared in loomis.project.</div>",
        [](size_t index, std::string& rml) {
            const ScriptRow& script = g_ui.scripts[index];
            rml += "<div id=\"script-row-" + std::to_string(index) + "\" class=\"tree-row";
            if (script.selected) rml += " selected";
            rml += "\"><span class=\"row-icon " + std::string(script.ok ? "box" : "prop") + "\"></span>";
            rml += "<span class=\"row-name\">" + escapeRml(script.name) + "</span>";
            rml += "<span class=\"row-kind\">" + std::string(script.ok ? "ok" : "error") + "</span></div>";
        });
}

void syncDefinitionsToDocument() {
    syncVirtualList(
        "definition-list",
        g_ui.definitions.size(),
        rowHeightDp(),
        2,
        -1,
        false,
        "<div class=\"muted\">No parametric definitions registered.</div>",
        [](size_t index, std::string& rml) {
            const DefinitionRow& definition = g_ui.definitions[index];
            rml += "<div id=\"definition-row-" + std::to_string(index) + "\" class=\"tree-row\"><span class=\"row-icon group\"></span>";
            rml += "<span class=\"row-name\">" + escapeRml(definition.name) + "</span>";
            rml += "<span class=\"row-kind\">" + escapeRml(definition.summary) + "</span></div>";
        });
}

double readInputNumber(const char* id, double fallback);

void queueModelParamsFromFields() {
    for (size_t index = 0; index < g_ui.model_params.size(); ++index) {
        auto* input = inputById(g_ui.model_params[index].input_id.c_str());
        if (!input) continue;
        pushCommand(SET_MODEL_PARAM, static_cast<int>(index), 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
    }
}

void setInputValue(const char* id, const std::string& value) {
    auto* input = inputById(id);
    if (!input) return;
    g_ui.syncing = true;
    input->SetValue(value);
    g_ui.syncing = false;
}

std::string formatNumber(double value, int decimals = 2) {
    char buffer[64];
    std::snprintf(buffer, sizeof(buffer), "%.*f", decimals, value);
    return std::string(buffer);
}

double readInputNumber(const char* id, double fallback) {
    auto* input = inputById(id);
    if (!input) return fallback;
    const Rml::String value = input->GetValue();
    char* end = nullptr;
    const double parsed = std::strtod(value.c_str(), &end);
    if (end == value.c_str() || !std::isfinite(parsed)) return fallback;
    return parsed;
}

void queueTransformFromFields() {
    pushCommand(
        SET_TRANSFORM,
        0,
        0,
        readInputNumber("inp-x", 0),
        readInputNumber("inp-y", 0),
        readInputNumber("inp-z", 0),
        readInputNumber("inp-yaw", 0),
        readInputNumber("inp-sx", 1),
        readInputNumber("inp-sy", 1),
        readInputNumber("inp-sz", 1));
}

void applyModelToUi() {
    if (!g_ui.document) return;

    if (Rml::Element* element = byId("top-subtitle")) {
        std::string subtitle = g_ui.scene;
        if (g_ui.document_dirty) subtitle += "  ·  unsaved";
        element->SetInnerRML(escapeRml(subtitle));
    }
    if (Rml::Element* element = byId("status-message")) element->SetInnerRML(escapeRml(g_ui.status));
    if (Rml::Element* element = byId("log-line")) element->SetInnerRML(escapeRml(g_ui.status));
    const char* mode_text = !g_ui.playing ? "EDITING" : (g_ui.paused ? "PAUSED" : "PLAYING");
    if (Rml::Element* element = byId("status-mode")) element->SetInnerRML(mode_text);
    if (Rml::Element* element = byId("status-right")) element->SetInnerRML(g_ui.document_dirty ? "UNSAVED" : "RmlUi 6.3");

    if (Rml::Element* play = byId("btn-play")) {
        play->SetInnerRML(g_ui.playing ? "Stop" : "Play");
        play->SetClass("primary", !g_ui.playing);
        play->SetClass("danger", g_ui.playing);
    }
    if (Rml::Element* play_here = byId("btn-play-here")) {
        play_here->SetInnerRML(g_ui.playing ? "Stop Play" : "Play Here");
        play_here->SetClass("primary", !g_ui.playing);
        play_here->SetClass("danger", g_ui.playing);
    }
    if (auto* pause_button = byId("btn-play-pause")) {
        pause_button->SetInnerRML(g_ui.playing ? (g_ui.paused ? "Resume" : "Pause") : "Pause");
        pause_button->SetClass("disabled", !g_ui.playing);
    }
    if (auto* step_button = byId("btn-play-step")) {
        step_button->SetInnerRML("Step");
        step_button->SetClass("disabled", !g_ui.playing);
    }
    if (auto* slow_button = byId("btn-play-slow")) {
        slow_button->SetInnerRML("Slow");
        slow_button->SetClass("disabled", !g_ui.playing);
    }
    if (auto* restart_button = byId("btn-play-restart")) {
        restart_button->SetInnerRML("Restart");
        restart_button->SetClass("disabled", !g_ui.playing);
    }
    if (Rml::Element* undo = byId("btn-undo")) undo->SetClass("disabled", !g_ui.can_undo);
    if (Rml::Element* redo = byId("btn-redo")) redo->SetClass("disabled", !g_ui.can_redo);

    if (Rml::Element* mode = byId("view-mode")) {
        const char* mode_rml = !g_ui.playing ? "EDIT MODE" : (g_ui.paused ? "PAUSED MODE" : "PLAY MODE");
        mode->SetInnerRML(mode_rml);
        mode->SetClass("play", g_ui.playing);
    }
    if (Rml::Element* selected = byId("view-selected")) {
        selected->SetInnerRML(g_ui.has_selection ? ("Selected: " + escapeRml(g_ui.sel_name)) : "Selected: —");
    }
    static const char* gizmo_names[] = {"None", "Move", "Rotate", "Scale"};
    const int gizmo_index = std::clamp(g_ui.gizmo, 0, 3);
    if (Rml::Element* gizmo = byId("view-gizmo")) gizmo->SetInnerRML(std::string("Gizmo: ") + gizmo_names[gizmo_index]);
    if (Rml::Element* legend = byId("gizmo-legend")) {
        legend->SetInnerRML(std::string(gizmo_names[gizmo_index]) + "  <span class=\"legend-x\">X</span> / <span class=\"legend-y\">Y</span> / <span class=\"legend-z\">Z</span>");
    }

    if (Rml::Element* doc = g_ui.document) {
        doc->SetClass("mobile", g_ui.mobile);
        doc->SetClass("drawer-open", g_ui.mobile && g_ui.drawer_open);
        const char* tabs[] = {"tools", "inspector", "reference", "file", "scripts"};
        for (const char* tab : tabs) {
            const int value = (std::string(tab) == "tools" ? 1 : std::string(tab) == "inspector" ? 2 : std::string(tab) == "reference" ? 3 : std::string(tab) == "file" ? 4 : 5);
            doc->SetClass(std::string("tab-") + tab, g_ui.panel == value);
        }
        const char* panels[] = {"scene", "tools", "inspect", "reference", "file", "scripts"};
        for (const char* panel_name : panels) {
            const int value = (std::string(panel_name) == "scene" ? 0 : std::string(panel_name) == "tools" ? 1 : std::string(panel_name) == "inspect" ? 2 : std::string(panel_name) == "reference" ? 3 : std::string(panel_name) == "file" ? 4 : 5);
            doc->SetClass(std::string("mp-") + panel_name, g_ui.mobile_panel == value);
        }
    }
    if (Rml::Element* menu = byId("btn-menu")) menu->SetInnerRML(g_ui.drawer_open ? "Close" : "Menu");

    auto setSelected = [](const char* id, bool selected) {
        if (Rml::Element* element = byId(id)) element->SetClass("selected", selected);
    };
    setSelected("tool-select", g_ui.tool == 0);
    setSelected("tool-walls", g_ui.tool == 1);
    setSelected("tool-prop", g_ui.tool == 2);
    setSelected("tool-image", g_ui.tool == 3);
    setSelected("tool-brush", g_ui.tool == 4);
    setSelected("tool-eraser", g_ui.tool == 5);
    setSelected("tool-rectangle", g_ui.tool == 6);
    setSelected("tool-fill", g_ui.tool == 7);
    setSelected("tool-eyedropper", g_ui.tool == 8);
    setSelected("gizmo-move-btn", g_ui.gizmo == 1);
    setSelected("gizmo-rotate-btn", g_ui.gizmo == 2);
    setSelected("gizmo-scale-btn", g_ui.gizmo == 3);
    setSelected("gizmo-off-btn", g_ui.gizmo == 0);
    setSelected("tab-tools", g_ui.panel == 1);
    setSelected("tab-inspector", g_ui.panel == 2);
    setSelected("tab-reference", g_ui.panel == 3);
    setSelected("tab-file", g_ui.panel == 4);
    setSelected("tab-scripts", g_ui.panel == 5);
    setSelected("m-tab-scene", g_ui.mobile_panel == 0);
    setSelected("m-tab-tools", g_ui.mobile_panel == 1);
    setSelected("m-tab-inspect", g_ui.mobile_panel == 2);
    setSelected("m-tab-reference", g_ui.mobile_panel == 3);
    setSelected("m-tab-file", g_ui.mobile_panel == 4);
    setSelected("m-tab-scripts", g_ui.mobile_panel == 5);

    setInputValue("inp-name", g_ui.sel_name);
    setInputValue("inp-script", g_ui.sel_script);
    setInputValue("inp-x", formatNumber(g_ui.sel_x));
    setInputValue("inp-y", formatNumber(g_ui.sel_y));
    setInputValue("inp-z", formatNumber(g_ui.sel_z));
    setInputValue("inp-yaw", formatNumber(g_ui.sel_yaw, 1));
    setInputValue("inp-sx", formatNumber(g_ui.sel_sx));
    setInputValue("inp-sy", formatNumber(g_ui.sel_sy));
    setInputValue("inp-sz", formatNumber(g_ui.sel_sz));
    if (auto* visible = inputById("inp-visible")) {
        g_ui.syncing = true;
        if (Rml::Element* element = visible) {
            if (g_ui.sel_visible) element->SetAttribute("checked", "");
            else element->RemoveAttribute("checked");
        }
        g_ui.syncing = false;
    }
    if (auto* opacity = inputById("inp-opacity")) {
        g_ui.syncing = true;
        opacity->SetValue(std::to_string(static_cast<int>(std::lround(g_ui.ref_opacity * 100.0))));
        g_ui.syncing = false;
    }
    if (auto* show = inputById("ref-show")) {
        g_ui.syncing = true;
        if (Rml::Element* element = show) {
            if (g_ui.ref_visible) element->SetAttribute("checked", "");
            else element->RemoveAttribute("checked");
        }
        g_ui.syncing = false;
    }
    if (Rml::Element* ref = byId("ref-label")) {
        ref->SetInnerRML(g_ui.ref_path.empty() ? "No reference image" : escapeRml(g_ui.ref_path + "  (opacity " + formatNumber(g_ui.ref_opacity) + (g_ui.ref_visible ? ", visible)" : ", hidden)")));
    }
    if (Rml::Element* overlay = byId("reference-overlay")) {
        overlay->SetClass("visible", g_ui.ref_visible && !g_ui.ref_path.empty());
        overlay->SetProperty("opacity", formatNumber(g_ui.ref_opacity));
    }
    if (Rml::Element* ref_label = byId("reference-overlay-label")) {
        ref_label->SetInnerRML(escapeRml(g_ui.ref_path.empty() ? "REFERENCE" : g_ui.ref_path));
    }

    if (Rml::Element* pane = byId("pane-model")) pane->SetClass("hidden", !g_ui.has_model);
    if (Rml::Element* pane = byId("pane-terrain")) pane->SetClass("hidden", !g_ui.has_terrain);
    setInputValue("inp-terrain-amplitude", formatNumber(g_ui.terrain_amplitude, 3));
    setInputValue("inp-terrain-frequency", formatNumber(g_ui.terrain_frequency, 4));
    setInputValue("inp-terrain-base", formatNumber(g_ui.terrain_base_height, 2));
    setInputValue("inp-terrain-seed", formatNumber(g_ui.terrain_seed, 0));
    setInputValue("inp-terrain-radius", formatNumber(g_ui.terrain_view_radius, 0));
    setInputValue("inp-terrain-chunk", formatNumber(g_ui.terrain_chunk_size, 1));
    setInputValue("inp-terrain-edit-x", formatNumber(g_ui.terrain_edit_x, 0));
    setInputValue("inp-terrain-edit-z", formatNumber(g_ui.terrain_edit_z, 0));
    setInputValue("inp-terrain-edit-delta", formatNumber(g_ui.terrain_edit_delta, 2));
    if (Rml::Element* pane = byId("pane-sdf")) pane->SetClass("hidden", !g_ui.has_sdf);
    setInputValue("inp-sdf-base-shape", formatNumber(g_ui.sdf_base_shape, 0));
    setInputValue("inp-sdf-base-size", formatNumber(g_ui.sdf_base_size, 2));
    setInputValue("inp-sdf-base-secondary", formatNumber(g_ui.sdf_base_secondary, 2));
    setInputValue("inp-sdf-base-x", formatNumber(g_ui.sdf_base_x, 2));
    setInputValue("inp-sdf-base-y", formatNumber(g_ui.sdf_base_y, 2));
    setInputValue("inp-sdf-base-z", formatNumber(g_ui.sdf_base_z, 2));
    setInputValue("inp-sdf-operand-shape", formatNumber(g_ui.sdf_operand_shape, 0));
    setInputValue("inp-sdf-operand-op", formatNumber(g_ui.sdf_operand_op, 0));
    setInputValue("inp-sdf-operand-size", formatNumber(g_ui.sdf_operand_size, 2));
    setInputValue("inp-sdf-operand-secondary", formatNumber(g_ui.sdf_operand_secondary, 2));
    setInputValue("inp-sdf-operand-x", formatNumber(g_ui.sdf_operand_x, 2));
    setInputValue("inp-sdf-operand-y", formatNumber(g_ui.sdf_operand_y, 2));
    setInputValue("inp-sdf-operand-z", formatNumber(g_ui.sdf_operand_z, 2));
    setInputValue("inp-sdf-cell-size", formatNumber(g_ui.sdf_cell_size, 2));
    setInputValue("inp-sdf-chunk-cells", formatNumber(g_ui.sdf_chunk_cells, 0));
    setInputValue("inp-sdf-radius", formatNumber(g_ui.sdf_view_radius, 0));
    setInputValue("inp-sdf-sharp", formatNumber(g_ui.sdf_sharp_edges, 0));
    setInputValue("inp-sdf-edit-active", formatNumber(g_ui.sdf_edit_active, 0));
    setInputValue("inp-sdf-edit-op", formatNumber(g_ui.sdf_edit_op, 0));
    setInputValue("inp-sdf-edit-shape", formatNumber(g_ui.sdf_edit_shape, 0));
    setInputValue("inp-sdf-edit-size", formatNumber(g_ui.sdf_edit_size, 2));
    setInputValue("inp-sdf-edit-secondary", formatNumber(g_ui.sdf_edit_secondary, 2));
    setInputValue("inp-sdf-edit-x", formatNumber(g_ui.sdf_edit_x, 2));
    setInputValue("inp-sdf-edit-y", formatNumber(g_ui.sdf_edit_y, 2));
    setInputValue("inp-sdf-edit-z", formatNumber(g_ui.sdf_edit_z, 2));
    if (Rml::Element* pane = byId("pane-voxel")) pane->SetClass("hidden", !g_ui.has_voxel);
    setInputValue("inp-voxel-shape", formatNumber(g_ui.voxel_shape, 0));
    setInputValue("inp-voxel-size", formatNumber(g_ui.voxel_size, 2));
    setInputValue("inp-voxel-x", formatNumber(g_ui.voxel_center_x, 2));
    setInputValue("inp-voxel-y", formatNumber(g_ui.voxel_center_y, 2));
    setInputValue("inp-voxel-z", formatNumber(g_ui.voxel_center_z, 2));
    setInputValue("inp-voxel-voxel-size", formatNumber(g_ui.voxel_voxel_size, 2));
    setInputValue("inp-voxel-chunk-voxels", formatNumber(g_ui.voxel_chunk_voxels, 0));
    setInputValue("inp-voxel-radius", formatNumber(g_ui.voxel_view_radius, 0));
    setInputValue("inp-voxel-greedy", formatNumber(g_ui.voxel_greedy, 0));
    setInputValue("inp-voxel-edit-active", formatNumber(g_ui.voxel_edit_active, 0));
    setInputValue("inp-voxel-edit-x", formatNumber(g_ui.voxel_edit_x, 0));
    setInputValue("inp-voxel-edit-y", formatNumber(g_ui.voxel_edit_y, 0));
    setInputValue("inp-voxel-edit-z", formatNumber(g_ui.voxel_edit_z, 0));
    setInputValue("inp-voxel-edit-solid", formatNumber(g_ui.voxel_edit_solid, 0));
    setInputValue("inp-voxel-edit-material", formatNumber(g_ui.voxel_edit_material, 0));
    if (Rml::Element* pane = byId("pane-tilemap")) pane->SetClass("hidden", !g_ui.has_tilemap);
    setInputValue("inp-tilemap-dual-grid", formatNumber(g_ui.tilemap_dual_grid, 0));
    setInputValue("inp-tilemap-tile-size", formatNumber(g_ui.tilemap_tile_size, 2));
    setInputValue("inp-tilemap-atlas-cols", formatNumber(g_ui.tilemap_atlas_cols, 0));
    setInputValue("inp-tilemap-atlas-rows", formatNumber(g_ui.tilemap_atlas_rows, 0));
    setInputValue("inp-palette-tile", formatNumber(g_ui.palette_tile, 0));
    setInputValue("inp-auto-mask", formatNumber(g_ui.auto_mask, 0));
    if (g_ui.auto_mask >= 0 && g_ui.auto_mask < 16) {
        setInputValue("inp-auto-tile", formatNumber(g_ui.auto_slots[g_ui.auto_mask], 0));
    }
    syncAtlasPaletteToDocument();
    syncAutoTileUiToDocument();
    setInputValue("inp-slice-width", formatNumber(g_ui.slice_tile_width, 0));
    setInputValue("inp-slice-height", formatNumber(g_ui.slice_tile_height, 0));
    setInputValue("inp-slice-margin", formatNumber(g_ui.slice_margin, 0));
    setInputValue("inp-slice-spacing", formatNumber(g_ui.slice_spacing, 0));
    if (Rml::Element* element = byId("tile-authoring-info")) {
        element->SetInnerRML(escapeRml(g_ui.tile_authoring_info + " · layer " + std::to_string(g_ui.active_tile_layer + 1) + "/" + std::to_string(g_ui.tile_layer_count)));
    }
    if (Rml::Element* element = byId("model-name")) element->SetInnerRML(escapeRml(g_ui.has_model ? ("Definition: " + g_ui.model_name) : ""));
    if (Rml::Element* element = byId("model-info")) element->SetInnerRML(escapeRml(g_ui.model_info));
    if (Rml::Element* element = byId("model-overrides")) element->SetInnerRML(escapeRml(g_ui.model_overrides));
    syncModelParamsToDocument();

    syncDefinitionsToDocument();
    syncNodesToDocument();
    syncScenesToDocument();
    syncScriptsToDocument();

    if (Rml::Element* element = byId("script-name")) {
        element->SetInnerRML(g_ui.script_name.empty() ? "No scripts" : escapeRml(g_ui.script_name + (g_ui.script_ok ? "  (ok)" : "  (error)")));
    }
    if (Rml::Element* element = byId("script-path")) element->SetInnerRML(escapeRml(g_ui.script_path));
    if (Rml::Element* element = byId("script-diagnostic")) {
        const std::string text = g_ui.script_diagnostic.empty() ? (g_ui.script_name.empty() ? "" : "No diagnostics") : g_ui.script_diagnostic;
        element->SetInnerRML(escapeRml(text));
    }
    if (Rml::Element* element = byId("typing-status")) element->SetInnerRML(escapeRml(g_ui.typing_status));
    if (Rml::Element* element = byId("script-source")) element->SetInnerRML(escapeRml(g_ui.script_source));
    if (Rml::Element* dock = byId("btn-dock-side")) dock->SetInnerRML(g_ui.side_dock == 1 ? "Dock Right" : "Dock Left");

    applyPanelLayout();
    g_ui.dirty = true;
}

void bindListeners() {
    addListenerById("scene-list", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* list = byId("scene-list");
        while (current != nullptr && current != list) {
            const Rml::String& id = current->GetId();
            if (id.rfind("node-row-", 0) == 0) {
                const int index = std::atoi(id.c_str() + 9);
                pushCommand(SELECT_NODE, index);
                return;
            }
            current = current->GetParentNode();
        }
    });

    addListenerById("pane-components", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* pane = byId("pane-components");
        while (current != nullptr && current != pane) {
            const std::string id = current->GetId().c_str();
            if (id.rfind("component-choice-", 0) == 0) {
                pushCommand(ADD_COMPONENT, std::atoi(id.c_str() + 17));
                return;
            }
            if (id.rfind("component-remove-", 0) == 0) {
                const int schema_index = std::atoi(id.c_str() + 17);
                for (const AuthoringComponentRow& row : g_ui.authoring_components) {
                    if (row.schema_index == schema_index && row.removable) {
                        pushCommand(REMOVE_COMPONENT, schema_index);
                        return;
                    }
                }
                return;
            }
            if (id.rfind("cf-reset-", 0) == 0) {
                int component_index = -1;
                int field_index = -1;
                if (std::sscanf(id.c_str(), "cf-reset-%d-%d", &component_index, &field_index) == 2) {
                    for (const AuthoringComponentRow& row : g_ui.authoring_components) {
                        if (row.schema_index != component_index) continue;
                        for (const AuthoringFieldRow& field : row.fields) {
                            if (field.field_index == field_index && field.can_reset) {
                                pushCommand(RESET_COMPONENT_FIELD, component_index, field_index);
                                return;
                            }
                        }
                    }
                }
                return;
            }
            current = current->GetParentNode();
        }
    });
    addListenerById("scene-list", Rml::EventId::Scroll, [](Rml::Event&) {
        if (g_ui.syncing_scroll) return;
        syncNodesToDocument(false);
    });
    addListenerById("definition-list", Rml::EventId::Scroll, [](Rml::Event&) {
        if (g_ui.syncing_scroll) return;
        syncDefinitionsToDocument();
    });
    addListenerById("script-list", Rml::EventId::Scroll, [](Rml::Event&) {
        if (g_ui.syncing_scroll) return;
        syncScriptsToDocument(false);
    });

    addListenerById("btn-menu", Rml::EventId::Click, [](Rml::Event&) { pushCommand(TOGGLE_DRAWER); });
    addListenerById("btn-dock-side", Rml::EventId::Click, [](Rml::Event&) { pushCommand(DOCK_SIDE); });
    addListenerById("btn-reset-layout", Rml::EventId::Click, [](Rml::Event&) { pushCommand(RESET_PANEL_LAYOUT); });
    addListenerById("tab-tools", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_PANEL, 1); });
    addListenerById("tab-inspector", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_PANEL, 2); });
    addListenerById("tab-reference", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_PANEL, 3); });
    addListenerById("tab-file", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_PANEL, 4); });
    addListenerById("tab-scripts", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_PANEL, 5); });
    addListenerById("m-tab-scene", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 0); });
    addListenerById("m-tab-tools", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 1); });
    addListenerById("m-tab-inspect", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 2); });
    addListenerById("m-tab-reference", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 3); });
    addListenerById("m-tab-file", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 4); });
    addListenerById("m-tab-scripts", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_MOBILE_PANEL, 5); });

    addListenerById("project-scene-list", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* list = byId("project-scene-list");
        while (current != nullptr && current != list) {
            const Rml::String& id = current->GetId();
            if (id.rfind("scene-row-", 0) == 0) {
                pushCommand(SELECT_SCENE, std::atoi(id.c_str() + 10));
                return;
            }
            current = current->GetParentNode();
        }
    });
    addListenerById("script-list", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* list = byId("script-list");
        while (current != nullptr && current != list) {
            const Rml::String& id = current->GetId();
            if (id.rfind("script-row-", 0) == 0) {
                pushCommand(SELECT_SCRIPT, std::atoi(id.c_str() + 11));
                return;
            }
            current = current->GetParentNode();
        }
    });

    addListenerById("tool-select", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 0); });
    addListenerById("tool-walls", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 1); });
    addListenerById("tool-prop", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 2); });
    addListenerById("tool-image", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 3); });
    addListenerById("tool-brush", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 4); });
    addListenerById("tool-eraser", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 5); });
    addListenerById("tool-rectangle", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 6); });
    addListenerById("tool-fill", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 7); });
    addListenerById("tool-eyedropper", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_TOOL, 8); });
    addListenerById("gizmo-move-btn", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_GIZMO, 1); });
    addListenerById("gizmo-rotate-btn", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_GIZMO, 2); });
    addListenerById("gizmo-scale-btn", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_GIZMO, 3); });
    addListenerById("gizmo-off-btn", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_GIZMO, 0); });

    addListenerById("btn-add-cube", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_NODE); });
    addListenerById("btn-add-terrain", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_TERRAIN); });
    addListenerById("btn-add-sdf", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_SDF); });
    addListenerById("btn-add-voxel", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_VOXEL); });
    addListenerById("btn-add-tilemap", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_TILEMAP); });
    addListenerById("btn-new-scene-2d", Rml::EventId::Click, [](Rml::Event&) { pushCommand(NEW_SCENE_2D); });
    addListenerById("btn-tool-new-scene-2d", Rml::EventId::Click, [](Rml::Event&) { pushCommand(NEW_SCENE_2D); });
    addListenerById("tile-add-tileset", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_TILESET); });
    addListenerById("tile-add-plain", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_TILEMAP_LAYER, 0, 0); });
    addListenerById("tile-add-auto", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_TILEMAP_LAYER, 0, 1); });
    addListenerById("tile-layer-prev", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_ACTIVE_LAYER, std::max(0, g_ui.active_tile_layer - 1)); });
    addListenerById("tile-layer-next", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_ACTIVE_LAYER, std::min(g_ui.tile_layer_count - 1, g_ui.active_tile_layer + 1)); });
    addListenerById("tile-layer-up", Rml::EventId::Click, [](Rml::Event&) { pushCommand(MOVE_LAYER, g_ui.active_tile_layer, -1); });
    addListenerById("tile-layer-down", Rml::EventId::Click, [](Rml::Event&) { pushCommand(MOVE_LAYER, g_ui.active_tile_layer, 1); });
    addListenerById("tile-layer-visible", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_LAYER_FLAG, g_ui.active_tile_layer, 1); });
    addListenerById("tile-layer-lock", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_LAYER_FLAG, g_ui.active_tile_layer, 2); });
    addListenerById("tile-layer-solo", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SET_LAYER_FLAG, g_ui.active_tile_layer, 3); });
    addListenerById("tile-layer-remove", Rml::EventId::Click, [](Rml::Event&) { pushCommand(REMOVE_LAYER, g_ui.active_tile_layer); });
    addListenerById("tile-palette-apply", Rml::EventId::Click, [] (Rml::Event&) {
        auto* input = inputById("inp-palette-tile");
        if (input) {
            g_ui.palette_tile = std::max(0, std::atoi(input->GetValue().c_str()));
            pushCommand(SELECT_PALETTE_TILE, g_ui.palette_tile);
        }
    });
    addListenerById("atlas-palette", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* container = byId("atlas-palette");
        while (current != nullptr && current != container) {
            const Rml::String& id = current->GetId();
            if (id.rfind("palette-tile-", 0) == 0) {
                const int tile = std::atoi(id.c_str() + 13);
                if (tile > 0) {
                    g_ui.palette_tile = tile;
                    setInputValue("inp-palette-tile", formatNumber(tile, 0));
                    syncAtlasPaletteToDocument();
                    pushCommand(SELECT_PALETTE_TILE, tile);
                }
                return;
            }
            current = current->GetParentNode();
        }
    });
    addListenerById("auto-set-strip", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* container = byId("auto-set-strip");
        while (current != nullptr && current != container) {
            const Rml::String& id = current->GetId();
            if (id.rfind("auto-set-btn-", 0) == 0) {
                const int idx = std::atoi(id.c_str() + 13);
                if (idx >= 0 && static_cast<size_t>(idx) < g_ui.auto_set_names.size()) {
                    pushCommand(SET_AUTO_TILE_SET, idx, 0, 0, 0, 0, 0, 0, 0, 0, g_ui.auto_set_names[idx].c_str());
                }
                return;
            }
            current = current->GetParentNode();
        }
    });
    addListenerById("tile-auto-apply", Rml::EventId::Click, [] (Rml::Event&) {
        auto* mask = inputById("inp-auto-mask");
        auto* tile = inputById("inp-auto-tile");
        if (mask && tile) {
            g_ui.auto_mask = std::clamp(std::atoi(mask->GetValue().c_str()), 0, 15);
            pushCommand(SET_AUTO_TILE_SLOT, g_ui.auto_mask, 0, 0, 0, 0, 0, 0, 0, 0, tile->GetValue().c_str());
        }
    });
    addListenerById("tile-auto-use-selected", Rml::EventId::Click, [](Rml::Event&) {
        const std::string tile_str = std::to_string(g_ui.palette_tile);
        setInputValue("inp-auto-tile", tile_str);
        pushCommand(SET_AUTO_TILE_SLOT, g_ui.auto_mask, 0, 0, 0, 0, 0, 0, 0, 0, tile_str.c_str());
    });
    addListenerById("tile-auto-clear", Rml::EventId::Click, [](Rml::Event&) {
        setInputValue("inp-auto-tile", "0");
        pushCommand(SET_AUTO_TILE_SLOT, g_ui.auto_mask, 0, 0, 0, 0, 0, 0, 0, 0, "0");
    });
    addListenerById("auto-mask-grid", Rml::EventId::Click, [](Rml::Event& event) {
        Rml::Element* current = event.GetTargetElement();
        Rml::Element* container = byId("auto-mask-grid");
        while (current != nullptr && current != container) {
            const Rml::String& id = current->GetId();
            if (id.rfind("auto-mask-", 0) == 0) {
                const int mask = std::clamp(std::atoi(id.c_str() + 10), 0, 15);
                g_ui.auto_mask = mask;
                setInputValue("inp-auto-mask", formatNumber(mask, 0));
                setInputValue("inp-auto-tile", formatNumber(g_ui.auto_slots[mask], 0));
                syncAutoTileUiToDocument();
                g_ui.dirty = true;
                return;
            }
            current = current->GetParentNode();
        }
    });
    for (const auto& entry : std::initializer_list<std::pair<const char*, int>>{
             {"inp-slice-width", 0}, {"inp-slice-height", 1}, {"inp-slice-margin", 2}, {"inp-slice-spacing", 3},
         }) {
        const char* id = entry.first;
        const int field = entry.second;
        addTextCommitListeners(id, [id, field]() {
            auto* input = inputById(id);
            if (input) pushCommand(SET_TILESET_FIELD, field, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        });
    }
    addListenerById("btn-duplicate-node", Rml::EventId::Click, [](Rml::Event&) { pushCommand(DUPLICATE_NODE); });
    addListenerById("btn-delete-node", Rml::EventId::Click, [](Rml::Event&) { pushCommand(REMOVE_NODE); });
    addListenerById("btn-apply", Rml::EventId::Click, [](Rml::Event&) { queueTransformFromFields(); });
    addListenerById("btn-reset", Rml::EventId::Click, [](Rml::Event&) { pushCommand(RESET_TRANSFORM); });
    addListenerById("btn-save", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SAVE); });
    addListenerById("btn-play", Rml::EventId::Click, [](Rml::Event&) { pushCommand(TOGGLE_PLAY); });
    addListenerById("btn-play-here", Rml::EventId::Click, [](Rml::Event&) { pushCommand(PLAY_HERE); });
    addListenerById("btn-play-pause", Rml::EventId::Click, [](Rml::Event&) { pushCommand(PLAY_PAUSE); });
    addListenerById("btn-play-step", Rml::EventId::Click, [](Rml::Event&) { pushCommand(PLAY_STEP); });
    addListenerById("btn-play-slow", Rml::EventId::Click, [](Rml::Event&) { pushCommand(PLAY_SLOW); });
    addListenerById("btn-play-restart", Rml::EventId::Click, [](Rml::Event&) { pushCommand(PLAY_RESTART); });
    addListenerById("btn-undo", Rml::EventId::Click, [](Rml::Event&) { pushCommand(UNDO); });
    addListenerById("btn-redo", Rml::EventId::Click, [](Rml::Event&) { pushCommand(REDO); });
    addListenerById("btn-new-scene", Rml::EventId::Click, [](Rml::Event&) { pushCommand(NEW_SCENE); });
    addListenerById("btn-save-all", Rml::EventId::Click, [](Rml::Event&) { pushCommand(SAVE_ALL); });
    addListenerById("btn-connect-folder", Rml::EventId::Click, [](Rml::Event&) { pushCommand(CONNECT_FOLDER); });
    addListenerById("btn-import-project", Rml::EventId::Click, [](Rml::Event&) { pushCommand(IMPORT_PROJECT); });
    addListenerById("btn-download-project", Rml::EventId::Click, [](Rml::Event&) { pushCommand(DOWNLOAD_PROJECT); });
    addListenerById("btn-script-reload", Rml::EventId::Click, [](Rml::Event&) { pushCommand(RELOAD_SCRIPT); });
    addListenerById("btn-new-script", Rml::EventId::Click, [](Rml::Event&) {
        auto* input = inputById("inp-new-script-name");
        if (input) pushCommand(NEW_SCRIPT, 0, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
    });
    addListenerById("btn-script-ide", Rml::EventId::Click, [](Rml::Event&) { pushCommand(OPEN_SCRIPT_IDE); });
    addListenerById("btn-script-copy-path", Rml::EventId::Click, [](Rml::Event&) { pushCommand(COPY_SCRIPT_PATH); });
    addListenerById("btn-generate-typings", Rml::EventId::Click, [](Rml::Event&) { pushCommand(GENERATE_TYPINGS); });
    addListenerById("btn-reset-view", Rml::EventId::Click, [](Rml::Event&) { pushCommand(RESET_CAMERA); });
    addListenerById("btn-add-camera", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_CAMERA); });
    addListenerById("btn-add-camera-2d", Rml::EventId::Click, [](Rml::Event&) { pushCommand(ADD_CAMERA_2D); });
    addListenerById("btn-fit-camera", Rml::EventId::Click, [](Rml::Event&) { pushCommand(FIT_CAMERA); });
    addListenerById("btn-use-camera", Rml::EventId::Click, [](Rml::Event&) { pushCommand(USE_CAMERA); });
    addListenerById("btn-model-apply", Rml::EventId::Click, [](Rml::Event&) { queueModelParamsFromFields(); });
    addListenerById("btn-model-override-tint", Rml::EventId::Click, [](Rml::Event&) { pushCommand(OVERRIDE_MODEL_TINT); });
    addListenerById("btn-model-hide", Rml::EventId::Click, [](Rml::Event&) { pushCommand(REMOVE_MODEL_GENERATED); });
    addListenerById("btn-model-clear-overrides", Rml::EventId::Click, [](Rml::Event&) { pushCommand(CLEAR_MODEL_OVERRIDES); });

    addTextCommitListeners("inp-name", []() {
        auto* input = inputById("inp-name");
        if (input) pushCommand(RENAME_NODE, 0, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
    });
    addTextCommitListeners("inp-script", []() {
        auto* input = inputById("inp-script");
        if (input) pushCommand(SET_SCRIPT, 0, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
    });
    for (const char* id : {"inp-x", "inp-y", "inp-z", "inp-yaw", "inp-sx", "inp-sy", "inp-sz"}) {
        addTextCommitListeners(id, []() { queueTransformFromFields(); });
    }
    for (const auto& entry : std::initializer_list<std::pair<const char*, int>>{
             {"inp-terrain-amplitude", 0},
             {"inp-terrain-frequency", 1},
             {"inp-terrain-base", 2},
             {"inp-terrain-seed", 3},
             {"inp-terrain-radius", 4},
             {"inp-terrain-chunk", 5},
             {"inp-terrain-edit-x", 6},
             {"inp-terrain-edit-z", 7},
             {"inp-terrain-edit-delta", 8},
         }) {
        const char* id = entry.first;
        const int field = entry.second;
        addTextCommitListeners(id, [id, field]() {
            auto* input = inputById(id);
            if (input) pushCommand(SET_TERRAIN_FIELD, field, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        });
    }
    for (const auto& entry : std::initializer_list<std::pair<const char*, int>>{
             {"inp-sdf-base-shape", 0},
             {"inp-sdf-base-size", 1},
             {"inp-sdf-base-secondary", 15},
             {"inp-sdf-base-x", 2},
             {"inp-sdf-base-y", 3},
             {"inp-sdf-base-z", 4},
             {"inp-sdf-operand-shape", 5},
             {"inp-sdf-operand-op", 6},
             {"inp-sdf-operand-size", 7},
             {"inp-sdf-operand-x", 8},
             {"inp-sdf-operand-y", 9},
             {"inp-sdf-operand-z", 10},
             {"inp-sdf-cell-size", 11},
             {"inp-sdf-radius", 12},
             {"inp-sdf-chunk-cells", 13},
             {"inp-sdf-sharp", 14},
             {"inp-sdf-operand-secondary", 16},
             {"inp-sdf-edit-active", 17},
             {"inp-sdf-edit-op", 18},
             {"inp-sdf-edit-shape", 19},
             {"inp-sdf-edit-size", 20},
             {"inp-sdf-edit-secondary", 21},
             {"inp-sdf-edit-x", 22},
             {"inp-sdf-edit-y", 23},
             {"inp-sdf-edit-z", 24},
         }) {
        const char* id = entry.first;
        const int field = entry.second;
        addTextCommitListeners(id, [id, field]() {
            auto* input = inputById(id);
            if (input) pushCommand(SET_SDF_FIELD, field, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        });
    }
    for (const auto& entry : std::initializer_list<std::pair<const char*, int>>{
             {"inp-voxel-shape", 0},
             {"inp-voxel-size", 1},
             {"inp-voxel-x", 2},
             {"inp-voxel-y", 3},
             {"inp-voxel-z", 4},
             {"inp-voxel-voxel-size", 5},
             {"inp-voxel-chunk-voxels", 6},
             {"inp-voxel-radius", 7},
             {"inp-voxel-greedy", 8},
             {"inp-voxel-edit-active", 9},
             {"inp-voxel-edit-x", 10},
             {"inp-voxel-edit-y", 11},
             {"inp-voxel-edit-z", 12},
             {"inp-voxel-edit-solid", 13},
             {"inp-voxel-edit-material", 14},
         }) {
        const char* id = entry.first;
        const int field = entry.second;
        addTextCommitListeners(id, [id, field]() {
            auto* input = inputById(id);
            if (input) pushCommand(SET_VOXEL_FIELD, field, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        });
    }
    for (const auto& entry : std::initializer_list<std::pair<const char*, int>>{
             {"inp-tilemap-dual-grid", 0},
             {"inp-tilemap-tile-size", 1},
             {"inp-tilemap-atlas-cols", 2},
             {"inp-tilemap-atlas-rows", 3},
         }) {
        const char* id = entry.first;
        const int field = entry.second;
        addTextCommitListeners(id, [id, field]() {
            auto* input = inputById(id);
            if (input) pushCommand(SET_TILEMAP_FIELD, field, 0, 0, 0, 0, 0, 0, 0, 0, input->GetValue().c_str());
        });
    }
    addListenerById("inp-visible", Rml::EventId::Change, [](Rml::Event& event) {
        if (g_ui.syncing) return;
        const bool checked = event.GetParameter<bool>("checked", false);
        pushCommand(SET_VISIBLE, 0, checked ? 1 : 0);
    });

    addListenerById("inp-opacity", Rml::EventId::Change, [](Rml::Event& event) {
        if (g_ui.syncing) return;
        const Rml::String value = event.GetParameter<Rml::String>("value", Rml::String());
        const double parsed = std::strtod(value.c_str(), nullptr);
        pushCommand(SET_REFERENCE_OPACITY, 0, 0, std::clamp(parsed / 100.0, 0.0, 1.0));
    });
    addListenerById("ref-show", Rml::EventId::Change, [](Rml::Event& event) {
        if (g_ui.syncing) return;
        const bool checked = event.GetParameter<bool>("checked", false);
        pushCommand(SET_REFERENCE_VISIBLE, 0, checked ? 1 : 0);
    });
    addListenerById("btn-reference-choose", Rml::EventId::Click, [](Rml::Event&) { pushCommand(CHOOSE_REFERENCE); });
    addListenerById("btn-reference-clear", Rml::EventId::Click, [](Rml::Event&) { pushCommand(CLEAR_REFERENCE); });
}

bool initializeGui(int width, int height, const char* font_path, const unsigned char* font_data, int font_length) {
    if (g_ui.initialized) return false;
    g_ui.width = std::max(width, 1);
    g_ui.height = std::max(height, 1);

#ifdef __EMSCRIPTEN__
    emscripten_set_canvas_element_size("#canvas", g_ui.width, g_ui.height);
    EmscriptenWebGLContextAttributes attributes;
    emscripten_webgl_init_context_attributes(&attributes);
    attributes.majorVersion = 2;
    attributes.minorVersion = 0;
    attributes.alpha = false;
    attributes.depth = true;
    attributes.stencil = true;
    attributes.antialias = true;
    attributes.premultipliedAlpha = false;
    attributes.failIfMajorPerformanceCaveat = false;
    g_ui.webgl_context = emscripten_webgl_create_context("#canvas", &attributes);
    if (!g_ui.webgl_context) {
        std::fprintf(stderr, "[editor-ui] could not create/attach WebGL2 context\n");
        return false;
    }
    emscripten_webgl_make_context_current(g_ui.webgl_context);
#endif

#ifdef LOOMIS_UI_HEADLESS
    g_ui.system_interface = std::make_unique<LoomisSystemInterface>();
    g_ui.render_interface = std::make_unique<NoopRenderInterface>();
    Rml::SetSystemInterface(g_ui.system_interface.get());
    Rml::SetRenderInterface(g_ui.render_interface.get());
    if (!Rml::Initialise()) return false;
#else
    Rml::String gl_message;
    if (!RmlGL3::Initialize(&gl_message)) {
        std::fprintf(stderr, "[editor-ui] GL init failed: %s\n", gl_message.c_str());
        return false;
    }
    g_ui.system_interface = std::make_unique<LoomisSystemInterface>();
    g_ui.render_interface = std::make_unique<LoomisRenderInterface>();
    if (!*g_ui.render_interface) {
        std::fprintf(stderr, "[editor-ui] GL3 render interface failed\n");
        return false;
    }
#ifndef LOOMIS_UI_HEADLESS
    g_ui.render_interface->SetViewport(g_ui.width, g_ui.height);
#endif
    Rml::SetSystemInterface(g_ui.system_interface.get());
    Rml::SetRenderInterface(g_ui.render_interface.get());
    if (!Rml::Initialise()) return false;
#endif

    bool font_loaded = false;
    if (font_data && font_length > 0) {
        // FreeType keeps a raw pointer to in-memory font bytes for lazy glyph/kerning reads,
        // so retain a copy for the lifetime of the UI context.
        g_ui.font_buffer.assign(font_data, font_data + font_length);
        Rml::Span<const Rml::byte> span(g_ui.font_buffer.data(), g_ui.font_buffer.size());
        font_loaded = Rml::LoadFontFace(span, "LatoLatin", Rml::Style::FontStyle::Normal, Rml::Style::FontWeight::Normal);
    } else if (font_path && font_path[0]) {
        font_loaded = Rml::LoadFontFace(font_path);
    }
    if (!font_loaded) {
        std::fprintf(stderr, "[editor-ui] failed to load font\n");
        return false;
    }
    g_ui.text_input_handler = std::make_unique<LoomisTextInputHandler>();
    Rml::SetTextInputHandler(g_ui.text_input_handler.get());
    g_ui.context = Rml::CreateContext("main", Rml::Vector2i(g_ui.width, g_ui.height));
    if (!g_ui.context) return false;
    g_ui.context->SetDensityIndependentPixelRatio(g_ui.dp_ratio);
    // The editor redraws on demand; wheel scrolling must not leave an animation pending.
    g_ui.context->SetDefaultScrollBehavior(Rml::ScrollBehavior::Instant, 1.0f);
    g_ui.document = g_ui.context->LoadDocumentFromMemory(kDocumentRml, "loomis-editor.rml");
    if (!g_ui.document) return false;
    g_ui.document->Show();
    bindListeners();
    applyModelToUi();
    g_ui.initialized = true;
    g_ui.dirty = true;
    return true;
}

} // namespace

extern "C" {

int loomis_ui_init_memory(int width, int height, const unsigned char* font_data, int font_length) {
    return initializeGui(width, height, nullptr, font_data, font_length) ? 1 : 0;
}

int loomis_ui_init(int width, int height, const char* font_path, int font_path_length) {
    std::string path = font_path && font_path_length > 0 ? std::string(font_path, static_cast<size_t>(font_path_length)) : std::string();
    return initializeGui(width, height, path.c_str(), nullptr, 0) ? 1 : 0;
}

void loomis_ui_shutdown() {
    if (!g_ui.initialized) return;
    releaseTrackedAtlasTextures();
    g_ui.document = nullptr;
    g_ui.context = nullptr;
    Rml::Shutdown();
    g_ui.listeners.clear();
    g_ui.text_input_handler.reset();
    g_ui.render_interface.reset();
    g_ui.system_interface.reset();
    g_ui.font_buffer.clear();
#ifndef LOOMIS_UI_HEADLESS
    RmlGL3::Shutdown();
#endif
#ifdef __EMSCRIPTEN__
    if (g_ui.webgl_context) {
        emscripten_webgl_destroy_context(g_ui.webgl_context);
        g_ui.webgl_context = 0;
    }
#endif
    g_ui.initialized = false;
    g_ui.dirty = false;
}

void loomis_ui_set_dp_ratio(float ratio) {
    if (!(ratio > 0.0f)) ratio = 1.0f;
    g_ui.dp_ratio = std::clamp(ratio, 0.5f, 4.0f);
    if (g_ui.initialized && g_ui.context) {
        g_ui.context->SetDensityIndependentPixelRatio(g_ui.dp_ratio);
        g_ui.dirty = true;
    }
}

void loomis_ui_set_native_window(void* window) {
    g_ui.native_window = window;
}

void loomis_ui_resize(int width, int height) {
    g_ui.width = std::max(width, 1);
    g_ui.height = std::max(height, 1);
    if (!g_ui.initialized) return;
#ifdef __EMSCRIPTEN__
    emscripten_set_canvas_element_size("#canvas", g_ui.width, g_ui.height);
#endif
    if (g_ui.context) g_ui.context->SetDimensions(Rml::Vector2i(g_ui.width, g_ui.height));
#ifndef LOOMIS_UI_HEADLESS
    if (g_ui.render_interface) g_ui.render_interface->SetViewport(g_ui.width, g_ui.height);
#endif
    g_ui.dirty = true;
}

int loomis_ui_is_dirty() { return g_ui.dirty ? 1 : 0; }

void loomis_ui_invalidate() { g_ui.dirty = true; }

int loomis_ui_frame() {
    if (!g_ui.initialized || !g_ui.context || !g_ui.render_interface) return 0;
    if (!g_ui.dirty) return 0;
    g_ui.context->Update();
#ifndef LOOMIS_UI_HEADLESS
    g_ui.render_interface->BeginFrame();
#endif
    g_ui.context->Render();
#ifndef LOOMIS_UI_HEADLESS
    g_ui.render_interface->EndFrame();
#endif
    g_ui.dirty = false;
    g_ui.frame_count += 1;
    return 1;
}

void loomis_ui_pointer_move(double x, double y) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    g_ui.dirty = true;
}

void loomis_ui_pointer_down(double x, double y, int button) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    g_ui.context->ProcessMouseButtonDown(std::clamp(button, 0, 2), 0);
    g_ui.dirty = true;
}

void loomis_ui_pointer_up(double x, double y, int button) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    g_ui.context->ProcessMouseButtonUp(std::clamp(button, 0, 2), 0);
    g_ui.dirty = true;
}

void loomis_ui_pointer_leave() {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseLeave();
    g_ui.dirty = true;
}

int loomis_ui_touch_scroll_begin(double x, double y) {
    g_touch_scroll_element = scrollableElementAt(x, y);
    if (!g_touch_scroll_element) return 0;
    g_touch_scroll_position = Rml::Vector2f(static_cast<float>(x), static_cast<float>(y));
    Rml::TouchList touches;
    touches.push_back({ 1, g_touch_scroll_position });
    g_ui.context->ProcessTouchStart(touches, 0);
    g_ui.dirty = true;
    return 1;
}

void loomis_ui_touch_scroll_by(double delta_y) {
    if (!g_touch_scroll_element) return;
    g_touch_scroll_position.y += static_cast<float>(delta_y);
    Rml::TouchList touches;
    touches.push_back({ 1, g_touch_scroll_position });
    g_ui.context->ProcessTouchMove(touches, 0);
    g_ui.dirty = true;
}

void loomis_ui_touch_scroll_end() {
    if (g_ui.context && g_touch_scroll_element) {
        Rml::TouchList touches;
        touches.push_back({ 1, g_touch_scroll_position });
        g_ui.context->ProcessTouchEnd(touches, 0);
        g_ui.dirty = true;
    }
    g_touch_scroll_element = nullptr;
}

void loomis_ui_wheel(double dx, double dy) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseWheel(Rml::Vector2f(static_cast<float>(dx), static_cast<float>(dy)), 0);
    g_ui.dirty = true;
}

void loomis_ui_key_down(int key, int modifiers) {
    if (!g_ui.context) return;
    static const Rml::Input::KeyIdentifier key_map[] = {
        Rml::Input::KI_UNKNOWN,
        Rml::Input::KI_BACK,
        Rml::Input::KI_TAB,
        Rml::Input::KI_RETURN,
        Rml::Input::KI_ESCAPE,
        Rml::Input::KI_LEFT,
        Rml::Input::KI_RIGHT,
        Rml::Input::KI_UP,
        Rml::Input::KI_DOWN,
        Rml::Input::KI_HOME,
        Rml::Input::KI_END,
        Rml::Input::KI_DELETE,
    };
    int mapped = Rml::Input::KI_UNKNOWN;
    if (key >= 1 && key <= 11) mapped = key_map[key];
    else if (key >= 32 && key < 58) mapped = Rml::Input::KI_A + (key - 32);
    g_ui.context->ProcessKeyDown(static_cast<Rml::Input::KeyIdentifier>(mapped), modifiers);
    if (mapped == Rml::Input::KI_RETURN) g_ui.context->ProcessTextInput('\n');
    g_ui.dirty = true;
}

void loomis_ui_key_up(int key, int modifiers) {
    if (!g_ui.context) return;
    int mapped = Rml::Input::KI_UNKNOWN;
    if (key == 1) mapped = Rml::Input::KI_BACK;
    else if (key == 2) mapped = Rml::Input::KI_TAB;
    else if (key == 3) mapped = Rml::Input::KI_RETURN;
    else if (key == 4) mapped = Rml::Input::KI_ESCAPE;
    else if (key == 5) mapped = Rml::Input::KI_LEFT;
    else if (key == 6) mapped = Rml::Input::KI_RIGHT;
    else if (key == 7) mapped = Rml::Input::KI_UP;
    else if (key == 8) mapped = Rml::Input::KI_DOWN;
    else if (key == 9) mapped = Rml::Input::KI_HOME;
    else if (key == 10) mapped = Rml::Input::KI_END;
    else if (key == 11) mapped = Rml::Input::KI_DELETE;
    else if (key >= 32 && key < 58) mapped = Rml::Input::KI_A + (key - 32);
    g_ui.context->ProcessKeyUp(static_cast<Rml::Input::KeyIdentifier>(mapped), modifiers);
    g_ui.dirty = true;
}

void loomis_ui_text_input_codepoint(unsigned int codepoint) {
    if (!g_ui.context || codepoint == 0) return;
    g_ui.context->ProcessTextInput(static_cast<Rml::Character>(codepoint));
    g_ui.dirty = true;
}

void loomis_ui_set_coarse_pointer(int) {}

int loomis_ui_copy_clipboard(const char* text, int length) {
    if (!g_ui.initialized || !g_ui.system_interface) return 0;
    g_ui.system_interface->SetClipboardText(Rml::String(text && length > 0 ? text : "", text && length > 0 ? static_cast<size_t>(length) : 0));
    return 1;
}

int loomis_ui_get_clipboard(char* out, int capacity) {
    if (!g_ui.initialized || !g_ui.system_interface || !out || capacity <= 0) return 0;
    Rml::String text;
    g_ui.system_interface->GetClipboardText(text);
    const int length = std::min(static_cast<int>(text.size()), capacity);
    if (length > 0) std::memcpy(out, text.data(), static_cast<size_t>(length));
    return length;
}

int loomis_ui_text_input_active() {
    return g_ui.text_input_handler && g_ui.text_input_handler->activeContext() ? 1 : 0;
}

int loomis_ui_text_input_value_copy(char* out, int capacity) {
    if (!out || capacity <= 0 || !g_ui.context) return 0;
    Rml::Element* focus = g_ui.context->GetFocusElement();
    auto* input = dynamic_cast<Rml::ElementFormControlInput*>(focus);
    if (!input) return 0;
    const Rml::String value = input->GetValue();
    const int length = std::min(static_cast<int>(value.size()), capacity);
    if (length > 0) std::memcpy(out, value.data(), static_cast<size_t>(length));
    return length;
}

int loomis_ui_text_input_rect(int* out_x, int* out_y, int* out_width, int* out_height) {
    if (out_x) *out_x = 0;
    if (out_y) *out_y = 0;
    if (out_width) *out_width = 0;
    if (out_height) *out_height = 0;
    if (!g_ui.text_input_handler) return 0;
    Rml::TextInputContext* input = g_ui.text_input_handler->activeContext();
    if (!input) return 0;
    Rml::Rectanglef rect;
    if (!input->GetBoundingBox(rect)) return 0;
    const int x = static_cast<int>(std::lround(rect.Left()));
    const int y = static_cast<int>(std::lround(rect.Top()));
    const int w = static_cast<int>(std::lround(rect.Width()));
    const int h = static_cast<int>(std::lround(rect.Height()));
    if (w <= 0 || h <= 0) return 0;
    if (out_x) *out_x = x;
    if (out_y) *out_y = y;
    if (out_width) *out_width = w;
    if (out_height) *out_height = h;
    return 1;
}

void loomis_ui_ime_begin() {
    if (g_ui.text_input_handler) g_ui.text_input_handler->beginComposition();
    g_ui.dirty = true;
}

void loomis_ui_ime_update(const char* data, int length) {
    if (g_ui.text_input_handler) g_ui.text_input_handler->updateComposition(data, length);
    g_ui.dirty = true;
}

void loomis_ui_ime_commit(const char* data, int length) {
    if (g_ui.text_input_handler) g_ui.text_input_handler->commitComposition(data, length);
    g_ui.dirty = true;
}

void loomis_ui_ime_cancel() {
    if (g_ui.text_input_handler) g_ui.text_input_handler->cancelComposition();
    g_ui.dirty = true;
}

void loomis_ui_text_editing_utf8(const char* data, int length, int cursor_start, int cursor_length) {
    if (g_ui.text_input_handler) g_ui.text_input_handler->handleSdlEdit(data, length, cursor_start, cursor_length);
    g_ui.dirty = true;
}

void loomis_ui_set_header(
    const char* project, int project_length,
    const char* scene, int scene_length,
    int playing, int dirty, int can_undo, int can_redo) {
    g_ui.project.assign(project ? project : "", project ? static_cast<size_t>(project_length) : 0);
    g_ui.scene.assign(scene ? scene : "", scene ? static_cast<size_t>(scene_length) : 0);
    g_ui.playing = playing != 0;
    g_ui.document_dirty = dirty != 0;
    g_ui.can_undo = can_undo != 0;
    g_ui.can_redo = can_redo != 0;
    applyModelToUi();
}

void loomis_ui_set_play_state(int playing, int paused, float speed) {
    g_ui.playing = playing != 0;
    g_ui.paused = paused != 0;
    g_ui.speed = speed;
    applyModelToUi();
}

void loomis_ui_set_status(const char* text, int length) {
    g_ui.status.assign(text ? text : "", text ? static_cast<size_t>(length) : 0);
    if (Rml::Element* element = byId("status-message")) element->SetInnerRML(escapeRml(g_ui.status));
    if (Rml::Element* element = byId("log-line")) element->SetInnerRML(escapeRml(g_ui.status));
    g_ui.dirty = true;
}

void loomis_ui_set_layout(int tool, int gizmo, int panel, int mobile_panel, int drawer_open, int mobile) {
    g_ui.tool = tool;
    g_ui.gizmo = gizmo;
    g_ui.panel = panel;
    g_ui.mobile_panel = mobile_panel;
    g_ui.drawer_open = drawer_open != 0;
    g_ui.mobile = mobile != 0;
    applyModelToUi();
}

void loomis_ui_set_panel_layout(float left_width, float right_width, int side_dock) {
    g_ui.left_panel_width = std::max(left_width, 100.0f);
    g_ui.right_panel_width = std::max(right_width, 100.0f);
    g_ui.side_dock = side_dock == 1 ? 1 : 0;
    if (g_ui.initialized) applyPanelLayout();
    g_ui.dirty = true;
}

void loomis_ui_clear_nodes() {
    g_ui.nodes.clear();
}

void loomis_ui_add_node(const char* name, int name_length, int kind, int depth, int selected) {
    NodeRow row;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.kind = kind;
    row.depth = depth;
    row.selected = selected != 0;
    g_ui.nodes.push_back(std::move(row));
}

void loomis_ui_commit_nodes() {
    syncNodesToDocument();
}

void loomis_ui_clear_definitions() {
    g_ui.definitions.clear();
}

void loomis_ui_add_definition(const char* name, int name_length, const char* summary, int summary_length) {
    DefinitionRow row;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.summary.assign(summary ? summary : "", summary ? static_cast<size_t>(summary_length) : 0);
    g_ui.definitions.push_back(std::move(row));
}

void loomis_ui_commit_definitions() {
    syncDefinitionsToDocument();
}

void loomis_ui_set_model(
    int has_model,
    const char* name, int name_length,
    double width, double height, double depth,
    const char* info, int info_length,
    const char* overrides, int overrides_length) {
    (void)width;
    (void)height;
    (void)depth;
    g_ui.has_model = has_model != 0;
    g_ui.model_name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    g_ui.model_info.assign(info ? info : "", info ? static_cast<size_t>(info_length) : 0);
    g_ui.model_overrides.assign(overrides ? overrides : "", overrides ? static_cast<size_t>(overrides_length) : 0);
}

void loomis_ui_clear_model_params() {
    g_ui.model_params.clear();
}

void loomis_ui_add_model_param(const char* name, int name_length, int kind, const char* value, int value_length) {
    ModelParamRow row;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.value.assign(value ? value : "", value ? static_cast<size_t>(value_length) : 0);
    row.kind = kind;
    if (row.name == "width") row.input_id = "inp-mw";
    else if (row.name == "height") row.input_id = "inp-mh";
    else if (row.name == "depth") row.input_id = "inp-md";
    else row.input_id = "inp-mp-" + std::to_string(g_ui.model_params.size());
    g_ui.model_params.push_back(std::move(row));
}

void loomis_ui_commit_model_params() {
    syncModelParamsToDocument();
}

void loomis_ui_clear_authoring_components() {
    g_ui.available_components.clear();
    g_ui.authoring_components.clear();
}

void loomis_ui_add_available_component(int schema_index, const char* name, int name_length, const char* label, int label_length, const char* category, int category_length) {
    AvailableComponentRow row;
    row.schema_index = schema_index;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.label.assign(label ? label : "", label ? static_cast<size_t>(label_length) : 0);
    row.category.assign(category ? category : "", category ? static_cast<size_t>(category_length) : 0);
    g_ui.available_components.push_back(std::move(row));
}

void loomis_ui_add_authoring_component(int schema_index, const char* name, int name_length, const char* label, int label_length, int removable, const char* reason, int reason_length) {
    AuthoringComponentRow row;
    row.schema_index = schema_index;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.label.assign(label ? label : "", label ? static_cast<size_t>(label_length) : 0);
    row.removable = removable != 0;
    row.reason.assign(reason ? reason : "", reason ? static_cast<size_t>(reason_length) : 0);
    g_ui.authoring_components.push_back(std::move(row));
}

void loomis_ui_add_authoring_field(int component_index, int field_index, int kind, const char* label, int label_length, const char* value, int value_length, int overridden, int can_reset, int reset_clears) {
    for (AuthoringComponentRow& component : g_ui.authoring_components) {
        if (component.schema_index != component_index) continue;
        AuthoringFieldRow row;
        row.component_index = component_index;
        row.field_index = field_index;
        row.kind = kind;
        row.label.assign(label ? label : "", label ? static_cast<size_t>(label_length) : 0);
        row.value.assign(value ? value : "", value ? static_cast<size_t>(value_length) : 0);
        row.overridden = overridden != 0;
        row.can_reset = can_reset != 0;
        row.reset_clears = reset_clears != 0;
        component.fields.push_back(std::move(row));
        return;
    }
}

void loomis_ui_commit_authoring_components(int has_selection) {
    const bool selection_changed = g_ui.has_authoring_components != (has_selection != 0);
    g_ui.has_authoring_components = has_selection != 0;
    if (selection_changed) g_ui.component_filter.clear();
    syncAuthoringComponentsToDocument();
}

void loomis_ui_clear_scenes() {
    g_ui.scenes.clear();
}

void loomis_ui_add_scene(const char* path, int path_length, const char* path_alias, int path_alias_length, int active, int dirty) {
    (void)path_alias;
    (void)path_alias_length;
    SceneRow row;
    row.path.assign(path ? path : "", path ? static_cast<size_t>(path_length) : 0);
    row.active = active != 0;
    row.dirty = dirty != 0;
    g_ui.scenes.push_back(std::move(row));
}

void loomis_ui_commit_scenes() {
    syncScenesToDocument();
}

void loomis_ui_clear_scripts() {
    g_ui.scripts.clear();
}

void loomis_ui_add_script(const char* name, int name_length, const char* path, int path_length, int ok, int selected) {
    ScriptRow row;
    row.name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    row.path.assign(path ? path : "", path ? static_cast<size_t>(path_length) : 0);
    row.ok = ok != 0;
    row.selected = selected != 0;
    g_ui.scripts.push_back(std::move(row));
}

void loomis_ui_commit_scripts() {
    syncScriptsToDocument();
}

void loomis_ui_set_script_details(
    const char* name, int name_length,
    const char* path, int path_length,
    int ok,
    const char* source, int source_length,
    const char* diagnostic, int diagnostic_length,
    const char* typing_status, int typing_status_length) {
    g_ui.script_name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    g_ui.script_path.assign(path ? path : "", path ? static_cast<size_t>(path_length) : 0);
    g_ui.script_ok = ok != 0;
    g_ui.script_source.assign(source ? source : "", source ? static_cast<size_t>(source_length) : 0);
    g_ui.script_diagnostic.assign(diagnostic ? diagnostic : "", diagnostic ? static_cast<size_t>(diagnostic_length) : 0);
    g_ui.typing_status.assign(typing_status ? typing_status : "", typing_status ? static_cast<size_t>(typing_status_length) : 0);
    applyModelToUi();
}

void loomis_ui_set_terrain(int visible, double amplitude, double frequency, double base_height, double seed, double view_radius, double chunk_size, double edit_x, double edit_z, double edit_delta) {
    g_ui.has_terrain = visible != 0;
    g_ui.terrain_amplitude = amplitude;
    g_ui.terrain_frequency = frequency;
    g_ui.terrain_base_height = base_height;
    g_ui.terrain_seed = seed;
    g_ui.terrain_view_radius = view_radius;
    g_ui.terrain_chunk_size = chunk_size;
    g_ui.terrain_edit_x = edit_x;
    g_ui.terrain_edit_z = edit_z;
    g_ui.terrain_edit_delta = edit_delta;
}

void loomis_ui_set_sdf(
    int visible,
    double base_shape, double base_size, double base_x, double base_y, double base_z,
    double operand_shape, double operand_op, double operand_size,
    double operand_x, double operand_y, double operand_z,
    double cell_size, double view_radius, double chunk_cells, double sharp_edges,
    double base_secondary, double operand_secondary,
    double edit_active, double edit_op, double edit_shape, double edit_size,
    double edit_secondary, double edit_x, double edit_y, double edit_z) {
    g_ui.has_sdf = visible != 0;
    g_ui.sdf_base_shape = base_shape;
    g_ui.sdf_base_size = base_size;
    g_ui.sdf_base_secondary = base_secondary;
    g_ui.sdf_base_x = base_x;
    g_ui.sdf_base_y = base_y;
    g_ui.sdf_base_z = base_z;
    g_ui.sdf_operand_shape = operand_shape;
    g_ui.sdf_operand_op = operand_op;
    g_ui.sdf_operand_size = operand_size;
    g_ui.sdf_operand_secondary = operand_secondary;
    g_ui.sdf_operand_x = operand_x;
    g_ui.sdf_operand_y = operand_y;
    g_ui.sdf_operand_z = operand_z;
    g_ui.sdf_cell_size = cell_size;
    g_ui.sdf_view_radius = view_radius;
    g_ui.sdf_chunk_cells = chunk_cells;
    g_ui.sdf_sharp_edges = sharp_edges;
    g_ui.sdf_edit_active = edit_active;
    g_ui.sdf_edit_op = edit_op;
    g_ui.sdf_edit_shape = edit_shape;
    g_ui.sdf_edit_size = edit_size;
    g_ui.sdf_edit_secondary = edit_secondary;
    g_ui.sdf_edit_x = edit_x;
    g_ui.sdf_edit_y = edit_y;
    g_ui.sdf_edit_z = edit_z;
}

void loomis_ui_set_voxel(
    int visible, double shape, double size, double cx, double cy, double cz,
    double voxel_size, double view_radius, double chunk_voxels, double greedy,
    double edit_active, double edit_x, double edit_y, double edit_z, double edit_solid, double edit_material) {
    g_ui.has_voxel = visible != 0;
    g_ui.voxel_shape = shape;
    g_ui.voxel_size = size;
    g_ui.voxel_center_x = cx;
    g_ui.voxel_center_y = cy;
    g_ui.voxel_center_z = cz;
    g_ui.voxel_voxel_size = voxel_size;
    g_ui.voxel_view_radius = view_radius;
    g_ui.voxel_chunk_voxels = chunk_voxels;
    g_ui.voxel_greedy = greedy;
    g_ui.voxel_edit_active = edit_active;
    g_ui.voxel_edit_x = edit_x;
    g_ui.voxel_edit_y = edit_y;
    g_ui.voxel_edit_z = edit_z;
    g_ui.voxel_edit_solid = edit_solid;
    g_ui.voxel_edit_material = edit_material;
}

void loomis_ui_set_tilemap(int visible, double dual_grid, double tile_size, double atlas_cols, double atlas_rows) {
    g_ui.has_tilemap = visible != 0;
    g_ui.tilemap_dual_grid = dual_grid;
    g_ui.tilemap_tile_size = tile_size;
    g_ui.tilemap_atlas_cols = atlas_cols;
    g_ui.tilemap_atlas_rows = atlas_rows;
}

void loomis_ui_set_tile_authoring(int active_layer, int layer_count, int palette_tile, const char* details, int details_len) {
    g_ui.active_tile_layer = std::max(active_layer, 0);
    g_ui.tile_layer_count = std::max(layer_count, 0);
    g_ui.palette_tile = std::max(palette_tile, 0);
    g_ui.tile_authoring_info.assign(details ? details : "", details ? static_cast<size_t>(std::max(details_len, 0)) : 0);
}

void loomis_ui_set_tileset_slice(double tile_width, double tile_height, double margin, double spacing) {
    g_ui.slice_tile_width = tile_width;
    g_ui.slice_tile_height = tile_height;
    g_ui.slice_margin = margin;
    g_ui.slice_spacing = spacing;
}

void loomis_ui_set_atlas_image(
    const unsigned char* rgba,
    int width,
    int height,
    int tile_width,
    int tile_height,
    int margin,
    int spacing,
    int tile_count,
    const char* key,
    int key_len) {
    const std::string next_key(key ? key : "", key ? static_cast<size_t>(std::max(key_len, 0)) : 0);
    if (!rgba || width <= 0 || height <= 0 || tile_width <= 0 || tile_height <= 0 || tile_count <= 0) {
        if (!g_ui.atlas_rgba.empty() || !g_ui.atlas_key.empty()) {
            releaseTrackedAtlasTextures();
            g_ui.atlas_rgba.clear();
            g_ui.atlas_key.clear();
            g_ui.atlas_width = 0;
            g_ui.atlas_height = 0;
            g_ui.atlas_tile_width = 0;
            g_ui.atlas_tile_height = 0;
            g_ui.atlas_margin = 0;
            g_ui.atlas_spacing = 0;
            g_ui.atlas_tile_count = 0;
            g_ui.atlas_generation += 1;
        }
        return;
    }
    if (next_key == g_ui.atlas_key && !g_ui.atlas_rgba.empty()) return;
    releaseTrackedAtlasTextures();
    const size_t byte_count = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    g_ui.atlas_rgba.assign(rgba, rgba + byte_count);
    g_ui.atlas_key = next_key;
    g_ui.atlas_width = width;
    g_ui.atlas_height = height;
    g_ui.atlas_tile_width = tile_width;
    g_ui.atlas_tile_height = tile_height;
    g_ui.atlas_margin = std::max(0, margin);
    g_ui.atlas_spacing = std::max(0, spacing);
    g_ui.atlas_tile_count = tile_count;
    g_ui.atlas_generation += 1;
}

void loomis_ui_set_auto_tile_state(
    const char* active_set_name,
    int active_set_len,
    const int* slots,
    int is_auto_layer,
    const char* set_names,
    int set_names_len,
    int set_count) {
    (void)set_count;
    g_ui.active_auto_set_name.assign(
        active_set_name ? active_set_name : "",
        active_set_name ? static_cast<size_t>(std::max(active_set_len, 0)) : 0);
    g_ui.active_layer_is_auto = is_auto_layer != 0;
    for (int i = 0; i < 16; ++i) g_ui.auto_slots[i] = slots ? std::max(0, slots[i]) : 0;
    g_ui.auto_set_names.clear();
    if (set_names && set_names_len > 0) {
        const std::string joined(set_names, static_cast<size_t>(set_names_len));
        size_t start = 0;
        while (start < joined.size()) {
            const size_t end = joined.find('\n', start);
            const size_t len = (end == std::string::npos ? joined.size() : end) - start;
            if (len > 0) g_ui.auto_set_names.push_back(joined.substr(start, len));
            if (end == std::string::npos) break;
            start = end + 1;
        }
    }
}

void loomis_ui_set_profiler(const char* text, int length) {
    g_profiler_text.assign(text ? text : "", text ? static_cast<size_t>(length) : 0);
    if (Rml::Element* element = byId("profiler-stats")) element->SetInnerRML(escapeRml(g_profiler_text));
}

void loomis_ui_set_selection(
    const char* name, int name_length,
    double x, double y, double z, double yaw,
    double sx, double sy, double sz,
    int visible,
    const char* script, int script_length) {
    g_ui.has_selection = name != nullptr && name_length > 0;
    g_ui.sel_name.assign(name ? name : "", name ? static_cast<size_t>(name_length) : 0);
    g_ui.sel_script.assign(script ? script : "", script ? static_cast<size_t>(script_length) : 0);
    g_ui.sel_x = x;
    g_ui.sel_y = y;
    g_ui.sel_z = z;
    g_ui.sel_yaw = yaw;
    g_ui.sel_sx = sx;
    g_ui.sel_sy = sy;
    g_ui.sel_sz = sz;
    g_ui.sel_visible = visible != 0;
    applyModelToUi();
}

void loomis_ui_set_reference(const char* path, int path_length, double opacity, int visible) {
    g_ui.ref_path.assign(path ? path : "", path ? static_cast<size_t>(path_length) : 0);
    g_ui.ref_opacity = opacity;
    g_ui.ref_visible = visible != 0;
    applyModelToUi();
}

void loomis_ui_viewport_rect(int* out_x, int* out_y, int* out_width, int* out_height) {
    if (out_x) *out_x = 0;
    if (out_y) *out_y = 0;
    if (out_width) *out_width = g_ui.width;
    if (out_height) *out_height = g_ui.height;
    if (!g_ui.context || !g_ui.document) return;
    g_ui.context->Update();
    Rml::Element* viewport = byId("viewport");
    if (!viewport) return;
    const Rml::Vector2f offset = viewport->GetAbsoluteOffset();
    const int x = static_cast<int>(std::lround(offset.x));
    const int y = static_cast<int>(std::lround(offset.y));
    const int w = static_cast<int>(std::lround(viewport->GetClientWidth()));
    const int h = static_cast<int>(std::lround(viewport->GetClientHeight()));
    if (w <= 0 || h <= 0) return;
    if (out_x) *out_x = x;
    if (out_y) *out_y = y;
    if (out_width) *out_width = w;
    if (out_height) *out_height = h;
}

int loomis_ui_poll_command() {
    if (g_ui.commands.empty()) return 0;
    g_ui.active_command = std::move(g_ui.commands.front());
    g_ui.commands.erase(g_ui.commands.begin());
    g_ui.dirty = true;
    return g_ui.active_command.kind;
}

int loomis_ui_command_index() { return g_ui.active_command.index; }
int loomis_ui_command_flag() { return g_ui.active_command.flag; }

double loomis_ui_command_value(int index) {
    if (index < 0 or index >= 8) return 0;
    return g_ui.active_command.values[index];
}

int loomis_ui_element_rect(const char* id, int id_length, int* out_x, int* out_y, int* out_width, int* out_height) {
    if (out_x) *out_x = 0;
    if (out_y) *out_y = 0;
    if (out_width) *out_width = 0;
    if (out_height) *out_height = 0;
    if (!id || id_length <= 0) return 0;
    std::string element_id(id, static_cast<size_t>(id_length));
    if (!g_ui.initialized || !g_ui.context || !g_ui.document) return 0;
    g_ui.context->Update();
    Rml::Element* element = byId(element_id.c_str());
    if (!element) return 0;
    const int w = static_cast<int>(std::lround(element->GetClientWidth()));
    const int h = static_cast<int>(std::lround(element->GetClientHeight()));
    if (w <= 0 || h <= 0) return 0;
    const Rml::Vector2f offset = element->GetAbsoluteOffset();
    if (out_x) *out_x = static_cast<int>(std::lround(offset.x));
    if (out_y) *out_y = static_cast<int>(std::lround(offset.y));
    if (out_width) *out_width = w;
    if (out_height) *out_height = h;
    return 1;
}

int loomis_ui_element_child_count(const char* id, int id_length) {
    if (!id || id_length <= 0 || !g_ui.initialized || !g_ui.document) return 0;
    std::string element_id(id, static_cast<size_t>(id_length));
    Rml::Element* element = byId(element_id.c_str());
    if (!element) return 0;
    return element->GetNumChildren();
}

int loomis_ui_scroll_element_into_view(const char* id, int id_length) {
    if (!id || id_length <= 0 || !g_ui.initialized || !g_ui.context || !g_ui.document) return 0;
    std::string element_id(id, static_cast<size_t>(id_length));
    g_ui.context->Update();
    Rml::Element* element = byId(element_id.c_str());
    if (!element) return 0;
    element->ScrollIntoView();
    g_ui.dirty = true;
    return 1;
}

int loomis_ui_command_text_copy(char* out, int capacity) {
    if (!out || capacity <= 0) return 0;
    const int length = std::min(static_cast<int>(g_ui.active_command.text.size()), capacity);
    if (length > 0) std::memcpy(out, g_ui.active_command.text.data(), static_cast<size_t>(length));
    return length;
}

} // extern "C"
