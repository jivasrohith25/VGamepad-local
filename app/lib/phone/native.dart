import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// One orientation sample from the phone (degrees).
class TiltSample {
  const TiltSample(this.steer, this.pitch, this.fused);
  final double steer;
  final double pitch;
  final bool fused; // gyroscope-fused (smooth) vs accelerometer only
}

/// Thin wrapper over the Kotlin bridge in MainActivity.
class NativeBridge {
  static const _ch = MethodChannel('vcontroller/native');
  static const _tilt = EventChannel('vcontroller/tilt');

  static Stream<TiltSample>? _tiltStream;

  static Stream<TiltSample> tilt() {
    return _tiltStream ??= _tilt.receiveBroadcastStream().map((e) {
      final l = (e as List).cast<num>();
      return TiltSample(l[0].toDouble(), l[1].toDouble(), l[2] > 0.5);
    }).asBroadcastStream();
  }

  static Future<void> vibrate(int ms, {int amplitude = -1}) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('vibrate', {'ms': ms, 'amplitude': amplitude});
    } catch (_) {}
  }

  static Future<void> cancelVibration() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('cancelVibration');
    } catch (_) {}
  }

  static Future<void> keepAwake(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('keepAwake', {'on': on});
    } catch (_) {}
  }

  static Future<void> multicastLock(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('multicastLock', {'on': on});
    } catch (_) {}
  }

  static Future<List<String>> broadcastAddresses() async {
    if (!Platform.isAndroid) return const [];
    try {
      final r = await _ch.invokeMethod<List<Object?>>('broadcastAddresses');
      return [for (final a in r ?? const []) a.toString()];
    } catch (_) {
      return const [];
    }
  }

  static Future<Map<String, Object?>> deviceInfo() async {
    if (!Platform.isAndroid) {
      return {'model': Platform.localHostname, 'filesDir': Directory.systemTemp.path, 'sensor': 'none'};
    }
    try {
      final r = await _ch.invokeMethod<Map<Object?, Object?>>('deviceInfo');
      return {for (final e in (r ?? const {}).entries) e.key.toString(): e.value};
    } catch (_) {
      return {'model': 'Android', 'filesDir': Directory.systemTemp.path, 'sensor': 'none'};
    }
  }
}
