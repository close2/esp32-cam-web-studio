// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the LICENSE file.

/**
HTTP parsing, camera control API, and self-contained browser UI for
`esp32-cam-web-studio`.
*/

import encoding.url

import esp32-cam show *

FRAME-SIZES ::= {
  "QQVGA": FRAMESIZE-QQVGA,
  "QVGA": FRAMESIZE-QVGA,
  "CIF": FRAMESIZE-CIF,
  "HVGA": FRAMESIZE-HVGA,
  "VGA": FRAMESIZE-VGA,
  "SVGA": FRAMESIZE-SVGA,
  "XGA": FRAMESIZE-XGA,
  "HD": FRAMESIZE-HD,
  "SXGA": FRAMESIZE-SXGA,
  "UXGA": FRAMESIZE-UXGA,
}

/** Parsed HTTP/1.x request head for the studio server. */
class HttpRequest:
  method/string ::= ?
  path/string ::= ?
  query-params/Map ::= ?
  headers/Map ::= ?
  authorized/bool ::= ?

  constructor .method .path .query-params .headers .authorized:

/**
Parses raw HTTP request headers (`GET` / `POST`), decodes URL query parameters,
and checks optional bearer/query authentication when $auth-token is non-null.
*/
parse-http-request raw/string auth-token/string?=null -> HttpRequest?:
  line-end := raw.index-of "\n"
  if line-end < 0: return null
  if (raw.index-of "\r\n\r\n") < 0 and (raw.index-of "\n\n") < 0:
    return null

  first-line := raw[..line-end].trim
  parts := first-line.split " "
  if parts.size < 2: return null
  method := parts[0]
  if method != "GET" and method != "POST": return null

  raw-target := parts[1]
  path := raw-target
  query := ""
  q-idx := raw-target.index-of "?"
  if q-idx >= 0:
    path = raw-target[..q-idx]
    query = raw-target[q-idx + 1..]

  query-params := parse-query-string query

  headers := {:}
  lines := raw.split "\n"
  for i := 1; i < lines.size; i++:
    trimmed := lines[i].trim
    if trimmed == "": break
    colon := trimmed.index-of ":"
    if colon > 0:
      name := trimmed[..colon].trim.to-ascii-lower
      value := trimmed[colon + 1..].trim
      headers[name] = value

  authorized := true
  if auth-token != null:
    authorized = check-auth_ headers query-params auth-token

  return HttpRequest method path query-params headers authorized

parse-query-string query/string -> Map:
  result := {:}
  if query == "": return result
  (query.split "&").do: | pair/string |
    if pair == "": continue.do
    eq := pair.index-of "="
    if eq < 0:
      key := decode-query-component_ pair
      result[key] = ""
    else:
      key := decode-query-component_ pair[..eq]
      value := decode-query-component_ pair[eq + 1..]
      result[key] = value
  return result

decode-query-component_ component/string -> string:
  err := catch:
    return url.decode component
  return component

check-auth_ headers/Map query-params/Map token/string -> bool:
  if (query-params.get "token") == token:
    return true
  auth-header := headers.get "authorization"
  if auth-header is string and auth-header == "Bearer $token":
    return true
  return false

/**
Stateful camera controller backing `/api/status`, `/api/control`,
`/capture.jpg`, and `/stream`.
*/
class StudioController:
  camera/Camera ::= ?

  brightness_/int := 0
  contrast_/int := 0
  saturation_/int := 0
  vflip_/bool := false
  hmirror_/bool := false
  colorbar_/bool := false
  aec_/bool := true
  agc_/bool := true
  awb_/bool := true
  flash_/bool := false
  flash-supported_/bool := true

  streaming/bool := false
  fps-x10/int := 0
  last-frame-bytes/int := 0
  frames-streamed/int := 0

  constructor .camera:

  /** Updates live MJPEG streaming telemetry after a frame write. */
  record-stream-frame byte-count/int fps-tenths/int -> none:
    last-frame-bytes = byte-count
    fps-x10 = fps-tenths
    frames-streamed++

  /** Returns a JSON-serializable snapshot of camera configuration & stats. */
  status-map -> Map:
    return {
      "ok": true,
      "sensor": camera.sensor.name,
      "framesize": camera.frame-size.name,
      "width": camera.frame-size.width,
      "height": camera.frame-size.height,
      "quality": camera.jpeg-quality,
      "brightness": brightness_,
      "contrast": contrast_,
      "saturation": saturation_,
      "vflip": vflip_,
      "hmirror": hmirror_,
      "colorbar": colorbar_,
      "aec": aec_,
      "agc": agc_,
      "awb": awb_,
      "flash": flash_,
      "flashSupported": flash-supported_,
      "streaming": streaming,
      "fps": fps-x10 / 10.0,
      "lastFrameBytes": last-frame-bytes,
      "framesStreamed": frames-streamed,
      "droppedFrames": camera.dropped-frames,
    }

  /**
  Validates and applies a control mutation (`var`/`val`), returning the updated
  $status-map.
  */
  apply-control key/string value/string -> Map:
    if key == "framesize":
      fs := FRAME-SIZES.get value.to-ascii-upper
      if not fs: throw "INVALID_ARGUMENT"
      camera.reconfigure
          --frame-size=fs
          --format=PIXEL-FORMAT-JPEG
          --jpeg-quality=camera.jpeg-quality
          --buffer-count=2
          --grab-latest=true
    else if key == "quality":
      q := int.parse value
      if not (4 <= q <= 63): throw "INVALID_ARGUMENT"
      camera.set-jpeg-quality q
    else if key == "brightness":
      level := int.parse value
      if not (-2 <= level <= 2): throw "INVALID_ARGUMENT"
      camera.sensor.set-brightness level
      brightness_ = level
    else if key == "contrast":
      level := int.parse value
      if not (-2 <= level <= 2): throw "INVALID_ARGUMENT"
      camera.sensor.set-contrast level
      contrast_ = level
    else if key == "saturation":
      level := int.parse value
      if not (-2 <= level <= 2): throw "INVALID_ARGUMENT"
      camera.sensor.set-saturation level
      saturation_ = level
    else if key == "vflip":
      flag := parse-bool_ value
      camera.sensor.set-vertical-flip flag
      vflip_ = flag
    else if key == "hmirror":
      flag := parse-bool_ value
      camera.sensor.set-horizontal-mirror flag
      hmirror_ = flag
    else if key == "colorbar":
      flag := parse-bool_ value
      camera.sensor.set-colorbar flag
      colorbar_ = flag
    else if key == "aec":
      flag := parse-bool_ value
      camera.sensor.set-auto-exposure flag
      aec_ = flag
    else if key == "agc":
      flag := parse-bool_ value
      camera.sensor.set-auto-gain flag
      agc_ = flag
    else if key == "awb":
      flag := parse-bool_ value
      camera.sensor.set-auto-white-balance flag
      awb_ = flag
    else if key == "flash":
      flag := parse-bool_ value
      err := catch: camera.set-flash-led flag
      if err == "UNSUPPORTED":
        flash-supported_ = false
        flash_ = false
      else if err != null:
        throw err
      else:
        flash_ = flag
    else:
      throw "INVALID_ARGUMENT"
    return status-map

  /**
  Captures a standalone JPEG still image, optionally strobing the onboard flash
  LED for 60 ms and restoring its prior state in `finally`.
  */
  capture-still --strobe-flash/bool=false -> ByteArray:
    prior-flash := flash_
    strobed := false
    try:
      if strobe-flash and not prior-flash:
        err := catch: camera.set-flash-led true
        if err == "UNSUPPORTED":
          flash-supported_ = false
        else if err != null:
          throw err
        else:
          strobed = true
          sleep --ms=60
      return camera.take-picture
    finally:
      if strobed:
        catch: camera.set-flash-led prior-flash

parse-bool_ value/string -> bool:
  lower := value.to-ascii-lower
  if lower == "1" or lower == "true" or lower == "on": return true
  if lower == "0" or lower == "false" or lower == "off": return false
  throw "INVALID_ARGUMENT"

/** Self-contained responsive dark-mode studio UI (zero external CDN requests). */
INDEX-HTML ::= """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>ESP32-CAM Web Studio</title>
<style>
  :root {
    --bg: #0f1115;
    --panel: #171a21;
    --border: #272c38;
    --text: #e6ebf2;
    --muted: #8f9ab0;
    --accent: #3b82f6;
    --accent-hover: #2563eb;
    --ok: #22c55e;
    --err: #ef4444;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
    background: var(--bg);
    color: var(--text);
  }
  header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    padding: 14px 20px;
    border-bottom: 1px solid var(--border);
    background: var(--panel);
  }
  header h1 { font-size: 1.05rem; margin: 0; font-weight: 600; }
  .stats { display: flex; flex-wrap: wrap; gap: 14px; font-size: 0.85rem; color: var(--muted); }
  .stats strong { color: var(--text); }
  .layout {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 320px;
    gap: 16px;
    padding: 16px;
    max-width: 1280px;
    margin: 0 auto;
  }
  @media (max-width: 860px) {
    .layout { grid-template-columns: 1fr; }
  }
  .viewer, .controls {
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 10px;
    padding: 14px;
  }
  .viewer img {
    width: 100%;
    height: auto;
    display: block;
    border-radius: 6px;
    background: #000;
    min-height: 240px;
    object-fit: contain;
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: 12px;
  }
  button, select {
    background: #222733;
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 6px;
    padding: 7px 12px;
    font-size: 0.88rem;
    cursor: pointer;
  }
  button.primary { background: var(--accent); border-color: var(--accent); }
  button.primary:hover { background: var(--accent-hover); }
  .group { margin-bottom: 14px; }
  .group label {
    display: flex;
    justify-content: space-between;
    font-size: 0.84rem;
    color: var(--muted);
    margin-bottom: 4px;
  }
  .group label span { color: var(--text); font-variant-numeric: tabular-nums; }
  input[type=range], select { width: 100%; }
  .toggles { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; margin-top: 8px; }
  .toggle {
    display: flex;
    align-items: center;
    gap: 6px;
    font-size: 0.84rem;
    background: #1d212b;
    padding: 6px 8px;
    border-radius: 6px;
    border: 1px solid var(--border);
  }
  #msg { font-size: 0.82rem; min-height: 1.2em; margin-top: 8px; color: var(--muted); }
  #msg.ok { color: var(--ok); }
  #msg.err { color: var(--err); }
</style>
</head>
<body>
<header>
  <h1>ESP32-CAM Web Studio</h1>
  <div class="stats">
    <span>Sensor: <strong id="st-sensor">--</strong></span>
    <span>Res: <strong id="st-res">--</strong></span>
    <span>FPS: <strong id="st-fps">0.0</strong></span>
    <span>Frame: <strong id="st-bytes">--</strong></span>
    <span>Drops: <strong id="st-drops">0</strong></span>
  </div>
</header>
<main class="layout">
  <section class="viewer">
    <img id="stream" alt="Live camera stream">
    <div class="actions">
      <button id="btn-stream" class="primary">Pause Stream</button>
      <button id="btn-snap">Snapshot</button>
      <button id="btn-flash-snap">Flash Snapshot</button>
    </div>
    <div id="msg"></div>
  </section>
  <aside class="controls">
    <div class="group">
      <label for="framesize">Resolution</label>
      <select id="framesize">
        <option value="QQVGA">QQVGA (160x120)</option>
        <option value="QVGA">QVGA (320x240)</option>
        <option value="CIF">CIF (400x296)</option>
        <option value="HVGA">HVGA (480x320)</option>
        <option value="VGA">VGA (640x480)</option>
        <option value="SVGA">SVGA (800x600)</option>
        <option value="XGA">XGA (1024x768)</option>
        <option value="HD">HD (1280x720)</option>
        <option value="SXGA">SXGA (1280x1024)</option>
        <option value="UXGA">UXGA (1600x1200)</option>
      </select>
    </div>
    <div class="group">
      <label for="quality">JPEG Quality (lower = better) <span id="v-quality">12</span></label>
      <input id="quality" type="range" min="4" max="63" value="12">
    </div>
    <div class="group">
      <label for="brightness">Brightness <span id="v-brightness">0</span></label>
      <input id="brightness" type="range" min="-2" max="2" value="0">
    </div>
    <div class="group">
      <label for="contrast">Contrast <span id="v-contrast">0</span></label>
      <input id="contrast" type="range" min="-2" max="2" value="0">
    </div>
    <div class="group">
      <label for="saturation">Saturation <span id="v-saturation">0</span></label>
      <input id="saturation" type="range" min="-2" max="2" value="0">
    </div>
    <div class="toggles">
      <label class="toggle"><input id="vflip" type="checkbox"> V-Flip</label>
      <label class="toggle"><input id="hmirror" type="checkbox"> H-Mirror</label>
      <label class="toggle"><input id="colorbar" type="checkbox"> Color Bars</label>
      <label class="toggle"><input id="flash" type="checkbox"> Flash LED</label>
      <label class="toggle"><input id="aec" type="checkbox" checked> Auto Exposure</label>
      <label class="toggle"><input id="agc" type="checkbox" checked> Auto Gain</label>
      <label class="toggle"><input id="awb" type="checkbox" checked> Auto WB</label>
    </div>
  </aside>
</main>
<script>
const params = new URLSearchParams(window.location.search);
const token = params.get('token');
function withToken(path) {
  if (!token) return path;
  const sep = path.includes('?') ? '&' : '?';
  return path + sep + 'token=' + encodeURIComponent(token);
}
const msgEl = document.getElementById('msg');
function setMsg(text, cls) {
  msgEl.textContent = text;
  msgEl.className = cls || '';
}
const streamEl = document.getElementById('stream');
let streaming = true;
function startStream() {
  streamEl.src = withToken('/stream?t=' + Date.now());
  streaming = true;
  document.getElementById('btn-stream').textContent = 'Pause Stream';
}
function stopStream() {
  streamEl.removeAttribute('src');
  streaming = false;
  document.getElementById('btn-stream').textContent = 'Resume Stream';
}
document.getElementById('btn-stream').addEventListener('click', () => {
  if (streaming) stopStream(); else startStream();
});
function downloadStill(strobe) {
  const url = withToken(strobe ? '/capture.jpg?flash=1&t=' + Date.now() : '/capture.jpg?t=' + Date.now());
  const a = document.createElement('a');
  a.href = url;
  a.download = 'esp32-cam-' + Date.now() + '.jpg';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setMsg(strobe ? 'Flash snapshot requested' : 'Snapshot requested', 'ok');
}
document.getElementById('btn-snap').addEventListener('click', () => downloadStill(false));
document.getElementById('btn-flash-snap').addEventListener('click', () => downloadStill(true));

function applyState(st) {
  if (!st || !st.ok) return;
  document.getElementById('st-sensor').textContent = st.sensor;
  document.getElementById('st-res').textContent = st.framesize + ' ' + st.width + 'x' + st.height;
  document.getElementById('st-fps').textContent = Number(st.fps).toFixed(1);
  document.getElementById('st-bytes').textContent = st.lastFrameBytes ? st.lastFrameBytes + ' B' : '--';
  document.getElementById('st-drops').textContent = st.droppedFrames;
  document.getElementById('framesize').value = st.framesize;
  ['quality', 'brightness', 'contrast', 'saturation'].forEach(k => {
    document.getElementById(k).value = st[k];
    document.getElementById('v-' + k).textContent = st[k];
  });
  ['vflip', 'hmirror', 'colorbar', 'flash', 'aec', 'agc', 'awb'].forEach(k => {
    document.getElementById(k).checked = !!st[k];
  });
  document.getElementById('flash').disabled = !st.flashSupported;
}

async function sendControl(key, val) {
  try {
    const res = await fetch(withToken('/api/control?var=' + encodeURIComponent(key) + '&val=' + encodeURIComponent(val)), { method: 'POST' });
    const data = await res.json();
    if (!res.ok || !data.ok) {
      setMsg('Error: ' + (data.error || res.status), 'err');
      return;
    }
    applyState(data);
    setMsg('Updated ' + key + ' = ' + val, 'ok');
  } catch (e) {
    setMsg('Request failed: ' + e, 'err');
  }
}

document.getElementById('framesize').addEventListener('change', e => sendControl('framesize', e.target.value));
['quality', 'brightness', 'contrast', 'saturation'].forEach(k => {
  const el = document.getElementById(k);
  el.addEventListener('input', () => { document.getElementById('v-' + k).textContent = el.value; });
  el.addEventListener('change', () => sendControl(k, el.value));
});
['vflip', 'hmirror', 'colorbar', 'flash', 'aec', 'agc', 'awb'].forEach(k => {
  document.getElementById(k).addEventListener('change', e => sendControl(k, e.target.checked ? '1' : '0'));
});

async function pollStatus() {
  try {
    const res = await fetch(withToken('/api/status'));
    if (res.ok) applyState(await res.json());
  } catch (_) {}
}

startStream();
pollStatus();
setInterval(pollStatus, 2000);
</script>
</body>
</html>
"""
