import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../shared/protocol.dart';
import '../shared/theme.dart';

/// Live drawing of one controller's state on the host dashboard.
class PadView extends StatelessWidget {
  const PadView({super.key, required this.frame, required this.color, this.wheel = false});

  final InputFrame frame;
  final Color color;
  final bool wheel;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(painter: _PadPainter(frame, color, wheel), size: Size.infinite);
  }
}

class _PadPainter extends CustomPainter {
  _PadPainter(this.f, this.color, this.wheel);

  final InputFrame f;
  final Color color;
  final bool wheel;

  bool _on(XAction a) => f.buttons & a.bit != 0;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final line = Paint()
      ..color = AppColors.line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final fillOn = Paint()..color = color;
    final fillOff = Paint()..color = AppColors.panelSoft;

    // Triggers
    void trigger(double x, int value, String label) {
      final r = Rect.fromLTWH(x, 2, w * 0.16, h * 0.09);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)), fillOff);
      final filled = Rect.fromLTWH(r.left, r.top, r.width * value / 255, r.height);
      canvas.drawRRect(RRect.fromRectAndRadius(filled, const Radius.circular(3)), fillOn);
      _text(canvas, label, r.center, 9, value > 128 ? Colors.black : AppColors.muted);
    }

    trigger(w * 0.04, f.lt, 'LT');
    trigger(w * 0.80, f.rt, 'RT');

    void pill(Rect r, bool on, String label) {
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)), on ? fillOn : fillOff);
      _text(canvas, label, r.center, 9, on ? Colors.black : AppColors.muted);
    }

    pill(Rect.fromLTWH(w * 0.22, 2, w * 0.14, h * 0.09), _on(XAction.lb), 'LB');
    pill(Rect.fromLTWH(w * 0.64, 2, w * 0.14, h * 0.09), _on(XAction.rb), 'RB');
    pill(Rect.fromLTWH(w * 0.36, h * 0.17, w * 0.09, h * 0.08), _on(XAction.back), '◀');
    pill(Rect.fromLTWH(w * 0.455, h * 0.17, w * 0.09, h * 0.08), _on(XAction.guide), '⊙');
    pill(Rect.fromLTWH(w * 0.55, h * 0.17, w * 0.09, h * 0.08), _on(XAction.start), '▶');

    // Sticks
    void stick(Offset c, double r, int x, int y, bool click) {
      canvas.drawCircle(c, r, line);
      if (click) canvas.drawCircle(c, r, Paint()..color = color.withValues(alpha: 0.25));
      final p = c + Offset(x / 32768 * r, -y / 32768 * r);
      canvas.drawCircle(p, r * 0.32, fillOn);
    }

    final sr = math.min(w * 0.11, h * 0.2);
    stick(Offset(w * 0.2, h * 0.45), sr, f.lx, f.ly, _on(XAction.ls));
    stick(Offset(w * 0.62, h * 0.72), sr, f.rx, f.ry, _on(XAction.rs));

    // D-pad
    final dc = Offset(w * 0.36, h * 0.72);
    final ds = sr * 0.55;
    void dpad(Offset o, bool on) => canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: dc + o, width: ds, height: ds), const Radius.circular(2)),
        on ? fillOn : fillOff);
    dpad(Offset(0, -ds), _on(XAction.up));
    dpad(Offset(0, ds), _on(XAction.down));
    dpad(Offset(-ds, 0), _on(XAction.left));
    dpad(Offset(ds, 0), _on(XAction.right));

    // Face buttons
    final fc = Offset(w * 0.83, h * 0.45);
    final fr = sr * 0.36;
    void face(Offset o, bool on, String l, Color c) {
      canvas.drawCircle(fc + o, fr, on ? (Paint()..color = c) : fillOff);
      _text(canvas, l, fc + o, 10, on ? Colors.black : AppColors.muted);
    }

    face(Offset(0, -fr * 2.1), _on(XAction.y), 'Y', const Color(0xFFF5C542));
    face(Offset(-fr * 2.1, 0), _on(XAction.x), 'X', const Color(0xFF4F8BFF));
    face(Offset(fr * 2.1, 0), _on(XAction.b), 'B', const Color(0xFFFF5A5A));
    face(Offset(0, fr * 2.1), _on(XAction.a), 'A', const Color(0xFF3DDC84));

    if (wheel) {
      // Steering bar along the bottom.
      final r = Rect.fromLTWH(w * 0.1, h * 0.94, w * 0.8, h * 0.05);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)), fillOff);
      final x = r.center.dx + f.lx / 32768 * r.width / 2;
      canvas.drawRect(Rect.fromLTRB(math.min(x, r.center.dx), r.top, math.max(x, r.center.dx), r.bottom), fillOn);
    }
  }

  void _text(Canvas c, String s, Offset center, double size, Color color) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: size, color: color, fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(_PadPainter old) => !old.f.sameStateAs(f) || old.color != color || old.wheel != wheel;
}
