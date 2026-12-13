import 'dart:io';

import 'package:flutter/material.dart';

import 'host/host_app.dart';
import 'phone/phone_app.dart';

/// One codebase, two native apps:
///  * Windows build -> VController Host (virtual Xbox controllers via ViGEmBus)
///  * Android build -> VController phone controller (gamepad + racing wheel)
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(Platform.isWindows ? const HostApp() : const PhoneApp());
}
