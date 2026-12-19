// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the LICENSE file.

/**
Interactive browser studio for `esp32-cam` over Wi-Fi:

- `GET /` — self-contained dark-mode control UI.
- `GET /stream` — zero-copy `multipart/x-mixed-replace` MJPEG live stream.
- `GET /api/status` — JSON camera configuration and live FPS/drop telemetry.
- `GET|POST /api/control?var=<k>&val=<v>` — live resolution, JPEG quality,
  ISP controls, and flash LED updates while streaming.
- `GET /capture.jpg` (`?flash=1`) — standalone JPEG still download.

Security note: Plain HTTP intended for trusted local LANs. Set $AUTH-TOKEN to
require `Authorization: Bearer <token>` or `?token=<token>` on all endpoints.
*/

import encoding.json
import net
import net.wifi

import esp32-cam show *

import .src.studio

// Select the preset matching your board:
PINS ::= PinConfig.AI-THINKER
// PINS ::= PinConfig.XIAO-ESP32S3
// PINS ::= PinConfig.ESP32S3-EYE
// PINS ::= PinConfig.FREENOVE-ESP32S3
// PINS ::= PinConfig.WROVER-KIT

PORT ::= 8080
BOUNDARY ::= "frame"
MAX-REQUEST-BYTES ::= 4096
IO-TIMEOUT-MS ::= 5_000
MAX-CONCURRENT-CLIENTS ::= 4

/** Optional bearer/query token required when non-null. */
AUTH-TOKEN/string? ::= null

/** Optional explicit Wi-Fi credentials; leave empty to use `net.open`. */
WIFI-SSID ::= ""
WIFI-PASSWORD ::= ""

active-clients/int := 0

main:
  camera := Camera
      --pins=PINS
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --buffer-count=2
      --grab-latest=true
  controller := StudioController camera
  try:
    camera.start
    // Wi-Fi associations drop (AP roaming, DTIM/power-save hiccups, ...).
    // Keep the camera running and simply re-open the network and
    // listener instead of letting the whole program exit.
    while true:
      exception := catch --trace:
        run-server_ controller
      print "ESP32-CAM Web Studio: network lost ($exception); retrying in 2s"
      sleep --ms=2_000
  finally:
    camera.close

run-server_ controller/StudioController -> none:
  network := WIFI-SSID == ""
      ? net.open
      : (wifi.open --ssid=WIFI-SSID --password=WIFI-PASSWORD)
  try:
    server := network.tcp-listen PORT
    try:
      suffix := AUTH-TOKEN != null ? "/?token=<AUTH-TOKEN>" : "/"
      print "ESP32-CAM Web Studio listening on http://$network.address:$PORT$suffix"
      // WORKAROUND(toitlang/toit#3451): `accept` may return null on a spurious
      // wake-up (empty backlog), so null does not mean the listener was closed:
      // keep waiting. Revert to `while socket := server.accept:` once fixed.
      while true:
        socket := server.accept
        if not socket: continue
        client := socket
        if active-clients >= MAX-CONCURRENT-CLIENTS:
          send-text_ client 503 "Service Unavailable" "Busy"
          catch: client.close
          continue
        active-clients++
        task::
          try:
            catch --trace:
              serve-client client controller
          finally:
            critical-do --no-respect-deadline:
              active-clients--
    finally:
      server.close
  finally:
    network.close

read-raw-request_ reader/any -> string?:
  buf := ""
  with-timeout --ms=IO-TIMEOUT-MS:
    while buf.size < MAX-REQUEST-BYTES:
      chunk := reader.read
      if not chunk: break
      buf += chunk.to-string-non-throwing
      if (buf.index-of "\r\n\r\n") >= 0 or (buf.index-of "\n\n") >= 0:
        break
  return buf == "" ? null : buf

send-response_ socket/any status/int reason/string content-type/string body/any --extra-headers/string="" -> none:
  body-bytes := body is ByteArray ? (body as ByteArray) : (body as string).to-byte-array
  with-timeout --ms=IO-TIMEOUT-MS:
    socket.out.write "HTTP/1.1 $status $reason\r\nContent-Type: $content-type\r\nContent-Length: $body-bytes.size\r\nCache-Control: no-cache\r\n$(extra-headers)Connection: close\r\n\r\n"
    socket.out.write body-bytes --flush=true

send-text_ socket/any status/int reason/string text/string -> none:
  catch:
    send-response_ socket status reason "text/plain; charset=utf-8" text

send-json_ socket/any status/int reason/string payload/Map -> none:
  send-response_ socket status reason "application/json" (json.encode payload)

serve-client socket/any controller/StudioController -> none:
  claimed-stream := false
  try:
    socket.no-delay = true
    socket.keep-alive = true

    raw := read-raw-request_ socket.in
    if not raw: return
    req := parse-http-request raw AUTH-TOKEN
    if not req:
      send-text_ socket 400 "Bad Request" "Bad Request"
      return
    if not req.authorized:
      send-text_ socket 401 "Unauthorized" "Unauthorized"
      return

    if req.path == "/" or req.path == "/index.html":
      send-response_ socket 200 "OK" "text/html; charset=utf-8" INDEX-HTML
      return

    if req.path == "/api/status":
      send-json_ socket 200 "OK" controller.status-map
      return

    if req.path == "/api/control":
      var-name := req.query-params.get "var"
      val := req.query-params.get "val"
      if var-name is not string or val is not string:
        send-json_ socket 400 "Bad Request" {"ok": false, "error": "Missing var or val"}
        return
      err := catch:
        updated := controller.apply-control var-name val
        send-json_ socket 200 "OK" updated
      if err != null:
        send-json_ socket 400 "Bad Request" {"ok": false, "error": "$err"}
      return

    if req.path == "/capture.jpg":
      strobe := (req.query-params.get "flash") == "1"
      err := catch:
        jpeg := controller.capture-still --strobe-flash=strobe
        send-response_ socket 200 "OK" "image/jpeg" jpeg
            --extra-headers="Content-Disposition: inline; filename=\"esp32-cam.jpg\"\r\n"
      if err != null:
        send-json_ socket 500 "Internal Server Error" {"ok": false, "error": "$err"}
      return

    if req.path == "/stream":
      if controller.streaming:
        send-text_ socket 503 "Service Unavailable" "Stream busy"
        return
      controller.streaming = true
      claimed-stream = true
      serve-mjpeg-stream_ socket controller
      return

    send-text_ socket 404 "Not Found" "Not Found"
  finally:
    critical-do --no-respect-deadline:
      if claimed-stream:
        controller.streaming = false
        controller.fps-x10 = 0
      catch: socket.close

serve-mjpeg-stream_ socket/any controller/StudioController -> none:
  out := socket.out
  with-timeout --ms=IO-TIMEOUT-MS:
    out.write "HTTP/1.1 200 OK\r\n"
    out.write "Content-Type: multipart/x-mixed-replace; boundary=$BOUNDARY\r\n"
    out.write "Cache-Control: no-cache\r\n"
    out.write "Connection: close\r\n\r\n"

  frames := 0
  fps-x10 := 0
  window-start := Time.monotonic-us
  capture-timeout := Duration --ms=IO-TIMEOUT-MS
  while true:
    frame-bytes := 0
    controller.camera.capture --timeout=capture-timeout: | frame/Frame |
      frame-bytes = frame.bytes.size
      with-timeout --ms=IO-TIMEOUT-MS:
        out.write "--$BOUNDARY\r\nContent-Type: image/jpeg\r\nContent-Length: $frame.bytes.size\r\n\r\n"
        out.write frame.bytes
        out.write "\r\n" --flush=true

    frames++
    elapsed := Time.monotonic-us - window-start
    if elapsed >= 2_000_000:
      fps-x10 = (frames * 10_000_000) / elapsed
      frames = 0
      window-start = Time.monotonic-us
    controller.record-stream-frame frame-bytes fps-x10

    // Yield briefly so concurrent /api/control and /capture.jpg calls acquire capture-mutex_.
    sleep --ms=1
