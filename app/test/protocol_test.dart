import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vcontroller/host/button_hold.dart';
import 'package:vcontroller/phone/layout.dart';
import 'package:vcontroller/shared/protocol.dart';
import 'package:vcontroller/shared/steering.dart';

void main() {
  group('InputFrame', () {
    test('round-trips through the 24-byte wire format', () {
      final f = InputFrame.fromNormalized(
        slot: 3,
        token: 0xDEADBEEF,
        seq: 42,
        buttons: XAction.a.bit | XAction.up.bit | XAction.rb.bit,
        lt: 0.5,
        rt: 1,
        lx: -1,
        ly: 1,
        rx: 0.25,
        ry: -0.25,
      );
      final bytes = f.encode();
      expect(bytes.length, InputFrame.byteLength);
      final d = InputFrame.decode(bytes)!;
      expect(d.slot, 3);
      expect(d.token, 0xDEADBEEF);
      expect(d.seq, 42);
      expect(d.buttons, XAction.a.bit | XAction.up.bit | XAction.rb.bit);
      expect(d.lt, 128);
      expect(d.rt, 255);
      expect(d.lx, -32768);
      expect(d.ly, 32767);
      expect(d.rx, (0.25 * 32767).round());
      expect(d.sameStateAs(f), isTrue);
    });

    test('rejects garbage, wrong magic, wrong length and bad slots', () {
      expect(InputFrame.decode(Uint8List(10)), isNull);
      expect(InputFrame.decode(Uint8List(24)), isNull);
      final ok = InputFrame(slot: 1, token: 1, seq: 1).encode();
      final badSlot = Uint8List.fromList(ok)..[3] = 9;
      expect(InputFrame.decode(badSlot), isNull);
      final badVersion = Uint8List.fromList(ok)..[2] = 99;
      expect(InputFrame.decode(badVersion), isNull);
    });

    test('clamps NaN and out-of-range axes', () {
      final f = InputFrame.fromNormalized(
          slot: 1, token: 1, seq: 1, buttons: 0, lt: double.nan, rt: 5, lx: 3, ly: double.nan, rx: -9, ry: 0);
      expect(f.lt, 0);
      expect(f.rt, 255);
      expect(f.lx, 32767);
      expect(f.ly, 0);
      expect(f.rx, -32768);
    });
  });

  test('sequence comparison survives 32-bit wrap-around', () {
    expect(isNewerSeq(2, 1), isTrue);
    expect(isNewerSeq(1, 2), isFalse);
    expect(isNewerSeq(1, 1), isFalse);
    expect(isNewerSeq(0, 0xFFFFFFFF), isTrue);
    expect(isNewerSeq(0xFFFFFFFF, 0), isFalse);
  });

  test('control messages are newline-delimited JSON', () {
    final bytes = encodeMessage({'t': 'join', 'slot': 2});
    final line = String.fromCharCodes(bytes);
    expect(line.endsWith('\n'), isTrue);
    expect(decodeMessage(line.trim()), {'t': 'join', 'slot': 2});
    expect(decodeMessage('not json'), isNull);
    expect(decodeMessage('{"no_type":1}'), isNull);
  });

  group('steering', () {
    const c = SteeringConfig(range: 40, deadzone: 2, curve: 1, smoothing: 0);

    test('deadzone, linear range and full lock', () {
      expect(steeringFromAngle(1.5, c), 0);
      expect(steeringFromAngle(-2, c), 0);
      expect(steeringFromAngle(21, c), closeTo(0.5, 1e-9));
      expect(steeringFromAngle(-21, c), closeTo(-0.5, 1e-9));
      expect(steeringFromAngle(40, c), 1);
      expect(steeringFromAngle(80, c), 1);
      expect(steeringFromAngle(double.nan, c), 0);
    });

    test('invert, curve and anti-deadzone', () {
      expect(steeringFromAngle(21, c.copyWith(invert: true)), closeTo(-0.5, 1e-9));
      expect(steeringFromAngle(21, c.copyWith(curve: 2)), closeTo(0.25, 1e-9));
      expect(steeringFromAngle(2.01, c.copyWith(antiDeadzone: 0.2)), closeTo(0.2, 1e-3));
    });

    test('filter calibrates to the current angle and wraps past 180', () {
      final f = SteeringFilter(c);
      f.calibrate(170);
      expect(f.update(170), 0);
      // 170 -> -170 is a 20 degree clockwise turn, not -340.
      expect(f.update(-170), closeTo(steeringFromAngle(20, c), 1e-9));
    });

    test('smoothing converges toward the target', () {
      final f = SteeringFilter(c.copyWith(smoothing: 0.5));
      f.update(40);
      expect(f.value, closeTo(0.5, 1e-9));
      for (var i = 0; i < 30; i++) {
        f.update(40);
      }
      expect(f.value, closeTo(1, 1e-6));
    });

    test('config JSON clamps hostile values', () {
      final s = SteeringConfig.fromJson({'range': 9999, 'deadzone': -4, 'curve': 'x', 'smoothing': 5, 'invert': true});
      expect(s.range, SteeringConfig.maxRange);
      expect(s.deadzone, 0);
      expect(s.curve, 1.0);
      expect(s.smoothing, SteeringConfig.maxSmoothing);
      expect(s.invert, isTrue);
    });

    test('radial deadzone rescales to full range', () {
      expect(applyRadialDeadzone(0.05, 0, 0.1), (0.0, 0.0));
      final (x, y) = applyRadialDeadzone(1, 0, 0.1);
      expect(x, closeTo(1, 1e-9));
      expect(y, 0);
      final (hx, _) = applyRadialDeadzone(0.55, 0, 0.1);
      expect(hx, closeTo(0.5, 1e-9));
    });
  });

  group('min hold', () {
    test('a 5 ms tap is held for 35 ms', () {
      final f = MinHoldFilter();
      final t0 = DateTime(2026);
      expect(f.apply(XAction.a.bit, t0).$1, XAction.a.bit);
      final (mask, recheck) = f.apply(0, t0.add(const Duration(milliseconds: 5)));
      expect(mask, XAction.a.bit);
      expect(recheck, const Duration(milliseconds: 30));
      final (later, none) = f.apply(0, t0.add(const Duration(milliseconds: 36)));
      expect(later, 0);
      expect(none, isNull);
    });

    test('long presses release immediately', () {
      final f = MinHoldFilter();
      final t0 = DateTime(2026);
      f.apply(XAction.b.bit, t0);
      expect(f.apply(0, t0.add(const Duration(milliseconds: 200))).$1, 0);
    });
  });

  group('layout', () {
    test('JSON round trip keeps edits and sanitizes input', () {
      final l = ControllerLayout(PlayMode.wheel)
        ..opacity = 0.5
        ..steerSource = SteerSource.touch
        ..tiltPedals = true;
      l.config('gas').action = XAction.a;
      l.config('handbrake').x = 0.3;
      final back = ControllerLayout.fromJson(PlayMode.wheel, l.toJson());
      expect(back.opacity, 0.5);
      expect(back.steerSource, SteerSource.touch);
      expect(back.tiltPedals, isTrue);
      expect(back.config('gas').action, XAction.a);
      expect(back.config('handbrake').x, 0.3);

      final hostile = ControllerLayout.fromJson(PlayMode.gamepad, {
        'opacity': 50,
        'controls': {
          'a': {'x': -5, 'scale': 100, 'action': 'nonsense'},
          'lstick': {'action': 'a'},
        },
      });
      expect(hostile.opacity, 1);
      expect(hostile.config('a').x, 0);
      expect(hostile.config('a').scale, 2);
      expect(hostile.config('a').action, XAction.a);
      expect(hostile.controls.keys.toSet(), gamepadDefs.map((d) => d.id).toSet());
    });

    test('every control id is unique per mode', () {
      for (final m in PlayMode.values) {
        final ids = defsFor(m).map((d) => d.id).toList();
        expect(ids.toSet().length, ids.length, reason: m.name);
      }
    });
  });
}
