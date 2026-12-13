import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../shared/protocol.dart';
import '../shared/steering.dart';
import '../shared/theme.dart';

/// Colors for face buttons so they read like a familiar controller.
Color faceColor(XAction a) {
  switch (a) {
    case XAction.a:
      return const Color(0xFF3DDC84);
    case XAction.b:
      return const Color(0xFFFF5A5A);
    case XAction.x:
      return const Color(0xFF4F8BFF);
    case XAction.y:
      return const Color(0xFFF5C542);
    default:
      return AppColors.text;
  }
}

BoxDecoration controlDecoration({required bool pressed, required Color accent, double radius = 12, bool round = false}) {
  return BoxDecoration(
    color: pressed ? accent.withValues(alpha: 0.32) : const Color(0xCC1A1E23),
    borderRadius: round ? null : BorderRadius.circular(radius),
    shape: round ? BoxShape.circle : BoxShape.rectangle,
    border: Border.all(color: pressed ? accent : const Color(0xFF3A424B), width: pressed ? 2 : 1.2),
  );
}

/// Multi-touch safe button built on raw pointer events.
class PadButton extends StatefulWidget {
  const PadButton({
    super.key,
    required this.label,
    required this.action,
    required this.accent,
    required this.onChanged,
    this.round = false,
  });

  final String label;
  final XAction action;
  final Color accent;
  final bool round;
  final ValueChanged<bool> onChanged;

  @override
  State<PadButton> createState() => _PadButtonState();
}

class _PadButtonState extends State<PadButton> {
  final Set<int> _pointers = {};

  void _down(PointerEvent e) {
    final was = _pointers.isNotEmpty;
    _pointers.add(e.pointer);
    if (!was) {
      setState(() {});
      widget.onChanged(true);
    }
  }

  void _up(PointerEvent e) {
    if (!_pointers.remove(e.pointer)) return;
    if (_pointers.isEmpty) {
      setState(() {});
      widget.onChanged(false);
    }
  }

  @override
  void dispose() {
    if (_pointers.isNotEmpty) widget.onChanged(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pressed = _pointers.isNotEmpty;
    final face = faceColor(widget.action);
    final isFace = face != AppColors.text;
    final color = isFace ? face : widget.accent;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerUp: _up,
      onPointerCancel: _up,
      child: Container(
        decoration: controlDecoration(pressed: pressed, accent: color, round: widget.round),
        alignment: Alignment.center,
        child: FittedBox(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Text(
              widget.label,
              style: TextStyle(
                color: isFace ? face : (pressed ? Colors.white : AppColors.text),
                fontWeight: FontWeight.w700,
                fontSize: 18,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Analog stick. Reports x right / y down in -1..1 after the radial deadzone.
class StickControl extends StatefulWidget {
  const StickControl({
    super.key,
    required this.accent,
    required this.onChanged,
    this.deadzone = 0.08,
    this.floating = false,
    this.label = '',
  });

  final Color accent;
  final ValueChanged<Offset> onChanged;
  final double deadzone;
  final bool floating;
  final String label;

  @override
  State<StickControl> createState() => _StickControlState();
}

class _StickControlState extends State<StickControl> {
  int? _pointer;
  Offset _origin = Offset.zero;
  Offset _knob = Offset.zero; // normalized, before deadzone

  void _update(Offset local, Size size) {
    final r = size.shortestSide / 2 * 0.78;
    final center = widget.floating ? _origin : size.center(Offset.zero);
    var d = (local - center) / r;
    if (d.distance > 1) d = d / d.distance;
    _knob = d;
    final (x, y) = applyRadialDeadzone(d.dx, d.dy, widget.deadzone);
    widget.onChanged(Offset(x, y));
    setState(() {});
  }

  void _release() {
    _pointer = null;
    _knob = Offset.zero;
    widget.onChanged(Offset.zero);
    setState(() {});
  }

  @override
  void dispose() {
    if (_pointer != null) widget.onChanged(Offset.zero);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      final active = _pointer != null;
      final r = size.shortestSide / 2 * 0.78;
      final center = widget.floating && active ? _origin : size.center(Offset.zero);
      final knobR = size.shortestSide * 0.2;
      final knobPos = center + _knob * r;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          _pointer = e.pointer;
          _origin = e.localPosition;
          _update(e.localPosition, size);
        },
        onPointerMove: (e) {
          if (e.pointer == _pointer) _update(e.localPosition, size);
        },
        onPointerUp: (e) {
          if (e.pointer == _pointer) _release();
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) _release();
        },
        child: CustomPaint(
          painter: _StickPainter(center, r, knobPos, knobR, active, widget.accent, widget.label),
          size: size,
        ),
      );
    });
  }
}

class _StickPainter extends CustomPainter {
  _StickPainter(this.center, this.r, this.knob, this.knobR, this.active, this.accent, this.label);
  final Offset center, knob;
  final double r, knobR;
  final bool active;
  final Color accent;
  final String label;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(center, r + knobR * 0.4, Paint()..color = const Color(0x881A1E23));
    canvas.drawCircle(
        center,
        r + knobR * 0.4,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = active ? accent : const Color(0xFF3A424B));
    canvas.drawCircle(knob, knobR, Paint()..color = active ? accent : const Color(0xFF5B6570));
    if (label.isNotEmpty && !active) {
      final tp = TextPainter(
        text: TextSpan(text: label, style: const TextStyle(color: AppColors.muted, fontSize: 11)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy + r + knobR * 0.45 - tp.height - 2));
    }
  }

  @override
  bool shouldRepaint(_StickPainter o) => o.knob != knob || o.active != active || o.center != center || o.accent != accent;
}

/// 8-way D-pad. Reports an XUSB d-pad bitmask.
class DpadControl extends StatefulWidget {
  const DpadControl({super.key, required this.accent, required this.onChanged});
  final Color accent;
  final ValueChanged<int> onChanged;

  @override
  State<DpadControl> createState() => _DpadControlState();
}

class _DpadControlState extends State<DpadControl> {
  int? _pointer;
  int _mask = 0;

  void _set(int m) {
    if (m == _mask) return;
    _mask = m;
    widget.onChanged(m);
    setState(() {});
  }

  int _maskFor(Offset local, Size size) {
    final d = local - size.center(Offset.zero);
    if (d.distance < size.shortestSide * 0.12) return 0;
    final a = math.atan2(d.dy, d.dx) * 180 / math.pi; // 0 = right, 90 = down
    var m = 0;
    if (a > -67.5 && a < 67.5) m |= XAction.right.bit;
    if (a > 22.5 && a < 157.5) m |= XAction.down.bit;
    if (a > 112.5 || a < -112.5) m |= XAction.left.bit;
    if (a > -157.5 && a < -22.5) m |= XAction.up.bit;
    return m;
  }

  @override
  void dispose() {
    if (_mask != 0) widget.onChanged(0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          _pointer = e.pointer;
          _set(_maskFor(e.localPosition, size));
        },
        onPointerMove: (e) {
          if (e.pointer == _pointer) _set(_maskFor(e.localPosition, size));
        },
        onPointerUp: (e) {
          if (e.pointer == _pointer) {
            _pointer = null;
            _set(0);
          }
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) {
            _pointer = null;
            _set(0);
          }
        },
        child: CustomPaint(painter: _DpadPainter(_mask, widget.accent), size: size),
      );
    });
  }
}

class _DpadPainter extends CustomPainter {
  _DpadPainter(this.mask, this.accent);
  final int mask;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final arm = s * 0.34;
    final thick = s * 0.32;
    void arm_(Offset dir, int bit, IconData icon) {
      final on = mask & bit != 0;
      final center = c + dir * (arm * 0.85);
      final rect = Rect.fromCenter(center: center, width: dir.dx != 0 ? arm : thick, height: dir.dy != 0 ? arm : thick);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6)),
          Paint()..color = on ? accent.withValues(alpha: 0.5) : const Color(0xCC1A1E23));
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(6)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = on ? 2 : 1.2
            ..color = on ? accent : const Color(0xFF3A424B));
      final tp = TextPainter(
        text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(fontSize: thick * 0.6, fontFamily: icon.fontFamily, color: AppColors.muted)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
    }

    arm_(const Offset(0, -1), XAction.up.bit, Icons.arrow_drop_up);
    arm_(const Offset(0, 1), XAction.down.bit, Icons.arrow_drop_down);
    arm_(const Offset(-1, 0), XAction.left.bit, Icons.arrow_left);
    arm_(const Offset(1, 0), XAction.right.bit, Icons.arrow_right);
  }

  @override
  bool shouldRepaint(_DpadPainter o) => o.mask != mask || o.accent != accent;
}

/// Vertical pedal. Analog: travel follows the finger (bottom = 0, top = full),
/// starting at 40% on first touch so a tap still accelerates. Digital: full.
class PedalControl extends StatefulWidget {
  const PedalControl({
    super.key,
    required this.label,
    required this.accent,
    required this.onChanged,
    this.analog = true,
    this.externalValue,
  });

  final String label;
  final Color accent;
  final ValueChanged<double> onChanged;
  final bool analog;

  /// Shown when the pedal is driven by tilt instead of touch.
  final double? externalValue;

  @override
  State<PedalControl> createState() => _PedalControlState();
}

class _PedalControlState extends State<PedalControl> {
  int? _pointer;
  double _value = 0;
  double _startY = 0;
  double _startValue = 0;

  void _set(double v) {
    v = v.clamp(0.0, 1.0);
    if ((v - _value).abs() < 0.002 && v != 0 && v != 1) return;
    _value = v;
    widget.onChanged(v);
    setState(() {});
  }

  @override
  void dispose() {
    if (_value != 0) widget.onChanged(0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final h = c.maxHeight;
      final shown = _pointer == null && widget.externalValue != null ? widget.externalValue! : _value;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          _pointer = e.pointer;
          if (!widget.analog) {
            _set(1);
            return;
          }
          // Position-based with a floor so the first touch already does something.
          final fromBottom = 1 - (e.localPosition.dy / h);
          _startY = e.localPosition.dy;
          _startValue = math.max(0.4, fromBottom);
          _set(_startValue);
        },
        onPointerMove: (e) {
          if (e.pointer != _pointer || !widget.analog) return;
          final delta = (_startY - e.localPosition.dy) / (h * 0.7);
          _set(_startValue + delta);
        },
        onPointerUp: (e) {
          if (e.pointer == _pointer) {
            _pointer = null;
            _set(0);
          }
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) {
            _pointer = null;
            _set(0);
          }
        },
        child: Container(
          decoration: controlDecoration(pressed: shown > 0, accent: widget.accent, radius: 14),
          clipBehavior: Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            Align(
              alignment: Alignment.bottomCenter,
              child: FractionallySizedBox(
                heightFactor: shown,
                widthFactor: 1,
                child: Container(color: widget.accent.withValues(alpha: 0.45)),
              ),
            ),
            for (var i = 1; i < 5; i++)
              Positioned(
                left: 10,
                right: 10,
                bottom: h * i / 5,
                child: Container(height: 1, color: const Color(0x33FFFFFF)),
              ),
            Center(
              child: RotatedBox(
                quarterTurns: 3,
                child: Text(widget.label.toUpperCase(),
                    style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 3, color: AppColors.text)),
              ),
            ),
            Positioned(
              top: 6,
              left: 0,
              right: 0,
              child: Text('${(shown * 100).round()}%',
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: AppColors.muted)),
            ),
          ]),
        ),
      );
    });
  }
}

/// Steering wheel. Shows [rotation] (degrees). In touch mode the user drags
/// around the rim; reports the accumulated angle via [onTouchAngle] and
/// null on release.
class WheelControl extends StatefulWidget {
  const WheelControl({
    super.key,
    required this.rotation,
    required this.accent,
    this.touchEnabled = false,
    this.maxAngle = 135,
    this.onTouchAngle,
    this.onDoubleTap,
    this.caption = '',
  });

  final double rotation;
  final Color accent;
  final bool touchEnabled;
  final double maxAngle;
  final ValueChanged<double?>? onTouchAngle;
  final VoidCallback? onDoubleTap;
  final String caption;

  @override
  State<WheelControl> createState() => _WheelControlState();
}

class _WheelControlState extends State<WheelControl> {
  int? _pointer;
  double _angle = 0;
  double _lastPointerAngle = 0;
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);

  double _pointerAngle(Offset local, Size size) {
    final d = local - size.center(Offset.zero);
    return math.atan2(d.dx, -d.dy) * 180 / math.pi; // 0 = top, clockwise positive
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          final now = DateTime.now();
          if (now.difference(_lastTap) < const Duration(milliseconds: 300)) widget.onDoubleTap?.call();
          _lastTap = now;
          if (!widget.touchEnabled || _pointer != null) return;
          _pointer = e.pointer;
          _lastPointerAngle = _pointerAngle(e.localPosition, size);
        },
        onPointerMove: (e) {
          if (e.pointer != _pointer) return;
          final a = _pointerAngle(e.localPosition, size);
          _angle = (_angle + wrapDegrees(a - _lastPointerAngle)).clamp(-widget.maxAngle, widget.maxAngle);
          _lastPointerAngle = a;
          widget.onTouchAngle?.call(_angle);
        },
        onPointerUp: (e) {
          if (e.pointer != _pointer) return;
          _pointer = null;
          _angle = 0;
          widget.onTouchAngle?.call(null);
        },
        onPointerCancel: (e) {
          if (e.pointer != _pointer) return;
          _pointer = null;
          _angle = 0;
          widget.onTouchAngle?.call(null);
        },
        child: CustomPaint(painter: _WheelPainter(widget.rotation, widget.accent, widget.caption), size: size),
      );
    });
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.rotation, this.accent, this.caption);
  final double rotation;
  final Color accent;
  final String caption;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 * 0.95;
    final rim = r * 0.13;

    // Arc showing the steering amount.
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = accent;
    final sweep = rotation.clamp(-180.0, 180.0) * math.pi / 180;
    canvas.drawArc(Rect.fromCircle(center: c, radius: r + 6), -math.pi / 2, sweep, false, arcPaint);

    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(rotation * math.pi / 180);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = rim
      ..color = const Color(0xFF2A2F36);
    canvas.drawCircle(Offset.zero, r - rim / 2, rimPaint);
    canvas.drawCircle(
        Offset.zero,
        r - rim / 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = const Color(0xFF4A535E));

    final spoke = Paint()
      ..strokeWidth = rim * 0.7
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF242930);
    for (final a in [math.pi / 2, -math.pi / 2, math.pi]) {
      canvas.drawLine(Offset.zero, Offset(math.cos(a), math.sin(a)) * (r - rim), spoke);
    }
    canvas.drawCircle(Offset.zero, r * 0.22, Paint()..color = const Color(0xFF1C2026));
    canvas.drawCircle(
        Offset.zero,
        r * 0.22,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = accent.withValues(alpha: 0.7)
          ..strokeWidth = 2);
    // Top-dead-center marker.
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(0, -(r - rim / 2)), width: rim * 0.5, height: rim),
            const Radius.circular(3)),
        Paint()..color = accent);
    canvas.restore();

    if (caption.isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(text: caption, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c + Offset(-tp.width / 2, r * 0.32));
    }
  }

  @override
  bool shouldRepaint(_WheelPainter o) => o.rotation != rotation || o.accent != accent || o.caption != caption;
}
