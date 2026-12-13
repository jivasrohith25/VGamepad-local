import '../shared/protocol.dart';
import '../shared/steering.dart';

enum ControlKind { button, stick, dpad, pedal, wheel }

enum PlayMode {
  gamepad('Gamepad'),
  wheel('Racing wheel');

  const PlayMode(this.label);
  final String label;

  static PlayMode parse(Object? v) => v == 'wheel' ? PlayMode.wheel : PlayMode.gamepad;
}

/// Built-in definition of one on-screen control. Positions are fractions of
/// the screen (center point); sizes are fractions of the screen height.
class ControlDef {
  const ControlDef(this.id, this.kind, this.label, this.x, this.y, this.w, this.h,
      {this.action = XAction.none, this.round = false});

  final String id;
  final ControlKind kind;
  final String label;
  final double x, y, w, h;
  final XAction action;
  final bool round;

  bool get remappable => kind == ControlKind.button || kind == ControlKind.pedal;
}

const List<ControlDef> gamepadDefs = [
  ControlDef('lt', ControlKind.button, 'LT', 0.08, 0.10, 0.26, 0.13, action: XAction.lt),
  ControlDef('lb', ControlKind.button, 'LB', 0.25, 0.10, 0.26, 0.13, action: XAction.lb),
  ControlDef('rb', ControlKind.button, 'RB', 0.75, 0.10, 0.26, 0.13, action: XAction.rb),
  ControlDef('rt', ControlKind.button, 'RT', 0.92, 0.10, 0.26, 0.13, action: XAction.rt),
  ControlDef('back', ControlKind.button, 'Back', 0.40, 0.18, 0.17, 0.10, action: XAction.back),
  ControlDef('guide', ControlKind.button, 'Guide', 0.50, 0.19, 0.12, 0.12, action: XAction.guide, round: true),
  ControlDef('start', ControlKind.button, 'Start', 0.60, 0.18, 0.17, 0.10, action: XAction.start),
  ControlDef('lstick', ControlKind.stick, 'Left stick', 0.17, 0.52, 0.42, 0.42),
  ControlDef('dpad', ControlKind.dpad, 'D-pad', 0.35, 0.79, 0.34, 0.34),
  ControlDef('rstick', ControlKind.stick, 'Right stick', 0.64, 0.75, 0.36, 0.36),
  ControlDef('y', ControlKind.button, 'Y', 0.86, 0.33, 0.17, 0.17, action: XAction.y, round: true),
  ControlDef('x', ControlKind.button, 'X', 0.78, 0.51, 0.17, 0.17, action: XAction.x, round: true),
  ControlDef('b', ControlKind.button, 'B', 0.94, 0.51, 0.17, 0.17, action: XAction.b, round: true),
  ControlDef('a', ControlKind.button, 'A', 0.86, 0.69, 0.17, 0.17, action: XAction.a, round: true),
  ControlDef('ls', ControlKind.button, 'LS', 0.06, 0.90, 0.14, 0.11, action: XAction.ls),
  ControlDef('rs', ControlKind.button, 'RS', 0.50, 0.92, 0.14, 0.11, action: XAction.rs),
];

const List<ControlDef> wheelDefs = [
  ControlDef('wheel', ControlKind.wheel, 'Wheel', 0.50, 0.61, 0.72, 0.72),
  ControlDef('brake', ControlKind.pedal, 'Brake', 0.08, 0.62, 0.24, 0.66, action: XAction.lt),
  ControlDef('gas', ControlKind.pedal, 'Gas', 0.92, 0.62, 0.24, 0.66, action: XAction.rt),
  ControlDef('gearDown', ControlKind.button, 'Gear −', 0.22, 0.42, 0.22, 0.17, action: XAction.lb),
  ControlDef('gearUp', ControlKind.button, 'Gear +', 0.78, 0.42, 0.22, 0.17, action: XAction.rb),
  ControlDef('boost', ControlKind.button, 'Boost', 0.22, 0.76, 0.22, 0.17, action: XAction.x),
  ControlDef('handbrake', ControlKind.button, 'Handbrake', 0.78, 0.76, 0.22, 0.17, action: XAction.a),
  ControlDef('camera', ControlKind.button, 'Camera', 0.24, 0.10, 0.22, 0.12, action: XAction.y),
  ControlDef('lookBack', ControlKind.button, 'Look back', 0.76, 0.10, 0.22, 0.12, action: XAction.rs),
  ControlDef('back', ControlKind.button, 'Back', 0.38, 0.15, 0.15, 0.10, action: XAction.back),
  ControlDef('reset', ControlKind.button, 'Reset', 0.50, 0.15, 0.15, 0.10, action: XAction.b),
  ControlDef('start', ControlKind.button, 'Start', 0.62, 0.15, 0.15, 0.10, action: XAction.start),
];

List<ControlDef> defsFor(PlayMode m) => m == PlayMode.wheel ? wheelDefs : gamepadDefs;

/// User adjustments to one control.
class ControlConfig {
  ControlConfig({required this.x, required this.y, this.scale = 1, required this.action, this.visible = true});

  double x, y, scale;
  XAction action;
  bool visible;

  factory ControlConfig.of(ControlDef d) => ControlConfig(x: d.x, y: d.y, action: d.action);

  Map<String, Object?> toJson() => {'x': x, 'y': y, 'scale': scale, 'action': action.name, 'visible': visible};

  static ControlConfig fromJson(Object? raw, ControlDef d) {
    final c = ControlConfig.of(d);
    if (raw is! Map) return c;
    double n(Object? v, double fb, double lo, double hi) => v is num && v.isFinite ? v.toDouble().clamp(lo, hi) : fb;
    c.x = n(raw['x'], d.x, 0, 1);
    c.y = n(raw['y'], d.y, 0, 1);
    c.scale = n(raw['scale'], 1, 0.5, 2.0);
    if (d.remappable) c.action = XAction.parse(raw['action'], d.action);
    c.visible = raw['visible'] != false;
    return c;
  }
}

enum SteerSource { tilt, touch }

enum PedalMode { analog, digital }

/// Everything the user can tune for one play mode.
class ControllerLayout {
  ControllerLayout(this.mode)
      : controls = {for (final d in defsFor(mode)) d.id: ControlConfig.of(d)},
        steering = mode == PlayMode.wheel
            ? const SteeringConfig(range: 40)
            : const SteeringConfig(range: 28, deadzone: 2.5);

  final PlayMode mode;
  final Map<String, ControlConfig> controls;
  double opacity = 0.85;
  bool haptics = true;
  bool rumble = true;
  double stickDeadzone = 0.08;
  bool floatingSticks = false;
  SteeringConfig steering;

  // Gamepad mode: tilt steering drives the left stick X axis when enabled.
  bool tiltSteer = false;

  // Wheel mode.
  SteerSource steerSource = SteerSource.tilt;
  double touchLock = 270; // total wheel rotation lock-to-lock in touch mode
  PedalMode pedalMode = PedalMode.analog;
  bool tiltPedals = false;
  double tiltPedalRange = 25;

  List<ControlDef> get defs => defsFor(mode);

  ControlConfig config(String id) => controls[id]!;

  void resetControl(String id) {
    final d = defs.firstWhere((d) => d.id == id);
    controls[id] = ControlConfig.of(d);
  }

  void resetPositions() {
    for (final d in defs) {
      controls[d.id] = ControlConfig.of(d);
    }
  }

  Map<String, Object?> toJson() => {
        'v': 1,
        'mode': mode.name,
        'controls': {for (final e in controls.entries) e.key: e.value.toJson()},
        'opacity': opacity,
        'haptics': haptics,
        'rumble': rumble,
        'stickDeadzone': stickDeadzone,
        'floatingSticks': floatingSticks,
        'steering': steering.toJson(),
        'tiltSteer': tiltSteer,
        'steerSource': steerSource.name,
        'touchLock': touchLock,
        'pedalMode': pedalMode.name,
        'tiltPedals': tiltPedals,
        'tiltPedalRange': tiltPedalRange,
      };

  static ControllerLayout fromJson(PlayMode mode, Object? raw) {
    final l = ControllerLayout(mode);
    if (raw is! Map) return l;
    final controls = raw['controls'];
    for (final d in l.defs) {
      l.controls[d.id] = ControlConfig.fromJson(controls is Map ? controls[d.id] : null, d);
    }
    double n(String k, double fb, double lo, double hi) {
      final v = raw[k];
      return v is num && v.isFinite ? v.toDouble().clamp(lo, hi) : fb;
    }

    l.opacity = n('opacity', l.opacity, 0.2, 1);
    l.haptics = raw['haptics'] != false;
    l.rumble = raw['rumble'] != false;
    l.stickDeadzone = n('stickDeadzone', l.stickDeadzone, 0, 0.4);
    l.floatingSticks = raw['floatingSticks'] == true;
    if (raw['steering'] is Map) l.steering = SteeringConfig.fromJson(raw['steering']);
    l.tiltSteer = raw['tiltSteer'] == true;
    l.steerSource = raw['steerSource'] == 'touch' ? SteerSource.touch : SteerSource.tilt;
    l.touchLock = n('touchLock', l.touchLock, 90, 900);
    l.pedalMode = raw['pedalMode'] == 'digital' ? PedalMode.digital : PedalMode.analog;
    l.tiltPedals = raw['tiltPedals'] == true;
    l.tiltPedalRange = n('tiltPedalRange', l.tiltPedalRange, 8, 60);
    return l;
  }

  ControllerLayout clone() => fromJson(mode, toJson());
}
