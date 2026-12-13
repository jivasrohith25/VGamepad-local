# VController project context

## Product

A Windows local-network phone controller. A native Android app is the controller (gamepad or racing wheel);
a native Windows app is the host that turns each phone into a virtual Xbox 360 pad through ViGEmBus.
The original browser + Node.js version lives in `legacy/` and is no longer used.

## Architecture

- `app/` is one Flutter project. `lib/main.dart` picks the host UI on Windows and the phone UI on Android.
- There are no Flutter plugins. This machine has no Developer Mode / symlink support, which plugin builds need.
  Android-only features go through `MainActivity.kt` via the `vcontroller/native` MethodChannel and the
  `vcontroller/tilt` EventChannel. The host uses `dart:ffi` + `package:ffi` (pure Dart) to call `ViGEmClient.dll`.
- Host persistence: `%APPDATA%\VController\host_settings.json` and `profiles.json`.
- Phone persistence: `vcontroller_settings.json` in the app's private files directory.

## Protocol (`lib/shared/protocol.dart`)

- Discovery: phone broadcasts `VCTRL_DISCOVER_1` to UDP 39502 (255.255.255.255 + subnet broadcasts);
  host replies with JSON `{vctrl, name, tcp, udp, pin, players, max}`.
- Control: TCP 39500, newline-delimited JSON, field `t` is the type.
  Phone → host: hello, join{slot,name,mode,pin}, leave, ping{ts,rtt}, profiles_get, profile_save, profile_load, profile_delete.
  Host → phone: welcome, host, lobby{slots}, joined{slot,token,xbox}, xbox, pong, rumble{l,s,ms?}, error{msg,code}, info, kicked, profiles, profile.
- Input: UDP 39501, 24-byte little-endian frame: 'VC', version, slot, token u32, seq u32, XUSB buttons u16,
  LT u8, RT u8, LX/LY/RX/RY i16 (XInput convention, Y up positive). Sent on change, plus a 100 ms keep-alive.
- Host rules: token must match the joined slot, seq must be newer (wrap-safe), 35 ms minimum button hold,
  0.9 s stall watchdog releases all controls, TCP close frees the slot, and the pad stays plugged for
  `unplugDelaySeconds` so a reconnect keeps the Xbox index.

## Steering

`MainActivity` turns the game-rotation-vector (or gravity/accelerometer) "up" vector into screen
coordinates for the current display rotation, then emits `steer = atan2(-sx, sy)` (degrees, right positive)
and `pitch`. `SteeringFilter` applies calibration (center), wrap-around, deadzone, range, curve,
anti-deadzone and exponential smoothing. Wheel mode sends steering on left stick X and pedals on LT/RT.

## Build

`build.ps1` at the repo root. Gradle 9 needs JDK 17+; the user's JAVA_HOME points to JDK 11, so the
script picks JDK 21 for the build. Outputs go to `dist/`.

## Ideas not done yet

- DualShock 4 output option (ViGEm supports DS4 targets) for games that prefer PlayStation prompts
- Camera QR pairing as an alternative to discovery
- Custom launcher icon
- Gyro aiming (gyro → right stick) for shooters
- Macro buttons / turbo
