import 'dart:math' as math;

/// Tunable steering response. Shared by tilt steering in gamepad mode and the
/// racing wheel. Angles are in degrees.
class SteeringConfig {
  const SteeringConfig({
    this.range = 40,
    this.deadzone = 1.5,
    this.curve = 1.0,
    this.smoothing = 0.25,
    this.invert = false,
    this.antiDeadzone = 0.0,
  });

  /// Physical rotation (each way) that produces full lock.
  final double range;

  /// Rotation ignored around center.
  final double deadzone;

  /// Response exponent: 1 = linear, >1 = finer control near center,
  /// <1 = more aggressive near center.
  final double curve;

  /// Exponential smoothing 0 (raw) .. 0.9 (very smooth).
  final double smoothing;

  final bool invert;

  /// Minimum output once outside the deadzone. Many games apply their own
  /// inner deadzone; this jumps past it so small turns still register.
  final double antiDeadzone;

  static const double minRange = 10, maxRange = 120;
  static const double maxDeadzone = 12;
  static const double minCurve = 0.4, maxCurve = 3.0;
  static const double maxSmoothing = 0.9;
  static const double maxAntiDeadzone = 0.35;

  SteeringConfig copyWith({
    double? range,
    double? deadzone,
    double? curve,
    double? smoothing,
    bool? invert,
    double? antiDeadzone,
  }) =>
      SteeringConfig(
        range: range ?? this.range,
        deadzone: deadzone ?? this.deadzone,
        curve: curve ?? this.curve,
        smoothing: smoothing ?? this.smoothing,
        invert: invert ?? this.invert,
        antiDeadzone: antiDeadzone ?? this.antiDeadzone,
      );

  Map<String, Object?> toJson() => {
        'range': range,
        'deadzone': deadzone,
        'curve': curve,
        'smoothing': smoothing,
        'invert': invert,
        'antiDeadzone': antiDeadzone,
      };

  static SteeringConfig fromJson(Object? raw) {
    final j = raw is Map ? raw : const {};
    double n(String k, double d, double lo, double hi) {
      final v = j[k];
      final x = v is num ? v.toDouble() : d;
      return x.isFinite ? x.clamp(lo, hi) : d;
    }

    const d = SteeringConfig();
    return SteeringConfig(
      range: n('range', d.range, minRange, maxRange),
      deadzone: n('deadzone', d.deadzone, 0, maxDeadzone),
      curve: n('curve', d.curve, minCurve, maxCurve),
      smoothing: n('smoothing', d.smoothing, 0, maxSmoothing),
      invert: j['invert'] == true,
      antiDeadzone: n('antiDeadzone', d.antiDeadzone, 0, maxAntiDeadzone),
    );
  }
}

/// Maps an angle (degrees from calibrated center, right positive) to a
/// steering value in -1..1 without smoothing.
double steeringFromAngle(double angle, SteeringConfig c) {
  if (!angle.isFinite) return 0;
  var a = c.invert ? -angle : angle;
  final mag = a.abs();
  if (mag <= c.deadzone) return 0;
  final span = math.max(0.5, c.range - c.deadzone);
  var t = ((mag - c.deadzone) / span).clamp(0.0, 1.0);
  t = math.pow(t, c.curve).toDouble();
  if (c.antiDeadzone > 0) t = c.antiDeadzone + (1 - c.antiDeadzone) * t;
  return a.sign * t.clamp(0.0, 1.0);
}

/// Wraps an angle difference into -180..180.
double wrapDegrees(double a) {
  var x = (a + 180) % 360;
  if (x < 0) x += 360;
  return x - 180;
}

/// Stateful filter: calibration offset + response curve + smoothing.
class SteeringFilter {
  SteeringFilter(this.config);

  SteeringConfig config;
  double center = 0;
  double _value = 0;
  double _lastRaw = 0;

  double get value => _value;
  double get lastAngle => _lastRaw;

  void calibrate(double currentAngle) {
    center = currentAngle;
    _value = 0;
  }

  /// Feeds a raw angle; returns smoothed steering in -1..1.
  double update(double rawAngle) {
    _lastRaw = wrapDegrees(rawAngle - center);
    final target = steeringFromAngle(_lastRaw, config);
    final a = config.smoothing.clamp(0.0, SteeringConfig.maxSmoothing);
    _value = _value * a + target * (1 - a);
    if (_value.abs() < 0.0005) _value = 0;
    return _value;
  }

  void reset() => _value = 0;
}

/// Converts a stick deflection with a radial deadzone (0..0.5) into a
/// rescaled vector so output still reaches full range.
(double, double) applyRadialDeadzone(double x, double y, double deadzone) {
  final mag = math.sqrt(x * x + y * y);
  if (mag <= deadzone || mag == 0) return (0, 0);
  final clamped = math.min(1.0, mag);
  final scaled = (clamped - deadzone) / (1 - deadzone);
  return (x / mag * scaled, y / mag * scaled);
}
