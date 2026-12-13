# VController

Turn Android phones into **Xbox 360 controllers and racing wheels** for Windows games, over Wi-Fi.
No browser and no web server: a native **Android app (.apk)** talks directly to a native **Windows host (.exe)**,
which creates virtual Xbox 360 pads through the ViGEmBus driver. Games see real XInput controllers.

## What's in the box

| | Phone app (`VController.apk`) | PC host (`VController.exe`) |
|---|---|---|
| Role | The controller in your hands | Turns phones into virtual Xbox 360 pads |
| Pairing | Finds PCs on the Wi-Fi automatically, or type the IP | Shows LAN addresses, optional 4-digit PIN |
| Live view | Ping, player slot, Xbox player number | Every player's sticks/buttons/triggers, ping, packet rate |

### Gamepad mode
- Full Xbox layout: two analog sticks, D-pad (8-way), A/B/X/Y, LB/RB, LT/RT, Back/Start/Guide, LS/RS clicks
- True multi-touch, so you can steer and press buttons at the same time
- **Tilt steering** on the left stick X axis (toggle in the in-game menu). Touching the stick overrides the tilt
- Stick deadzone and floating sticks (the stick centers where your thumb lands)

### Racing wheel mode
- Big on-screen wheel that turns with the phone
- **Tilt steering** uses Android's gyroscope-fused orientation sensor (game rotation vector), so it is smooth and has no magnetic drift. Phones without a gyroscope fall back to gravity or accelerometer
- Works in either landscape direction. Steering is measured as rotation around the screen, so holding the phone tilted back still steers correctly
- **Drag-the-wheel** touch steering, with an adjustable lock-to-lock angle (90°–900°)
- **Analog pedals**: slide your thumb for partial throttle or brake (sent as analog LT/RT). An on/off mode is also available
- Optional **tilt pedals**: lean the phone forward to accelerate, back to brake
- Gear −/+, handbrake, boost, camera, look back, reset, Back, Start. Every button can be remapped
- Double-tap the wheel, or press the ⊙ button, to re-center

### Steering tuning (both modes)
Range (tilt angle for full lock), deadzone, smoothing, response curve (aggressive / linear / precise), anti-deadzone
(gets past a game's own inner deadzone) and invert. A live meter shows the output while you adjust.

### Layouts & profiles
- **Edit layout**: drag any control, resize it, remap it to any Xbox action, or hide it
- Opacity, press vibration and game rumble switches
- Layouts are saved on the phone for each mode
- **Shared profiles**: save a layout to the PC by name. Any player can load it, and the host lists and deletes them

### Reliability
- Input goes over UDP as a 24-byte binary frame at up to 125 Hz. Control messages go over TCP
- Session token per join, so stray packets can't drive someone else's controller
- Out-of-order and duplicate packets are discarded
- **Fail-safe**: if a phone's input stops for 0.9 s, the host releases every button and centers the sticks. Nothing stays stuck
- Quick taps are held for at least 35 ms so games never miss them
- If Wi-Fi drops mid-game, the phone reconnects and rejoins the same slot. The host keeps the virtual pad plugged in (configurable), so the game doesn't lose the controller
- **Force feedback**: game rumble is forwarded to the phone's vibration motor
- Up to **8 players**. Windows shows the first 4 as Xbox player 1–4 through XInput

## Setup

1. **PC:** install the [ViGEmBus driver](https://github.com/nefarius/ViGEmBus/releases/latest) once.
2. **PC:** run `dist\VController-Host\VController.exe`. Keep the whole folder together, because it needs `ViGEmClient.dll`
   and `data\`. Allow it through Windows Firewall when asked, or click **Allow firewall** in the app.
3. **Phone:** install `dist\VController.apk`. You may need to enable "install unknown apps".
4. Put both devices on the same Wi-Fi and open the app. The PC appears in the list; tap it, pick a slot and a mode, then **Join**.

Ports: TCP 39500 (control), UDP 39501 (input), UDP 39502 (discovery).

## Building

Requirements: Flutter (stable), Visual Studio with the C++ desktop workload, Android SDK, and JDK 17 or newer.

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1 -Test
```

The script selects a JDK 17+ for Gradle, runs the tests, and writes `dist\VController.apk` and `dist\VController-Host\`.
To build one target only: `cd app; flutter build windows` or `flutter build apk`.

## Project layout

```
app/                      Flutter project (one codebase → two native apps)
  lib/main.dart           Windows → host UI, Android → phone UI
  lib/shared/             wire protocol, steering math, theme
  lib/host/               ViGEm FFI binding, server (discovery/TCP/UDP), dashboard
  lib/phone/              discovery + client, controls, wheel, layout editor, settings
  android/.../MainActivity.kt   sensors, vibration, keep-awake (no third-party plugins)
  windows/vigem/ViGEmClient.dll bundled next to the exe
  test/                   protocol, steering, min-hold, layout, and loopback server tests
legacy/                   the old browser/Node.js version, kept for reference
```

## License

MIT. See [LICENSE](LICENSE). ViGEmClient is © Nefarius Software Solutions, MIT licensed.
