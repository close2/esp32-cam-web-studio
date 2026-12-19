# esp32-cam-web-studio

An interactive, self-contained browser studio for `esp32-cam` over Wi-Fi (zero external CDN requests):

- **`GET /`** — responsive dark-mode studio UI with live video, telemetry bar, sliders, toggles, and snapshot buttons.
- **`GET /stream`** — zero-copy `multipart/x-mixed-replace` MJPEG stream (yields between frames so live control requests remain responsive without restarting the stream).
- **`GET /api/status`** — JSON configuration and live FPS/drop telemetry.
- **`GET|POST /api/control?var=<k>&val=<v>`** — live resolution (`QQVGA..UXGA`), JPEG quality (`4..63`), brightness/contrast/saturation (`-2..2`), flip/mirror/color bars, AEC/AGC/AWB, and flash LED control.
- **`GET /capture.jpg`** (`?flash=1`) — standalone JPEG still capture with optional flash strobe.

## Security

This demo serves plain HTTP intended for trusted local LANs. Set `AUTH-TOKEN` in [`main.toit`](main.toit) to require `Authorization: Bearer <token>` or `?token=<token>` on every endpoint.

## Run

Edit `PINS`, `WIFI-SSID` / `WIFI-PASSWORD` (leave empty to use `net.open`), and optional `AUTH-TOKEN` at the top of [`main.toit`](main.toit), then run:

```bash
jag run main.toit
```

Open the printed `http://<device-ip>:8080/` URL in your browser.

## Host Unit Tests

```bash
toit run --project-root . tests/studio-test.toit
```

## Firmware

This demo needs a Toit firmware with `esp32.dvp` (ESP-IDF 6.1.1, `CONFIG_TOIT_ENABLE_DVP=y`; for the AI-Thinker ESP32-CAM use an `esp32-spiram` envelope). Most of that is not yet in an official Toit release. Which pull requests are required, how to build the firmware, and what to migrate once they are merged is tracked in [close2/toit-pending-changes](https://github.com/close2/toit-pending-changes).

The server loop skips a spurious `null` from `ServerSocket.accept` (`if not socket: continue`); this is only needed until [toitlang/toit#3451](https://github.com/toitlang/toit/pull/3451) is released. The AI-Thinker firmware image is larger than the default app partition, so flash with a custom partition table (see `docs/firmware.md` in the tracking repo).

## Dependencies

`esp32-cam` is pinned by `package.lock` to [close2/toit-cam](https://github.com/close2/toit-cam) `v0.1.1` (declared by URL in `package.yaml`; the package is not in the registry, so `toit pkg install` with a package name will not find it).
