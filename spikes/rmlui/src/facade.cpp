// Loomis RmlUi retained-UI spike facade.
//
// This file keeps the policy of the editor shell in Loomis-owned state (selection, transforms,
// gizmo mode, reference overlay, panel/drawer visibility) and uses RmlUi only as a retained
// widget/document layer. The C ABI below is intentionally small and host-agnostic: both the
// SDL3/OpenGL native host and the WebGL2/wasm browser host call the same functions.

#include <RmlUi/Core.h>
#include <RmlUi/Core/Elements/ElementFormControlInput.h>
#include <RmlUi_Renderer_GL3.h>

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#include <emscripten/html5.h>
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace {

const char* kDocumentRml = R"RML(<rml>
<head>
<title>Loomis Editor Spike</title>
<style>
body {
  margin: 0;
  padding: 0;
  width: 100%;
  height: 100%;
  font-family: LatoLatin;
  font-size: 14px;
  color: #e6ebf2;
  background-color: #0b0f16;
}
#app {
  display: flex;
  flex-direction: column;
  width: 100%;
  height: 100%;
}
#topbar {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 0 0 44px;
  height: 44px;
  padding-left: 12px;
  padding-right: 12px;
  gap: 10px;
  background-color: #111827;
  border-bottom: 1px #263143;
  box-sizing: border-box;
  z-index: 20;
}
#btn-menu {
  display: none;
}
#top-title {
  font-size: 15px;
  font-weight: bold;
  color: #f0f5fb;
  flex: 1;
  white-space: nowrap;
}
#top-subtitle {
  font-size: 12px;
  color: #7f90a8;
  white-space: nowrap;
}
#top-actions {
  display: flex;
  flex-direction: row;
  gap: 6px;
  flex: none;
}
button {
  display: inline-block;
  min-height: 30px;
  padding: 5px 10px;
  border: 1px #30405a;
  border-radius: 4px;
  background-color: #182335;
  color: #dbe4f0;
  font-size: 13px;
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
}
.panel {
  display: flex;
  flex-direction: column;
  min-height: 0;
  background-color: #101724;
  box-sizing: border-box;
}
#scene-panel {
  width: 240px;
  flex: 0 0 240px;
  border-right: 1px #263143;
}
#side-panel {
  width: 340px;
  flex: 0 0 340px;
  border-left: 1px #263143;
}
.panel-head {
  flex: none;
  padding: 10px 12px 8px 12px;
  font-size: 11px;
  font-weight: bold;
  color: #8fa2bd;
  letter-spacing: 1px;
  border-bottom: 1px #1d293b;
  box-sizing: border-box;
}
.panel-body {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 10px;
  box-sizing: border-box;
}
.tree-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  height: 30px;
  gap: 8px;
  padding-right: 8px;
  margin-bottom: 2px;
  border-radius: 4px;
  cursor: pointer;
  box-sizing: border-box;
}
.tree-row:hover {
  background-color: #182335;
}
.tree-row.selected {
  background-color: #1d4f63;
}
.indent-0 { padding-left: 6px; }
.indent-1 { padding-left: 20px; }
.indent-2 { padding-left: 34px; }
.row-icon {
  width: 14px;
  height: 14px;
  border-radius: 3px;
  flex: none;
  background-color: #4b5f7d;
}
.row-icon.group { background-color: #5a7fa8; }
.row-icon.box { background-color: #4cb0c8; }
.row-icon.prop { background-color: #c9a34d; }
.row-icon.overlay { background-color: #8b7ad6; }
.row-name {
  flex: 1;
  font-size: 13px;
  white-space: nowrap;
  overflow: hidden;
}
.row-kind {
  font-size: 10px;
  color: #7586a0;
  white-space: nowrap;
}
.hint {
  margin-top: 10px;
  padding: 8px;
  border: 1px #1d293b;
  border-radius: 4px;
  background-color: #0d1420;
  color: #8496b0;
  font-size: 12px;
  line-height: 17px;
}
#viewport {
  position: relative;
  flex: 1;
  display: flex;
  flex-direction: column;
  min-width: 0;
  min-height: 0;
  background-color: #0a121c;
  overflow: hidden;
}
#viewport-hud {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8px;
  flex: none;
  padding: 10px 12px 0 12px;
  box-sizing: border-box;
}
.pill {
  display: inline-block;
  padding: 4px 9px;
  border: 1px #263143;
  border-radius: 10px;
  background-color: #0d1726b8;
  color: #c0cde0;
  font-size: 12px;
  white-space: nowrap;
}
.pill.accent {
  border-color: #2d6f83;
  color: #7ed7ec;
}
.pill.play {
  border-color: #2f8e61;
  color: #73dda8;
}
#viewport-content {
  flex: 1;
  display: flex;
  flex-direction: row;
  align-items: center;
  justify-content: center;
  min-height: 0;
  padding: 14px;
  box-sizing: border-box;
}
#mock-plan {
  position: relative;
  width: 100%;
  max-width: 640px;
  height: 100%;
  max-height: 400px;
  min-height: 230px;
  background-color: #101b2a;
  border: 1px #263143;
  border-radius: 8px;
  overflow: hidden;
  box-sizing: border-box;
}
.grid-line {
  position: absolute;
  background-color: #172538;
}
#grid-h1 { left: 0; top: 25%; width: 100%; height: 1px; }
#grid-h2 { left: 0; top: 50%; width: 100%; height: 1px; }
#grid-h3 { left: 0; top: 75%; width: 100%; height: 1px; }
#grid-v1 { top: 0; left: 25%; width: 1px; height: 100%; }
#grid-v2 { top: 0; left: 50%; width: 1px; height: 100%; }
#grid-v3 { top: 0; left: 75%; width: 1px; height: 100%; }
.wall {
  position: absolute;
  background-color: #556884;
  border: 1px #7e94b3;
  box-sizing: border-box;
}
#wall-top { left: 8%; top: 12%; width: 78%; height: 7px; }
#wall-bottom { left: 8%; top: 80%; width: 78%; height: 7px; }
#wall-left { left: 8%; top: 12%; width: 7px; height: 68%; }
#wall-right { left: 84%; top: 12%; width: 7px; height: 68%; }
#wall-mid-v { left: 52%; top: 12%; width: 7px; height: 34%; }
#wall-mid-h { left: 52%; top: 45%; width: 32%; height: 7px; }
#ref-plane {
  position: absolute;
  left: 14%;
  top: 22%;
  width: 62%;
  height: 58%;
  background-color: #d6b85a55;
  border: 2px #f0d46a;
  border-radius: 3px;
  box-sizing: border-box;
  opacity: 0.5;
}
#ref-plane.hidden {
  display: none;
}
#ref-plane-label {
  display: block;
  padding: 5px 8px;
  font-size: 11px;
  font-weight: bold;
  color: #ffe8a3;
  background-color: #0a121ccc;
  white-space: nowrap;
}
#selection-box {
  position: absolute;
  left: 34%;
  top: 38%;
  width: 132px;
  height: 82px;
  border: 2px #4cc2dc;
  border-radius: 3px;
  background-color: #4cc2dc24;
  box-sizing: border-box;
}
#selection-box-label {
  position: absolute;
  left: -2px;
  top: -22px;
  padding: 2px 5px;
  border-radius: 3px;
  background-color: #0a121cdd;
  color: #9de6f6;
  font-size: 11px;
  white-space: nowrap;
}
.gizmo-view {
  display: none;
  position: absolute;
  left: 50%;
  top: 50%;
}
body.gizmo-move #gizmo-move { display: block; }
body.gizmo-rotate #gizmo-rotate { display: block; }
body.gizmo-scale #gizmo-scale { display: block; }
body.gizmo-off #gizmo-move,
body.gizmo-off #gizmo-rotate,
body.gizmo-off #gizmo-scale { display: none; }
.arm {
  position: absolute;
  border-radius: 2px;
}
.arm-x { left: 0; top: -2px; width: 58px; height: 4px; background-color: #e0584c; }
.arm-y { left: -2px; top: -58px; width: 4px; height: 58px; background-color: #6fbf4a; }
.arm-z { left: -2px; top: -2px; width: 4px; height: 42px; background-color: #4a86e0; }
.arm-x-head {
  position: absolute;
  left: 58px;
  top: -5px;
  width: 9px;
  height: 9px;
  background-color: #e0584c;
  border-radius: 2px;
}
.arm-y-head {
  position: absolute;
  left: -5px;
  top: -66px;
  width: 9px;
  height: 9px;
  background-color: #6fbf4a;
  border-radius: 2px;
}
.ring {
  position: absolute;
  border-radius: 24px;
  box-sizing: border-box;
}
.ring-x { width: 50px; height: 50px; left: -25px; top: -25px; border: 3px #e0584c; }
.ring-y { width: 44px; height: 44px; left: -50px; top: -6px; border: 3px #6fbf4a; }
.ring-z { width: 38px; height: 38px; left: -6px; top: -44px; border: 3px #4a86e0; }
.scale-handle {
  position: absolute;
  width: 16px;
  height: 16px;
  border-radius: 2px;
  background-color: #0a121c;
  box-sizing: border-box;
}
.scale-x { left: 56px; top: -8px; border: 2px #e0584c; }
.scale-y { left: -8px; top: -56px; border: 2px #6fbf4a; }
.scale-z { left: 16px; top: 16px; border: 2px #4a86e0; }
#viewport-footer {
  flex: none;
  display: flex;
  flex-direction: row;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 8px 12px;
  border-top: 1px #172538;
  background-color: #0d1420;
  box-sizing: border-box;
}
#viewport-hint {
  color: #8496b0;
  font-size: 12px;
}
#gizmo-legend {
  color: #b8c7dc;
  font-size: 12px;
  white-space: nowrap;
}
.legend-x { color: #e0584c; }
.legend-y { color: #6fbf4a; }
.legend-z { color: #4a86e0; }
#side-tabs {
  display: flex;
  flex-direction: row;
  gap: 4px;
  flex: none;
  padding: 8px;
  border-bottom: 1px #1d293b;
  box-sizing: border-box;
}
#side-tabs .tab {
  flex: 1;
  min-height: 32px;
  padding: 4px 5px;
  font-size: 12px;
}
.pane {
  display: none;
}
body.tab-tools #pane-tools { display: block; }
body.tab-inspector #pane-inspector { display: block; }
body.tab-reference #pane-reference { display: block; }
body.tab-file #pane-file { display: block; }
.bar {
  display: block;
  margin-bottom: 12px;
}
.bar-label {
  display: block;
  margin-bottom: 6px;
  font-size: 11px;
  font-weight: bold;
  color: #8fa2bd;
  letter-spacing: 1px;
}
.bar-actions {
  display: flex;
  flex-direction: row;
  flex-wrap: wrap;
  gap: 6px;
}
.field-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8px;
  margin-bottom: 8px;
}
.field-label {
  display: block;
  width: 66px;
  flex: none;
  color: #a9b8ce;
  font-size: 12px;
}
.field-input {
  display: block;
  flex: 1;
  width: 100%;
  height: 34px;
  padding: 4px 7px;
  background-color: #0a1019;
  border: 1px #2b3a52;
  border-radius: 4px;
  color: #eef2f8;
  font-size: 14px;
  box-sizing: border-box;
  line-height: 22px;
}
.field-input:focus {
  border-color: #4cc2dc;
  background-color: #0d1726;
}
.vec-row {
  display: flex;
  flex-direction: row;
  gap: 6px;
  flex: 1;
}
.vec-cell {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 1;
  gap: 4px;
}
.axis-tag {
  width: 12px;
  flex: none;
  font-size: 11px;
  font-weight: bold;
}
.axis-tag.x { color: #e0584c; }
.axis-tag.y { color: #6fbf4a; }
.axis-tag.z { color: #4a86e0; }
.check-row {
  display: flex;
  flex-direction: row;
  align-items: center;
  gap: 8px;
  margin-top: 8px;
  cursor: pointer;
}
input.checkbox {
  width: 22px;
  height: 22px;
  flex: none;
  border: 2px #6f819c;
  border-radius: 4px;
  background-color: #0a1019;
  box-sizing: border-box;
}
input.checkbox:hover { border-color: #9be7f7; }
input.checkbox:checked {
  background-color: #4cc2dc;
  border-color: #9be7f7;
}
input.range {
  height: 26px;
  padding: 0;
  background-color: transparent;
  border-width: 0;
  flex: 1;
}
input.range slidertrack {
  height: 6px;
  background-color: #24354d;
  border-radius: 3px;
}
input.range sliderbar {
  width: 18px;
  background-color: #4cc2dc;
  border-radius: 4px;
}
input.range sliderbar:hover { background-color: #7ed7ec; }
scrollbarvertical {
  width: 8px;
  margin-left: 0;
}
scrollbarvertical slidertrack { background-color: #0a1019; }
scrollbarvertical sliderbar {
  width: 8px;
  min-height: 24px;
  background-color: #3c506d;
  border-radius: 4px;
}
scrollbarvertical sliderbar:hover { background-color: #587293; }
.muted {
  color: #7f90a8;
  font-size: 12px;
  line-height: 17px;
}
.log-line {
  margin-top: 10px;
  padding: 8px;
  min-height: 34px;
  border: 1px #263143;
  border-radius: 4px;
  background-color: #0a1019;
  color: #93d7a8;
  font-size: 12px;
  box-sizing: border-box;
}
#statusbar {
  display: flex;
  flex-direction: row;
  align-items: center;
  flex: 0 0 26px;
  height: 26px;
  gap: 12px;
  padding-left: 12px;
  padding-right: 12px;
  border-top: 1px #263143;
  background-color: #0d1420;
  color: #7f90a8;
  font-size: 11px;
  box-sizing: border-box;
  white-space: nowrap;
}
#status-message {
  flex: 1;
  color: #a9b8ce;
}
#mobile-tabs {
  display: none;
  position: fixed;
  left: 0;
  right: 0;
  top: 44px;
  height: 52px;
  flex-direction: row;
  gap: 4px;
  padding: 5px 8px;
  background-color: #0d1420;
  border-bottom: 1px #263143;
  box-sizing: border-box;
  z-index: 15;
}
#mobile-tabs button {
  flex: 1;
  min-height: 40px;
  padding: 4px 3px;
  font-size: 12px;
}
body.mobile #btn-menu { display: inline-block; }
body.mobile .only-desktop { display: none; }
body.mobile #topbar {
  padding-left: 8px;
  padding-right: 8px;
  gap: 8px;
}
body.mobile #top-title { font-size: 13px; }
body.mobile #top-subtitle { display: none; }
body.mobile #btn-undo, body.mobile #btn-redo { display: none; }
body.mobile #statusbar { display: none; }
body.mobile #scene-panel, body.mobile #side-panel {
  position: fixed;
  left: 0;
  right: 0;
  top: 96px;
  bottom: 0;
  width: auto;
  flex: none;
  display: none;
  z-index: 10;
}
body.mobile #side-tabs { display: none; }
body.mobile.drawer-open #mobile-tabs { display: flex; }
body.mobile.drawer-open.mp-scene #scene-panel { display: flex; }
body.mobile.drawer-open.mp-tools #side-panel,
body.mobile.drawer-open.mp-inspect #side-panel,
body.mobile.drawer-open.mp-reference #side-panel,
body.mobile.drawer-open.mp-file #side-panel { display: flex; }
body.mobile .panel-body { padding: 14px; }
body.mobile #workspace { flex-direction: column; }
body.mobile #viewport-hud { padding: 8px 10px 0 10px; gap: 6px; }
body.mobile #viewport-content { padding: 8px; }
body.mobile #mock-plan { max-height: 46%; min-height: 200px; }
body.mobile #viewport-footer { padding: 6px 10px; }
body.mobile #viewport-hint { display: none; }
body.mobile .tree-row { height: 42px; }
body.mobile .field-input { height: 42px; font-size: 14px; }
body.mobile button { min-height: 40px; }
body.mobile .field-row { margin-bottom: 10px; }
body.mobile .bar { margin-bottom: 16px; }
</style>
</head>
<body id="doc">
<div id="app">
  <div id="topbar">
    <button id="btn-menu">Menu</button>
    <div id="top-title">LOOMIS / EDITOR SPIKE</div>
    <div id="top-subtitle" class="only-desktop">RmlUi 6.3 retained shell · event-driven redraw</div>
    <div id="top-actions">
      <button id="btn-undo">Undo</button>
      <button id="btn-redo">Redo</button>
      <button id="btn-play" class="primary">Play</button>
    </div>
  </div>

  <div id="mobile-tabs">
    <button id="m-tab-scene">Scene</button>
    <button id="m-tab-tools">Tools</button>
    <button id="m-tab-inspect">Inspect</button>
    <button id="m-tab-reference">Ref</button>
    <button id="m-tab-file">File</button>
  </div>

  <div id="workspace">
    <aside id="scene-panel" class="panel">
      <div class="panel-head">SCENE GRAPH</div>
      <div class="panel-body">
        <div id="node-row-0" class="tree-row indent-0">
          <span class="row-icon group"></span>
          <span id="node-name-0" class="row-name">Animal Hospital</span>
          <span class="row-kind">Scene</span>
        </div>
        <div id="node-row-1" class="tree-row indent-1">
          <span class="row-icon group"></span>
          <span id="node-name-1" class="row-name">Reception</span>
          <span class="row-kind">Group</span>
        </div>
        <div id="node-row-2" class="tree-row indent-2">
          <span class="row-icon box"></span>
          <span id="node-name-2" class="row-name">Reception Counter</span>
          <span class="row-kind">Box</span>
        </div>
        <div id="node-row-3" class="tree-row indent-2">
          <span class="row-icon prop"></span>
          <span id="node-name-3" class="row-name">Reception Camera</span>
          <span class="row-kind">Prop</span>
        </div>
        <div id="node-row-4" class="tree-row indent-2">
          <span class="row-icon prop"></span>
          <span id="node-name-4" class="row-name">Forms</span>
          <span class="row-kind">Prop</span>
        </div>
        <div id="node-row-5" class="tree-row indent-1">
          <span class="row-icon group"></span>
          <span id="node-name-5" class="row-name">Patient Ward</span>
          <span class="row-kind">Group</span>
        </div>
        <div id="node-row-6" class="tree-row indent-2">
          <span class="row-icon box"></span>
          <span id="node-name-6" class="row-name">Bed 3</span>
          <span class="row-kind">Box</span>
        </div>
        <div id="node-row-7" class="tree-row indent-2">
          <span class="row-icon prop"></span>
          <span id="node-name-7" class="row-name">Melty</span>
          <span class="row-kind">Character</span>
        </div>
        <div id="node-row-8" class="tree-row indent-1">
          <span class="row-icon overlay"></span>
          <span id="node-name-8" class="row-name">Reference Image</span>
          <span class="row-kind">Overlay</span>
        </div>
        <div class="hint">Click a node to select it. Desktop keeps the graph beside the viewport; mobile opens it from Menu.</div>
      </div>
    </aside>

    <section id="viewport">
      <div id="viewport-hud">
        <span id="view-mode" class="pill">EDIT MODE</span>
        <span id="view-selected" class="pill accent">Selected: Reception Counter</span>
        <span id="view-gizmo" class="pill">Gizmo: Move</span>
      </div>
      <div id="viewport-content">
        <div id="mock-plan">
          <div id="grid-h1" class="grid-line"></div>
          <div id="grid-h2" class="grid-line"></div>
          <div id="grid-h3" class="grid-line"></div>
          <div id="grid-v1" class="grid-line"></div>
          <div id="grid-v2" class="grid-line"></div>
          <div id="grid-v3" class="grid-line"></div>
          <div id="wall-top" class="wall"></div>
          <div id="wall-bottom" class="wall"></div>
          <div id="wall-left" class="wall"></div>
          <div id="wall-right" class="wall"></div>
          <div id="wall-mid-v" class="wall"></div>
          <div id="wall-mid-h" class="wall"></div>
          <div id="ref-plane">
            <span id="ref-plane-label">REFERENCE IMAGE</span>
          </div>
          <div id="selection-box">
            <span id="selection-box-label">Reception Counter</span>
            <div id="gizmo-move" class="gizmo-view">
              <div class="arm arm-x"></div><div class="arm-x-head"></div>
              <div class="arm arm-y"></div><div class="arm-y-head"></div>
              <div class="arm arm-z"></div>
            </div>
            <div id="gizmo-rotate" class="gizmo-view">
              <div class="ring ring-x"></div>
              <div class="ring ring-y"></div>
              <div class="ring ring-z"></div>
            </div>
            <div id="gizmo-scale" class="gizmo-view">
              <div class="scale-handle scale-x"></div>
              <div class="scale-handle scale-y"></div>
              <div class="scale-handle scale-z"></div>
            </div>
          </div>
        </div>
      </div>
      <div id="viewport-footer">
        <span id="viewport-hint">Mock viewport placeholder: real 3D render will sit under the retained chrome.</span>
        <span id="gizmo-legend"><span class="legend-x">X</span> / <span class="legend-y">Y</span> / <span class="legend-z">Z</span></span>
      </div>
    </section>

    <aside id="side-panel" class="panel">
      <div id="side-tabs">
        <button id="tab-tools" class="tab">Tools</button>
        <button id="tab-inspector" class="tab selected">Inspect</button>
        <button id="tab-reference" class="tab">Reference</button>
        <button id="tab-file" class="tab">File</button>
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
          <div class="hint">Move/rotate/scale handles are projected screen-space hit targets; grab radius stays finger-sized on touch.</div>
        </div>

        <div id="pane-inspector" class="pane">
          <div class="bar">
            <span class="bar-label">NODE</span>
            <div class="field-row">
              <span class="field-label">Name</span>
              <input id="inp-name" type="text" class="field-input" value="Reception Counter"/>
            </div>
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
              <input id="inp-scale" type="text" class="field-input" value="1.00"/>
            </div>
            <div class="bar-actions">
              <button id="btn-apply" class="primary">Apply</button>
              <button id="btn-reset">Reset Fields</button>
            </div>
          </div>
          <div class="muted">Fields stay in sync with selection, and typed values are command-producing edits (Undo/Redo).</div>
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
              <input id="ref-show" type="checkbox" checked="checked"/>
              <span>Show reference image</span>
            </label>
          </div>
          <div class="muted">A reference image is editor-only chrome: it never becomes level geometry or reaches play mode.</div>
        </div>

        <div id="pane-file" class="pane">
          <div class="bar">
            <span class="bar-label">PROJECT</span>
            <div class="bar-actions">
              <button id="btn-save">Save</button>
              <button id="btn-open">Open</button>
              <button id="btn-play-here" class="primary">Play Here</button>
            </div>
          </div>
          <div class="muted">Type in the inspector field and press Enter: RmlUi reports a change event and the retained state updates.</div>
          <div id="log-line" class="log-line">ready</div>
        </div>
      </div>
    </aside>
  </div>

  <div id="statusbar">
    <span id="status-mode">READY</span>
    <span id="status-message">Retained editor state · event-driven redraw</span>
    <span id="status-right">RmlUi 6.3</span>
  </div>
</div>
</body>
</rml>)RML";

enum LoomisKey : int {
    kKeyBackspace = 1,
    kKeyTab = 2,
    kKeyEnter = 3,
    kKeyEscape = 4,
    kKeyLeft = 5,
    kKeyRight = 6,
    kKeyUp = 7,
    kKeyDown = 8,
    kKeyHome = 9,
    kKeyEnd = 10,
    kKeyDelete = 11,
    kKeyLetterBase = 32, // 'A' == 32, ..., 'Z' == 57
};

struct Node {
    std::string id;
    std::string name;
    std::string kind;
    int indent = 0;
    float position[3] = {0, 0, 0};
    float yaw = 0;
    float scale = 1;
};

struct ReferenceState {
    bool visible = true;
    float opacity = 0.5f;
    std::string label = "Reference Image";
};

struct Snapshot {
    std::vector<Node> nodes;
    ReferenceState reference;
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
            std::fprintf(stderr, "[rmlui] %s\n", message.c_str());
        } else {
            std::printf("[rmlui] %s\n", message.c_str());
        }
        return true;
    }

    void SetMouseCursor(const Rml::String&) override {}

    void SetClipboardText(const Rml::String& text) override {
        clipboard = text;
    }

    void GetClipboardText(Rml::String& text) override {
        text = clipboard;
    }

    void ActivateKeyboard(Rml::Vector2f, float) override {}
    void DeactivateKeyboard() override {}

private:
    std::chrono::steady_clock::time_point start_time = std::chrono::steady_clock::now();
    Rml::String clipboard;
};

struct UiState {
    int width = 960;
    int height = 640;
    bool coarse_pointer = false;
    bool mobile = false;
    bool drawer_open = false;
    bool dirty = true;
    bool initialized = false;
    bool syncing = false;
    bool playing = false;

    int selected_index = 2;
    int gizmo_mode = 1; // 0 off, 1 move, 2 rotate, 3 scale
    std::string tool = "select";
    std::string mobile_panel = "scene";
    std::string side_tab = "inspector";

    std::vector<Node> nodes;
    ReferenceState reference;
    std::vector<Snapshot> undo_stack;
    std::vector<Snapshot> redo_stack;
    std::string last_log = "ready";

    Rml::Context* context = nullptr;
    Rml::ElementDocument* document = nullptr;
    std::unique_ptr<LoomisSystemInterface> system_interface;
    std::unique_ptr<RenderInterface_GL3> render_interface;
    std::vector<std::unique_ptr<Listener>> listeners;
    int frame_count = 0;
#ifdef __EMSCRIPTEN__
    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE webgl_context = 0;
#endif
};

UiState g_ui;

const char* gizmoName(int mode) {
    switch (mode) {
    case 1:
        return "Move";
    case 2:
        return "Rotate";
    case 3:
        return "Scale";
    default:
        return "None";
    }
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

void addListenerById(const char* id, Rml::EventId event_id, std::function<void(Rml::Event&)> callback) {
    Rml::Element* element = byId(id);
    if (!element) {
        std::fprintf(stderr, "[rmlui-spike] missing element '%s'\n", id);
        return;
    }
    auto listener = std::make_unique<Listener>(std::move(callback));
    element->AddEventListener(event_id, listener.get());
    g_ui.listeners.push_back(std::move(listener));
}

std::string formatFloat(float value, int decimals = 2) {
    char buffer[64];
    std::snprintf(buffer, sizeof(buffer), "%.*f", decimals, static_cast<double>(value));
    return std::string(buffer);
}

bool parseFiniteFloat(const std::string& text, float* out) {
    char* end = nullptr;
    const float value = std::strtof(text.c_str(), &end);
    if (end == text.c_str() || !std::isfinite(value)) return false;
    *out = value;
    return true;
}

void logMessage(const std::string& message) {
    g_ui.last_log = message;
    std::printf("[rmlui-spike] %s\n", message.c_str());
    std::fflush(stdout);
    if (Rml::Element* element = byId("status-message")) element->SetInnerRML(message);
    if (Rml::Element* element = byId("log-line")) element->SetInnerRML(message);
}

Snapshot currentSnapshot() {
    return Snapshot{g_ui.nodes, g_ui.reference};
}

void updateButtonsAndStatus() {
    if (!g_ui.document) return;

    auto setSelected = [](const char* id, bool selected) {
        if (Rml::Element* element = byId(id)) element->SetClass("selected", selected);
    };
    setSelected("tool-select", g_ui.tool == "select");
    setSelected("tool-walls", g_ui.tool == "walls");
    setSelected("tool-prop", g_ui.tool == "prop");
    setSelected("tool-image", g_ui.tool == "image");
    setSelected("gizmo-move-btn", g_ui.gizmo_mode == 1);
    setSelected("gizmo-rotate-btn", g_ui.gizmo_mode == 2);
    setSelected("gizmo-scale-btn", g_ui.gizmo_mode == 3);
    setSelected("gizmo-off-btn", g_ui.gizmo_mode == 0);

    setSelected("tab-tools", g_ui.side_tab == "tools");
    setSelected("tab-inspector", g_ui.side_tab == "inspector");
    setSelected("tab-reference", g_ui.side_tab == "reference");
    setSelected("tab-file", g_ui.side_tab == "file");

    setSelected("m-tab-scene", g_ui.mobile_panel == "scene");
    setSelected("m-tab-tools", g_ui.mobile_panel == "tools");
    setSelected("m-tab-inspect", g_ui.mobile_panel == "inspect");
    setSelected("m-tab-reference", g_ui.mobile_panel == "reference");
    setSelected("m-tab-file", g_ui.mobile_panel == "file");

    if (Rml::Element* play = byId("btn-play")) {
        play->SetClass("primary", !g_ui.playing);
        play->SetClass("danger", g_ui.playing);
        play->SetInnerRML(g_ui.playing ? "Stop" : "Play");
    }
    if (Rml::Element* play_here = byId("btn-play-here")) {
        play_here->SetClass("primary", !g_ui.playing);
        play_here->SetClass("danger", g_ui.playing);
        play_here->SetInnerRML(g_ui.playing ? "Stop Play" : "Play Here");
    }
    if (Rml::Element* mode = byId("status-mode")) mode->SetInnerRML(g_ui.playing ? "PLAYING" : "EDITING");
    if (Rml::Element* view_mode = byId("view-mode")) view_mode->SetInnerRML(g_ui.playing ? "PLAY MODE" : "EDIT MODE");
    if (Rml::Element* view_mode = byId("view-mode")) view_mode->SetClass("play", g_ui.playing);
    if (Rml::Element* menu = byId("btn-menu")) menu->SetInnerRML(g_ui.drawer_open ? "Close" : "Menu");
    if (Rml::Element* undo = byId("btn-undo")) {
        if (Rml::Element* control = undo) control->SetClass("disabled", g_ui.undo_stack.empty());
    }
    if (Rml::Element* redo = byId("btn-redo")) redo->SetClass("disabled", g_ui.redo_stack.empty());
}

void syncBodyClasses() {
    if (!g_ui.document) return;
    Rml::Element* doc = g_ui.document;
    doc->SetClass("mobile", g_ui.mobile);
    doc->SetClass("drawer-open", g_ui.mobile && g_ui.drawer_open);
    doc->SetClass("gizmo-off", g_ui.gizmo_mode == 0);
    doc->SetClass("gizmo-move", g_ui.gizmo_mode == 1);
    doc->SetClass("gizmo-rotate", g_ui.gizmo_mode == 2);
    doc->SetClass("gizmo-scale", g_ui.gizmo_mode == 3);
    const char* tabs[] = {"tools", "inspector", "reference", "file"};
    for (const char* tab : tabs) {
        doc->SetClass(std::string("tab-") + tab, g_ui.side_tab == tab);
    }
    const char* panels[] = {"scene", "tools", "inspect", "reference", "file"};
    for (const char* panel : panels) {
        doc->SetClass(std::string("mp-") + panel, g_ui.mobile_panel == panel);
    }
}

void refreshSelectionUi() {
    if (!g_ui.document || g_ui.nodes.empty()) return;
    g_ui.selected_index = std::clamp(g_ui.selected_index, 0, static_cast<int>(g_ui.nodes.size()) - 1);
    const Node& node = g_ui.nodes[static_cast<size_t>(g_ui.selected_index)];

    for (int index = 0; index < static_cast<int>(g_ui.nodes.size()); ++index) {
        const std::string row_id = "node-row-" + std::to_string(index);
        if (Rml::Element* row = byId(row_id.c_str())) row->SetClass("selected", index == g_ui.selected_index);
    }

    auto setValue = [](const char* id, const std::string& value) {
        if (auto* input = inputById(id)) input->SetValue(value);
    };
    setValue("inp-name", node.name);
    setValue("inp-x", formatFloat(node.position[0]));
    setValue("inp-y", formatFloat(node.position[1]));
    setValue("inp-z", formatFloat(node.position[2]));
    setValue("inp-yaw", formatFloat(node.yaw, 1));
    setValue("inp-scale", formatFloat(node.scale));

    if (Rml::Element* label = byId("view-selected")) label->SetInnerRML("Selected: " + node.name);
    if (Rml::Element* label = byId("selection-box-label")) label->SetInnerRML(node.name);
    if (Rml::Element* label = byId("view-gizmo")) label->SetInnerRML(std::string("Gizmo: ") + gizmoName(g_ui.gizmo_mode));
    if (Rml::Element* label = byId("gizmo-legend")) {
        const char* mode = g_ui.gizmo_mode == 1 ? "Move" : g_ui.gizmo_mode == 2 ? "Rotate" : g_ui.gizmo_mode == 3 ? "Scale" : "None";
        label->SetInnerRML(std::string(mode) + "  <span class=\"legend-x\">X</span> / <span class=\"legend-y\">Y</span> / <span class=\"legend-z\">Z</span>");
    }
}

void refreshReferenceUi() {
    if (!g_ui.document) return;
    if (Rml::Element* plane = byId("ref-plane")) {
        plane->SetClass("hidden", !g_ui.reference.visible);
        plane->SetProperty("opacity", formatFloat(g_ui.reference.opacity));
    }
    if (Rml::Element* label = byId("ref-plane-label")) label->SetInnerRML(g_ui.reference.label);
    if (auto* opacity = inputById("inp-opacity")) {
        g_ui.syncing = true;
        opacity->SetValue(std::to_string(static_cast<int>(std::lround(g_ui.reference.opacity * 100.0f))));
        g_ui.syncing = false;
    }
    if (auto* show = inputById("ref-show")) {
        g_ui.syncing = true;
        if (Rml::Element* element = static_cast<Rml::Element*>(show)) {
            if (g_ui.reference.visible) element->SetAttribute("checked", "");
            else element->RemoveAttribute("checked");
        }
        g_ui.syncing = false;
    }
}

void syncUi() {
    if (!g_ui.document) return;
    syncBodyClasses();
    updateButtonsAndStatus();
    refreshSelectionUi();
    refreshReferenceUi();
    if (Rml::Element* element = byId("status-message")) element->SetInnerRML(g_ui.last_log);
    if (Rml::Element* element = byId("log-line")) element->SetInnerRML(g_ui.last_log);
}

void updateMobileMode() {
    const bool mobile = g_ui.width < 850 || g_ui.coarse_pointer;
    if (mobile != g_ui.mobile) {
        g_ui.mobile = mobile;
        if (!mobile) g_ui.drawer_open = false;
    }
}

void markDirty() {
    g_ui.dirty = true;
}

void selectNode(int index) {
    if (index < 0 || index >= static_cast<int>(g_ui.nodes.size())) return;
    if (g_ui.selected_index == index) {
        logMessage("Node already selected: " + g_ui.nodes[static_cast<size_t>(index)].name);
        return;
    }
    g_ui.selected_index = index;
    refreshSelectionUi();
    logMessage("Selected: " + g_ui.nodes[static_cast<size_t>(index)].name);
    markDirty();
}

void pushUndo() {
    g_ui.undo_stack.push_back(currentSnapshot());
    g_ui.redo_stack.clear();
    updateButtonsAndStatus();
}

bool applyInspectorValues(bool add_history) {
    if (g_ui.nodes.empty()) return false;
    Node next = g_ui.nodes[static_cast<size_t>(g_ui.selected_index)];
    std::string name = next.name;
    float x = next.position[0];
    float y = next.position[1];
    float z = next.position[2];
    float yaw = next.yaw;
    float scale = next.scale;
    if (auto* input = inputById("inp-name")) name = input->GetValue();
    if (auto* input = inputById("inp-x")) parseFiniteFloat(input->GetValue(), &x);
    if (auto* input = inputById("inp-y")) parseFiniteFloat(input->GetValue(), &y);
    if (auto* input = inputById("inp-z")) parseFiniteFloat(input->GetValue(), &z);
    if (auto* input = inputById("inp-yaw")) parseFiniteFloat(input->GetValue(), &yaw);
    if (auto* input = inputById("inp-scale")) parseFiniteFloat(input->GetValue(), &scale);
    if (name.empty()) name = next.name;
    if (scale < 0.01f) scale = 0.01f;
    next.name = name;
    next.position[0] = x;
    next.position[1] = y;
    next.position[2] = z;
    next.yaw = yaw;
    next.scale = scale;
    if (add_history) pushUndo();
    g_ui.nodes[static_cast<size_t>(g_ui.selected_index)] = next;
    if (Rml::Element* row_name = byId(("node-name-" + std::to_string(g_ui.selected_index)).c_str())) {
        row_name->SetInnerRML(next.name);
    }
    refreshSelectionUi();
    logMessage("Applied node edit: " + next.name + " pos=(" + formatFloat(x) + ", " + formatFloat(y) + ", " + formatFloat(z) + ") yaw=" + formatFloat(yaw, 1) + " scale=" + formatFloat(scale));
    markDirty();
    return true;
}

void setSideTab(const std::string& tab) {
    g_ui.side_tab = tab;
    if (g_ui.mobile) {
        if (tab == "tools") g_ui.mobile_panel = "tools";
        else if (tab == "inspector") g_ui.mobile_panel = "inspect";
        else if (tab == "reference") g_ui.mobile_panel = "reference";
        else if (tab == "file") g_ui.mobile_panel = "file";
    }
    syncBodyClasses();
    updateButtonsAndStatus();
    logMessage("Panel: " + tab);
    markDirty();
}

void setGizmoMode(int mode) {
    g_ui.gizmo_mode = std::clamp(mode, 0, 3);
    g_ui.tool = g_ui.gizmo_mode == 1 ? "select" : g_ui.tool;
    syncBodyClasses();
    updateButtonsAndStatus();
    refreshSelectionUi();
    logMessage(std::string("Gizmo: ") + gizmoName(g_ui.gizmo_mode));
    markDirty();
}

void setTool(const std::string& tool) {
    g_ui.tool = tool;
    updateButtonsAndStatus();
    logMessage("Tool: " + tool);
    markDirty();
}

void togglePlay() {
    g_ui.playing = !g_ui.playing;
    if (g_ui.playing) g_ui.drawer_open = false;
    syncBodyClasses();
    updateButtonsAndStatus();
    logMessage(g_ui.playing ? "Entered play mode (viewport focused)" : "Returned to edit mode");
    markDirty();
}

void undo() {
    if (g_ui.undo_stack.empty()) return;
    g_ui.redo_stack.push_back(currentSnapshot());
    Snapshot snapshot = std::move(g_ui.undo_stack.back());
    g_ui.undo_stack.pop_back();
    g_ui.nodes = std::move(snapshot.nodes);
    g_ui.reference = snapshot.reference;
    refreshSelectionUi();
    refreshReferenceUi();
    updateButtonsAndStatus();
    logMessage("Undo");
    markDirty();
}

void redo() {
    if (g_ui.redo_stack.empty()) return;
    g_ui.undo_stack.push_back(currentSnapshot());
    Snapshot snapshot = std::move(g_ui.redo_stack.back());
    g_ui.redo_stack.pop_back();
    g_ui.nodes = std::move(snapshot.nodes);
    g_ui.reference = snapshot.reference;
    refreshSelectionUi();
    refreshReferenceUi();
    updateButtonsAndStatus();
    logMessage("Redo");
    markDirty();
}

void bindListeners() {
    for (int index = 0; index < static_cast<int>(g_ui.nodes.size()); ++index) {
        addListenerById(("node-row-" + std::to_string(index)).c_str(), Rml::EventId::Click, [index](Rml::Event&) {
            selectNode(index);
        });
    }

    addListenerById("btn-menu", Rml::EventId::Click, [](Rml::Event&) {
        g_ui.drawer_open = !g_ui.drawer_open;
        syncBodyClasses();
        updateButtonsAndStatus();
        logMessage(g_ui.drawer_open ? "Mobile panel drawer opened" : "Mobile panel drawer closed");
        markDirty();
    });

    addListenerById("tab-tools", Rml::EventId::Click, [](Rml::Event&) { setSideTab("tools"); });
    addListenerById("tab-inspector", Rml::EventId::Click, [](Rml::Event&) { setSideTab("inspector"); });
    addListenerById("tab-reference", Rml::EventId::Click, [](Rml::Event&) { setSideTab("reference"); });
    addListenerById("tab-file", Rml::EventId::Click, [](Rml::Event&) { setSideTab("file"); });

    addListenerById("m-tab-scene", Rml::EventId::Click, [](Rml::Event&) {
        g_ui.mobile_panel = "scene";
        logMessage("Mobile panel: scene graph");
        syncBodyClasses();
        updateButtonsAndStatus();
        markDirty();
    });
    addListenerById("m-tab-tools", Rml::EventId::Click, [](Rml::Event&) { setSideTab("tools"); });
    addListenerById("m-tab-inspect", Rml::EventId::Click, [](Rml::Event&) { setSideTab("inspector"); });
    addListenerById("m-tab-reference", Rml::EventId::Click, [](Rml::Event&) { setSideTab("reference"); });
    addListenerById("m-tab-file", Rml::EventId::Click, [](Rml::Event&) { setSideTab("file"); });

    addListenerById("tool-select", Rml::EventId::Click, [](Rml::Event&) { setTool("select"); });
    addListenerById("tool-walls", Rml::EventId::Click, [](Rml::Event&) { setTool("walls"); });
    addListenerById("tool-prop", Rml::EventId::Click, [](Rml::Event&) { setTool("prop"); });
    addListenerById("tool-image", Rml::EventId::Click, [](Rml::Event&) { setTool("image"); });
    addListenerById("gizmo-move-btn", Rml::EventId::Click, [](Rml::Event&) { setGizmoMode(1); });
    addListenerById("gizmo-rotate-btn", Rml::EventId::Click, [](Rml::Event&) { setGizmoMode(2); });
    addListenerById("gizmo-scale-btn", Rml::EventId::Click, [](Rml::Event&) { setGizmoMode(3); });
    addListenerById("gizmo-off-btn", Rml::EventId::Click, [](Rml::Event&) { setGizmoMode(0); });

    addListenerById("btn-apply", Rml::EventId::Click, [](Rml::Event&) { applyInspectorValues(true); });
    addListenerById("btn-reset", Rml::EventId::Click, [](Rml::Event&) {
        g_ui.undo_stack.push_back(currentSnapshot());
        g_ui.redo_stack.clear();
        Node& node = g_ui.nodes[static_cast<size_t>(g_ui.selected_index)];
        node.position[0] = node.position[1] = node.position[2] = 0;
        node.yaw = 0;
        node.scale = 1;
        refreshSelectionUi();
        updateButtonsAndStatus();
        logMessage("Reset transform fields: " + node.name);
        markDirty();
    });

    for (const char* id : {"inp-name", "inp-x", "inp-y", "inp-z", "inp-yaw", "inp-scale"}) {
        addListenerById(id, Rml::EventId::Change, [](Rml::Event& event) {
            (void)event;
            if (g_ui.syncing) return;
            applyInspectorValues(true);
        });
    }

    addListenerById("inp-opacity", Rml::EventId::Change, [](Rml::Event& event) {
        if (g_ui.syncing) return;
        const Rml::String value = event.GetParameter<Rml::String>("value", Rml::String());
        float parsed = 0;
        if (parseFiniteFloat(value, &parsed)) {
            pushUndo();
            g_ui.reference.opacity = std::clamp(parsed / 100.0f, 0.0f, 1.0f);
            refreshReferenceUi();
            logMessage("Reference opacity: " + formatFloat(g_ui.reference.opacity));
            markDirty();
        }
    });

    addListenerById("ref-show", Rml::EventId::Change, [](Rml::Event& event) {
        if (g_ui.syncing) return;
        const bool checked = event.GetParameter<bool>("checked", g_ui.reference.visible);
        if (checked == g_ui.reference.visible) return;
        pushUndo();
        g_ui.reference.visible = checked;
        refreshReferenceUi();
        logMessage(g_ui.reference.visible ? "Reference image shown" : "Reference image hidden");
        markDirty();
    });

    addListenerById("btn-reference-choose", Rml::EventId::Click, [](Rml::Event&) {
        pushUndo();
        g_ui.reference.label = "reception-plan.png";
        g_ui.reference.visible = true;
        refreshReferenceUi();
        logMessage("Reference image chosen: reception-plan.png");
        markDirty();
    });
    addListenerById("btn-reference-clear", Rml::EventId::Click, [](Rml::Event&) {
        pushUndo();
        g_ui.reference.label = "No reference image";
        g_ui.reference.visible = false;
        refreshReferenceUi();
        logMessage("Reference image cleared");
        markDirty();
    });

    addListenerById("btn-save", Rml::EventId::Click, [](Rml::Event&) { logMessage("Save command queued (spike stub)"); markDirty(); });
    addListenerById("btn-open", Rml::EventId::Click, [](Rml::Event&) { logMessage("Open command queued (spike stub)"); markDirty(); });
    addListenerById("btn-play", Rml::EventId::Click, [](Rml::Event&) { togglePlay(); });
    addListenerById("btn-play-here", Rml::EventId::Click, [](Rml::Event&) { togglePlay(); });
    addListenerById("btn-undo", Rml::EventId::Click, [](Rml::Event&) { undo(); });
    addListenerById("btn-redo", Rml::EventId::Click, [](Rml::Event&) { redo(); });
}

void initializeState() {
    g_ui.nodes = {
        {"level", "Animal Hospital", "Scene", 0, {0, 0, 0}, 0, 1},
        {"reception", "Reception", "Group", 1, {0, 0, 0}, 0, 1},
        {"counter", "Reception Counter", "Box", 2, {-1.13f, 0.55f, 1.55f}, 0, 1},
        {"camera_prop", "Reception Camera", "Prop", 2, {-1.05f, 1.12f, 0.75f}, 69, 0.95f},
        {"forms", "Forms", "Prop", 2, {-1.05f, 1.15f, 1.25f}, 92, 0.9f},
        {"ward", "Patient Ward", "Group", 1, {0, 0, 0}, 0, 1},
        {"bed_3", "Bed 3", "Box", 2, {-6.46f, 0, -6.0f}, 0, 0.92f},
        {"patient", "Melty", "Character", 2, {-8.2f, 0.02f, 3.4f}, 180, 1},
        {"reference", "Reference Image", "Overlay", 1, {0, 0, 0}, 0, 1},
    };
    g_ui.selected_index = 2;
    g_ui.reference = ReferenceState{};
}

int mapKey(int key) {
    switch (key) {
    case kKeyBackspace: return Rml::Input::KI_BACK;
    case kKeyTab: return Rml::Input::KI_TAB;
    case kKeyEnter: return Rml::Input::KI_RETURN;
    case kKeyEscape: return Rml::Input::KI_ESCAPE;
    case kKeyLeft: return Rml::Input::KI_LEFT;
    case kKeyRight: return Rml::Input::KI_RIGHT;
    case kKeyUp: return Rml::Input::KI_UP;
    case kKeyDown: return Rml::Input::KI_DOWN;
    case kKeyHome: return Rml::Input::KI_HOME;
    case kKeyEnd: return Rml::Input::KI_END;
    case kKeyDelete: return Rml::Input::KI_DELETE;
    default:
        if (key >= kKeyLetterBase && key < kKeyLetterBase + 26) {
            return Rml::Input::KI_A + (key - kKeyLetterBase);
        }
        return Rml::Input::KI_UNKNOWN;
    }
}

} // namespace

extern "C" {

int loomis_ui_init_internal(int width, int height, const char* font_path, int font_path_length, const unsigned char* font_data, int font_length) {
    if (g_ui.initialized) return 0;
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
        std::fprintf(stderr, "[rmlui-spike] could not create WebGL2 context\n");
        return 0;
    }
    emscripten_webgl_make_context_current(g_ui.webgl_context);
    emscripten_set_canvas_element_size("#canvas", g_ui.width, g_ui.height);
#endif

    Rml::String gl_message;
    if (!RmlGL3::Initialize(&gl_message)) {
        std::fprintf(stderr, "[rmlui-spike] GL initialisation failed: %s\n", gl_message.c_str());
        return 0;
    }

    g_ui.system_interface = std::make_unique<LoomisSystemInterface>();
    g_ui.render_interface = std::make_unique<RenderInterface_GL3>();
    if (!*g_ui.render_interface) {
        std::fprintf(stderr, "[rmlui-spike] RmlUi GL3 render interface failed\n");
        return 0;
    }
    g_ui.render_interface->SetViewport(g_ui.width, g_ui.height);

    Rml::SetSystemInterface(g_ui.system_interface.get());
    Rml::SetRenderInterface(g_ui.render_interface.get());
    if (!Rml::Initialise()) {
        std::fprintf(stderr, "[rmlui-spike] Rml::Initialise failed\n");
        return 0;
    }

    bool font_loaded = false;
    if (font_data && font_length > 0) {
        Rml::Span<const Rml::byte> span(reinterpret_cast<const Rml::byte*>(font_data), static_cast<size_t>(font_length));
        font_loaded = Rml::LoadFontFace(span, "LatoLatin", Rml::Style::FontStyle::Normal, Rml::Style::FontWeight::Normal);
    } else {
        std::string resolved_font =
#ifdef __EMSCRIPTEN__
            "/LatoLatin-Regular.ttf";
#else
            "spikes/rmlui/assets/LatoLatin-Regular.ttf";
#endif
        if (font_path && font_path_length > 0) resolved_font.assign(font_path, static_cast<size_t>(font_path_length));
        font_loaded = Rml::LoadFontFace(resolved_font);
    }
    if (!font_loaded) {
        std::fprintf(stderr, "[rmlui-spike] failed to load font\n");
        return 0;
    }

    g_ui.context = Rml::CreateContext("main", Rml::Vector2i(g_ui.width, g_ui.height));
    if (!g_ui.context) {
        std::fprintf(stderr, "[rmlui-spike] context creation failed\n");
        return 0;
    }
    g_ui.document = g_ui.context->LoadDocumentFromMemory(kDocumentRml, "loomis-editor-spike.rml");
    if (!g_ui.document) {
        std::fprintf(stderr, "[rmlui-spike] document load failed\n");
        return 0;
    }
    g_ui.document->Show();
    initializeState();
    updateMobileMode();
    bindListeners();
    syncUi();
    g_ui.initialized = true;
    g_ui.dirty = true;
    std::printf("[rmlui-spike] initialised %dx%d mobile=%d\n", g_ui.width, g_ui.height, g_ui.mobile ? 1 : 0);
    std::fflush(stdout);
    return 1;
}

int loomis_ui_init(int width, int height, const char* font_path, int font_path_length) {
    return loomis_ui_init_internal(width, height, font_path, font_path_length, nullptr, 0);
}

int loomis_ui_init_memory(int width, int height, const unsigned char* font_data, int font_length) {
    return loomis_ui_init_internal(width, height, nullptr, 0, font_data, font_length);
}

void loomis_ui_shutdown() {
    if (!g_ui.initialized) return;
    g_ui.document = nullptr;
    g_ui.context = nullptr;
    Rml::Shutdown();
    g_ui.listeners.clear();
    g_ui.render_interface.reset();
    g_ui.system_interface.reset();
    RmlGL3::Shutdown();
#ifdef __EMSCRIPTEN__
    if (g_ui.webgl_context) {
        emscripten_webgl_destroy_context(g_ui.webgl_context);
        g_ui.webgl_context = 0;
    }
#endif
    g_ui.initialized = false;
    g_ui.dirty = false;
}

void loomis_ui_resize(int width, int height) {
    g_ui.width = std::max(width, 1);
    g_ui.height = std::max(height, 1);
    if (!g_ui.initialized) return;
#ifdef __EMSCRIPTEN__
    emscripten_set_canvas_element_size("#canvas", g_ui.width, g_ui.height);
#endif
    if (g_ui.context) g_ui.context->SetDimensions(Rml::Vector2i(g_ui.width, g_ui.height));
    if (g_ui.render_interface) g_ui.render_interface->SetViewport(g_ui.width, g_ui.height);
    updateMobileMode();
    syncUi();
    markDirty();
}

void loomis_ui_set_coarse_pointer(int coarse) {
    g_ui.coarse_pointer = coarse != 0;
    updateMobileMode();
    syncUi();
    markDirty();
}

int loomis_ui_is_dirty() {
    return g_ui.dirty ? 1 : 0;
}

int loomis_ui_frame() {
    if (!g_ui.initialized || !g_ui.context || !g_ui.render_interface) return 0;
    if (!g_ui.dirty) return 0;
    g_ui.context->Update();
    g_ui.render_interface->Clear();
    g_ui.render_interface->BeginFrame();
    g_ui.context->Render();
    g_ui.render_interface->EndFrame();
    g_ui.dirty = false;
    g_ui.frame_count += 1;
    return 1;
}

void loomis_ui_pointer_move(double x, double y) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    markDirty();
}

void loomis_ui_pointer_down(double x, double y, int button) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    g_ui.context->ProcessMouseButtonDown(std::clamp(button, 0, 2), 0);
    markDirty();
}

void loomis_ui_pointer_up(double x, double y, int button) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseMove(static_cast<int>(std::lround(x)), static_cast<int>(std::lround(y)), 0);
    g_ui.context->ProcessMouseButtonUp(std::clamp(button, 0, 2), 0);
    markDirty();
}

void loomis_ui_pointer_leave() {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseLeave();
    markDirty();
}

void loomis_ui_wheel(double delta_x, double delta_y) {
    if (!g_ui.context) return;
    g_ui.context->ProcessMouseWheel(Rml::Vector2f(static_cast<float>(delta_x), static_cast<float>(delta_y)), 0);
    markDirty();
}

void loomis_ui_key_down(int key, int modifiers) {
    if (!g_ui.context) return;
    g_ui.context->ProcessKeyDown(static_cast<Rml::Input::KeyIdentifier>(mapKey(key)), modifiers);
    if (key == kKeyEnter) g_ui.context->ProcessTextInput('\n');
    markDirty();
}

void loomis_ui_key_up(int key, int modifiers) {
    if (!g_ui.context) return;
    g_ui.context->ProcessKeyUp(static_cast<Rml::Input::KeyIdentifier>(mapKey(key)), modifiers);
    markDirty();
}

void loomis_ui_text_input(const char* utf8, int length) {
    if (!g_ui.context || !utf8 || length <= 0) return;
    g_ui.context->ProcessTextInput(Rml::String(utf8, static_cast<size_t>(length)));
    markDirty();
}

void loomis_ui_text_input_codepoint(unsigned int codepoint) {
    if (!g_ui.context) return;
    // The spike's font covers Latin text; accept ASCII/Unicode code points RmlUi can map.
    if (codepoint == 0) return;
    g_ui.context->ProcessTextInput(static_cast<Rml::Character>(codepoint));
    markDirty();
}

int loomis_ui_selected_index() {
    return g_ui.selected_index;
}

const char* loomis_ui_selected_name() {
    if (g_ui.nodes.empty()) return "";
    return g_ui.nodes[static_cast<size_t>(g_ui.selected_index)].name.c_str();
}

int loomis_ui_gizmo_mode() {
    return g_ui.gizmo_mode;
}

int loomis_ui_is_mobile() {
    return g_ui.mobile ? 1 : 0;
}

int loomis_ui_drawer_open() {
    return g_ui.drawer_open ? 1 : 0;
}

int loomis_ui_frame_count() {
    return g_ui.frame_count;
}

int loomis_ui_is_playing() {
    return g_ui.playing ? 1 : 0;
}

} // extern "C"
