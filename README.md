<div align="center">
  <h1>🎮 WWE 2K25 Phone Controller System</h1>
  <p><strong>Transform your smartphone into a low-latency, high-performance controller for WWE 2K25 over local WiFi.</strong></p>
  
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)
  [![Node.js](https://img.shields.io/badge/Node.js-LTS-green.svg)](https://nodejs.org/)
  [![Platform](https://img.shields.io/badge/Platform-Windows-lightgrey.svg)]()
</div>

<hr />

## ✨ Features

- **Low-Latency Gameplay**: Utilizes lightweight WebSockets and UDP for near-instant input transmission.
- **Virtual Gamepad Emulation**: Native integration with ViGEmBus driver to appear as authentic Xbox 360 controllers to the PC (Players 1 & 2).
- **Multi-Player Support**: Supports up to 6 players simultaneously (Players 1-2 via Gamepad, Players 3-6 via Keyboard).
- **Hassle-Free Pairing**: Auto-connect via a PC Dashboard QR code or direct copy-link (No IP typing required).
- **Real-time Dashboard**: Monitor all connected devices, latency, and live input feeds directly from the host PC.
- **Customizable Layouts**: Save and load custom remap profiles and control layouts dynamically.

## 📁 Architecture

- `server.js`: Node backend handling HTTP, WebSockets, UDP, driver integration, and application state.
- `controller.html`: The mobile PWA/web UI that receives user input.
- `dashboard.html`: Host PC monitoring UI.
- `.bat` Scripts: One-click convenient launcher and terminator to manage ports and processes.

## 🚀 Getting Started

### Prerequisites
1. **Node.js (LTS)** installed on your Windows PC.
2. **ViGEmBus Driver** installed (for P1/P2 Gamepad support). Download from [ViGEmBus GitHub Releases](https://github.com/ViGEm/ViGEmBus/releases).

### Installation

1. **Clone the repository:**
   ```bash
   git clone https://github.com/yourusername/wwe2k25-phone-controller.git
   cd wwe2k25-phone-controller
   ```
2. **Install dependencies:**
   ```bash
   npm install
   ```
3. **Optional Modules (For extended support):**
   - For gamepad support: `npm install vigemclient` (or `vgamepad`)
   - For P3-P6 keyboard fallback support: `npm install robotjs` (requires C++ build tools & Python)

### Usage

**Quick Start:**
Double-click `start-controller.bat`. This automatically handles stale ports, launches the server, and opens the dashboard.

**Manual Start:**
```bash
node server.js
```

**Pairing your Phone:**
1. Once running, the dashboard opens at `http://localhost:3002/dashboard`.
2. Scan the **QR Code** shown on the screen using your phone's camera.
3. Your phone will auto-connect to the server—you're ready to play!

## ⚙️ Network & Ports
Ensure both your PC and phone are on the **same WiFi network**. The server binds to the following ports:
- **3000**: WebSocket (Real-time signaling)
- **3001**: UDP (Low-latency input data)
- **3002**: HTTP (Static files and dashboard UI)

## 🛠 Troubleshooting

* **Windows Firewall:** Ensure Node.js has network access. If phones fail to connect, manually allow TCP `3000`, TCP `3002`, and UDP `3001` in your firewall settings.
* **Driver Errors:** You must run the `.bat` file or PowerShell as Administrator if you encounter permission issues connecting to the ViGEmBus virtual gamepad.
* **robotjs Installation Fails:** Ensure you have Python and Visual Studio C++ Build Tools installed, which are required for `node-gyp` to compile native dependencies on Windows.

## 📄 License
This project is licensed under the [MIT License](LICENSE).
