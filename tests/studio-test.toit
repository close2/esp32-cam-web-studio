// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the LICENSE file.

import expect show *

import esp32-cam show *

import ..src.studio

class MockCapturePort implements CapturePort:
  started/bool := false
  closed/bool := false
  dropped-frames/int := 0
  next-frame/ByteArray := #[0xff, 0xd8, 0x01, 0x02, 0xff, 0xd9]

  start -> none:
    started = true

  stop -> none:
    started = false

  read-frame [block] -> any:
    return block.call next-frame 123_456

  close -> none:
    closed = true

class MockSensor implements Sensor:
  brightness/int := 0
  contrast/int := 0
  saturation/int := 0
  vflip/bool := false
  hmirror/bool := false
  colorbar/bool := false
  aec/bool := true
  agc/bool := true
  awb/bool := true
  quality/int := 12
  configured-size/FrameSize? := null

  name -> string: return "MOCK"
  i2c-address -> int: return 0x30
  init -> none:
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none:
    configured-size = frame-size
    quality = jpeg-quality
  pclk-invert -> bool: return false
  vsync-invert -> bool: return false
  href-invert -> bool: return false
  byte-swap format/int -> bool: return false
  byte-stride format/int -> int: return 1
  warmup-frames -> int: return 0
  set-jpeg-quality q/int -> none: quality = q
  set-vertical-flip e/bool -> none: vflip = e
  set-horizontal-mirror e/bool -> none: hmirror = e
  set-colorbar e/bool -> none: colorbar = e
  set-brightness l/int -> none: brightness = l
  set-contrast l/int -> none: contrast = l
  set-saturation l/int -> none: saturation = l
  set-auto-exposure e/bool -> none: aec = e
  set-auto-gain e/bool -> none: agc = e
  set-auto-white-balance e/bool -> none: awb = e
  power-down -> none:

main:
  test-http-parsing-and-auth
  test-controller-controls-and-still
  print "studio-test: PASS"

test-http-parsing-and-auth -> none:
  raw := "POST /api/control?var=framesize&val=SVGA HTTP/1.1\r\nHost: cam\r\nAuthorization: Bearer secret123\r\n\r\n"
  req := parse-http-request raw "secret123"
  expect-not-null req
  expect-equals "POST" req.method
  expect-equals "/api/control" req.path
  expect-equals "framesize" req.query-params["var"]
  expect-equals "SVGA" req.query-params["val"]
  expect req.authorized

  bad := parse-http-request raw "other-token"
  expect-not-null bad
  expect-not bad.authorized

  q-raw := "GET /stream?token=my%20tok HTTP/1.1\r\nHost: cam\r\n\r\n"
  q-req := parse-http-request q-raw "my tok"
  expect-not-null q-req
  expect q-req.authorized
  expect-equals "/stream" q-req.path

  expect-null (parse-http-request "DELETE / HTTP/1.1\r\n\r\n")
  expect-null (parse-http-request "GET / HTTP/1.1\r\nHost: cam\r\n")

test-controller-controls-and-still -> none:
  sensor := MockSensor
  port := MockCapturePort
  // Use a host-valid PinConfig without hardware resources (mocked sensor & capture port).
  pins := PinConfig
      --data=[1, 2, 3, 4, 5, 6, 7, 8]
      --pclk=9
      --vsync=10
      --href=11
      --siod=12
      --sioc=13
  camera := Camera
      --pins=pins
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --buffer-count=2
      --sensor=sensor
      --port-factory=(:: | _ _ _ _ | port)
  controller := StudioController camera
  try:
    st := controller.status-map
    expect-equals true st["ok"]
    expect-equals "MOCK" st["sensor"]
    expect-equals "VGA" st["framesize"]
    expect-equals 12 st["quality"]

    st = controller.apply-control "framesize" "svga"
    expect-equals "SVGA" st["framesize"]
    expect-equals FRAMESIZE-SVGA sensor.configured-size

    st = controller.apply-control "quality" "18"
    expect-equals 18 st["quality"]
    expect-equals 18 sensor.quality

    st = controller.apply-control "brightness" "2"
    expect-equals 2 st["brightness"]
    expect-equals 2 sensor.brightness

    st = controller.apply-control "colorbar" "1"
    expect-equals true st["colorbar"]
    expect sensor.colorbar

    st = controller.apply-control "vflip" "true"
    expect-equals true st["vflip"]
    expect sensor.vflip

    // Mock pins omit flash-led; controller must handle UNSUPPORTED gracefully.
    st = controller.apply-control "flash" "1"
    expect-equals false st["flash"]
    expect-equals false st["flashSupported"]

    expect-throw "INVALID_ARGUMENT": controller.apply-control "framesize" "BOGUS"
    expect-throw "INVALID_ARGUMENT": controller.apply-control "brightness" "9"
    expect-throw "INVALID_ARGUMENT": controller.apply-control "unknown" "1"

    controller.record-stream-frame 4321 125
    st = controller.status-map
    expect-equals 4321 st["lastFrameBytes"]
    expect-equals 12.5 st["fps"]
    expect-equals 1 st["framesStreamed"]

    still := controller.capture-still --strobe-flash=true
    expect-equals port.next-frame still
  finally:
    camera.close
