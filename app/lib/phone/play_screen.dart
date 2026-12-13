import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shared/protocol.dart';
import '../shared/steering.dart';
import '../shared/theme.dart';
import 'client.dart';
import 'controls.dart';
import 'layout.dart';
import 'native.dart';
import 'settings_sheet.dart';

class PlayScreen extends StatefulWidget {
  const PlayScreen({
    super.key,
    required this.client,
    required this.layout,
    required this.onSave,
    required this.sensorKind,
  });

  final ControllerClient client;
  final ControllerLayout layout;
  final ValueChanged<ControllerLayout> onSave;
  final String sensorKind;

  @override
  State<PlayScreen> createState() => _PlayScreenState();
}

class _PlayScreenState extends State<PlayScreen> {
  late ControllerLayout layout = widget.layout;
  ControllerClient get client => widget.client;

  // Live input state.
  final Map<String, bool> _pressed = {};
  final Map<String, double> _pedals = {};
  final Map<String, Offset> _sticks = {};
  int _dpad = 0;
  double? _touchWheelAngle;

  // Tilt.
  StreamSubscription<TiltSample>? _tiltSub;
  late final SteeringFilter _steer = SteeringFilter(layout.steering);
  TiltSample? _lastTilt;
  double _pitchCenter = 0;
  bool _needsCalibration = true;
  double _steerOut = 0;
  double _tiltGas = 0, _tiltBrake = 0;
  double _lastVisual = 0;

  Timer? _ticker;
  Timer? _rumbleTimer;
  StreamSubscription<ClientEvent>? _eventSub;

  bool _editing = false;
  String? _selected;
  bool _panelAtBottom = false;
  String? _toast;
  Timer? _toastTimer;

  Color get accent => Color(slotColor(client.slot ?? 1));

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    NativeBridge.keepAwake(true);
    _ticker = Timer.periodic(const Duration(milliseconds: 8), (_) => _tick());
    _eventSub = client.events.listen(_onEvent);
    client.addListener(_onClient);
    _syncTilt();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _rumbleTimer?.cancel();
    _toastTimer?.cancel();
    _tiltSub?.cancel();
    _eventSub?.cancel();
    client.removeListener(_onClient);
    NativeBridge.cancelVibration();
    NativeBridge.keepAwake(false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _onClient() {
    if (mounted) setState(() {});
  }

  void _onEvent(ClientEvent e) {
    switch (e) {
      case RumbleEvent(:final large, :final small, :final ms):
        _rumble(large, small, ms);
      case MessageEvent(:final text):
        _showToast(text);
      case ProfileEvent(:final name, :final mode, layout: final raw):
        if (PlayMode.parse(mode) != layout.mode) {
          _showToast('"$name" is a ${PlayMode.parse(mode).label} profile');
          return;
        }
        _applyLayout(ControllerLayout.fromJson(layout.mode, raw));
        _showToast('Loaded profile "$name"');
      case KickedEvent():
        break; // handled by the lobby
    }
  }

  void _rumble(int large, int small, int? ms) {
    _rumbleTimer?.cancel();
    if (!layout.rumble && ms == null) return;
    final strength = large > small ? large : small;
    if (strength == 0) {
      NativeBridge.cancelVibration();
      return;
    }
    if (ms != null) {
      NativeBridge.vibrate(ms, amplitude: strength);
      return;
    }
    // Games hold motor values until they change, so keep buzzing.
    NativeBridge.vibrate(1000, amplitude: strength);
    _rumbleTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
      NativeBridge.vibrate(1000, amplitude: strength);
    });
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  void _applyLayout(ControllerLayout next) {
    setState(() {
      layout = next;
      _steer.config = layout.steering;
    });
    widget.onSave(layout);
    _syncTilt();
  }

  void _layoutChanged() {
    _steer.config = layout.steering;
    widget.onSave(layout);
    _syncTilt();
    setState(() {});
  }

  // ------------------------------------------------------------------- tilt

  bool get _wantsTilt => layout.mode == PlayMode.wheel
      ? layout.steerSource == SteerSource.tilt || layout.tiltPedals
      : layout.tiltSteer;

  void _syncTilt() {
    if (_wantsTilt && _tiltSub == null) {
      _needsCalibration = true;
      _tiltSub = NativeBridge.tilt().listen(_onTilt, onError: (_) {
        _showToast('This phone has no motion sensor');
      });
    } else if (!_wantsTilt && _tiltSub != null) {
      _tiltSub?.cancel();
      _tiltSub = null;
      _steer.reset();
      _steerOut = 0;
      _tiltGas = _tiltBrake = 0;
    }
  }

  void _onTilt(TiltSample s) {
    _lastTilt = s;
    if (_needsCalibration) {
      _needsCalibration = false;
      _steer.calibrate(s.steer);
      _pitchCenter = s.pitch;
    }
    _steerOut = _steer.update(s.steer);
    if (layout.tiltPedals) {
      final d = (s.pitch - _pitchCenter) / layout.tiltPedalRange;
      _tiltGas = d > 0.08 ? ((d - 0.08) / 0.92).clamp(0.0, 1.0) : 0;
      _tiltBrake = d < -0.08 ? ((-d - 0.08) / 0.92).clamp(0.0, 1.0) : 0;
    } else {
      _tiltGas = _tiltBrake = 0;
    }
  }

  void _calibrate() {
    final t = _lastTilt;
    if (t != null) {
      _steer.calibrate(t.steer);
      _pitchCenter = t.pitch;
    } else {
      _needsCalibration = true;
    }
    NativeBridge.vibrate(30, amplitude: 120);
    _showToast('Steering centered');
  }

  // ------------------------------------------------------------------ input

  double get _wheelSteering {
    if (layout.steerSource == SteerSource.touch) {
      final a = _touchWheelAngle;
      if (a == null) return 0;
      return steeringFromAngle(a, layout.steering.copyWith(range: layout.touchLock / 2, deadzone: 0, antiDeadzone: 0));
    }
    return _steerOut;
  }

  void _tick() {
    if (!client.isJoined) return;
    var buttons = _dpad;
    double lt = 0, rt = 0;
    final defs = layout.defs;
    for (final d in defs) {
      final cfg = layout.config(d.id);
      if (!cfg.visible) continue;
      if (d.kind == ControlKind.button && _pressed[d.id] == true) {
        switch (cfg.action) {
          case XAction.lt:
            lt = 1;
          case XAction.rt:
            rt = 1;
          default:
            buttons |= cfg.action.bit;
        }
      } else if (d.kind == ControlKind.pedal) {
        var v = _pedals[d.id] ?? 0;
        if (layout.tiltPedals) v = v > 0 ? v : (cfg.action == XAction.lt ? _tiltBrake : _tiltGas);
        switch (cfg.action) {
          case XAction.lt:
            if (v > lt) lt = v;
          case XAction.rt:
            if (v > rt) rt = v;
          default:
            if (v > 0.5) buttons |= cfg.action.bit;
        }
      }
    }

    final ls = _sticks['lstick'] ?? Offset.zero;
    final rs = _sticks['rstick'] ?? Offset.zero;
    var lx = ls.dx, ly = -ls.dy;
    if (layout.mode == PlayMode.wheel) {
      lx = _wheelSteering;
      ly = 0;
    } else if (layout.tiltSteer && ls == Offset.zero) {
      lx = _steerOut;
    }
    client.pushState(buttons: buttons, lt: lt, rt: rt, lx: lx, ly: ly, rx: rs.dx, ry: -rs.dy);

    // Repaint the wheel / pedal meters only when what they show changed.
    final visual = layout.mode == PlayMode.wheel ? lx + _tiltGas * 3 + _tiltBrake * 7 : 0.0;
    if ((visual - _lastVisual).abs() > 0.003) {
      _lastVisual = visual;
      if (mounted) setState(() {});
    }
  }

  void _haptic() {
    if (layout.haptics) NativeBridge.vibrate(14, amplitude: 90);
  }

  // ------------------------------------------------------------------- menu

  Future<void> _openMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.panel,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text('${client.hostName} · P${client.slot}${client.xboxIndex != null ? ' · Xbox #${client.xboxIndex! + 1}' : ''}'),
              subtitle: Text('${layout.mode.label} · ${client.rtt ?? '--'} ms'),
            ),
            const Divider(),
            if (_wantsTilt || layout.mode == PlayMode.wheel)
              ListTile(
                  leading: const Icon(Icons.center_focus_strong),
                  title: const Text('Center steering'),
                  onTap: () => Navigator.pop(ctx, 'center')),
            if (layout.mode == PlayMode.gamepad)
              SwitchListTile(
                secondary: const Icon(Icons.screen_rotation),
                title: const Text('Tilt steering (left stick X)'),
                value: layout.tiltSteer,
                onChanged: (_) => Navigator.pop(ctx, 'tilt'),
              ),
            ListTile(
                leading: const Icon(Icons.open_with),
                title: const Text('Edit layout'),
                onTap: () => Navigator.pop(ctx, 'edit')),
            ListTile(
                leading: const Icon(Icons.tune), title: const Text('Settings & profiles'), onTap: () => Navigator.pop(ctx, 'settings')),
            ListTile(
                leading: const Icon(Icons.logout, color: AppColors.bad),
                title: const Text('Leave game'),
                onTap: () => Navigator.pop(ctx, 'leave')),
          ]),
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'center':
        _calibrate();
      case 'tilt':
        layout.tiltSteer = !layout.tiltSteer;
        _layoutChanged();
        _showToast(layout.tiltSteer ? 'Tilt steering on — hold the phone level and center' : 'Tilt steering off');
      case 'edit':
        setState(() {
          _editing = true;
          _selected = null;
        });
      case 'settings':
        await showSettingsSheet(
          context: context,
          layout: layout,
          client: client,
          sensorKind: widget.sensorKind,
          liveSteer: () => layout.mode == PlayMode.wheel ? _wheelSteering : _steerOut,
          liveAngle: () => _steer.lastAngle,
          onCalibrate: _calibrate,
          onChanged: _layoutChanged,
        );
      case 'leave':
        Navigator.of(context).pop();
    }
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _editing) setState(() => _editing = false);
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: LayoutBuilder(builder: (context, c) {
          final size = Size(c.maxWidth, c.maxHeight);
          return Stack(children: [
            for (final d in layout.defs) _positioned(d, size),
            if (!_editing) _hud(),
            if (_editing) _editPanel(size),
            if (client.status == ClientStatus.reconnecting) _banner('Connection lost — reconnecting…'),
            if (_toast != null) _toastView(),
          ]);
        }),
      ),
    );
  }

  Widget _positioned(ControlDef d, Size size) {
    final cfg = layout.config(d.id);
    if (!cfg.visible && !_editing) return const SizedBox.shrink();
    final w = d.w * size.height * cfg.scale;
    final h = d.h * size.height * cfg.scale;
    Widget child = _control(d, cfg);
    if (_editing) {
      final selected = _selected == d.id;
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _selected = d.id),
        onPanStart: (_) => setState(() => _selected = d.id),
        onPanUpdate: (e) {
          setState(() {
            cfg.x = (cfg.x + e.delta.dx / size.width).clamp(0.0, 1.0);
            cfg.y = (cfg.y + e.delta.dy / size.height).clamp(0.0, 1.0);
          });
        },
        child: Stack(fit: StackFit.expand, children: [
          IgnorePointer(child: Opacity(opacity: cfg.visible ? 1 : 0.3, child: child)),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: selected ? accent : const Color(0x55FFFFFF), width: selected ? 2 : 1),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ]),
      );
    } else {
      child = Opacity(opacity: layout.opacity, child: child);
    }
    return Positioned(left: cfg.x * size.width - w / 2, top: cfg.y * size.height - h / 2, width: w, height: h, child: child);
  }

  Widget _control(ControlDef d, ControlConfig cfg) {
    switch (d.kind) {
      case ControlKind.button:
        final label = d.remappable && cfg.action != d.action ? '${d.label}\n→${cfg.action.label}' : d.label;
        return PadButton(
          label: label,
          action: cfg.action,
          accent: accent,
          round: d.round,
          onChanged: (down) {
            _pressed[d.id] = down;
            if (down) _haptic();
          },
        );
      case ControlKind.stick:
        return StickControl(
          accent: accent,
          deadzone: layout.stickDeadzone,
          floating: layout.floatingSticks,
          label: d.id == 'lstick' && layout.tiltSteer ? 'tilt steering' : '',
          onChanged: (o) => _sticks[d.id] = o,
        );
      case ControlKind.dpad:
        return DpadControl(
          accent: accent,
          onChanged: (m) {
            if (m != 0 && _dpad == 0) _haptic();
            _dpad = m;
          },
        );
      case ControlKind.pedal:
        final ext = layout.tiltPedals ? (cfg.action == XAction.lt ? _tiltBrake : _tiltGas) : null;
        return PedalControl(
          label: d.label,
          accent: d.id == 'brake' ? AppColors.bad : AppColors.good,
          analog: layout.pedalMode == PedalMode.analog,
          externalValue: ext,
          onChanged: (v) {
            final was = _pedals[d.id] ?? 0;
            _pedals[d.id] = v;
            if (was == 0 && v > 0) _haptic();
          },
        );
      case ControlKind.wheel:
        final touch = layout.steerSource == SteerSource.touch;
        final steer = _wheelSteering;
        final rotation = touch ? (_touchWheelAngle ?? 0) : steer * 90;
        return WheelControl(
          rotation: rotation,
          accent: accent,
          touchEnabled: touch,
          maxAngle: layout.touchLock / 2,
          onTouchAngle: (a) => _touchWheelAngle = a,
          onDoubleTap: touch ? null : _calibrate,
          caption: touch ? 'drag to steer' : '${(steer * 100).round()}%  ·  double-tap to center',
        );
    }
  }

  Widget _hud() {
    final ping = client.rtt;
    final pingColor = ping == null ? AppColors.muted : (ping < 30 ? AppColors.good : (ping < 70 ? AppColors.warn : AppColors.bad));
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          GestureDetector(
            onTap: _openMenu,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xE6171A1E),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: accent.withValues(alpha: 0.6)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('P${client.slot ?? '-'}', style: TextStyle(color: accent, fontWeight: FontWeight.w800)),
                const SizedBox(width: 8),
                Text(ping == null ? '-- ms' : '$ping ms', style: TextStyle(color: pingColor, fontSize: 12)),
                const SizedBox(width: 8),
                const Icon(Icons.menu, size: 16, color: AppColors.muted),
              ]),
            ),
          ),
          if (_wantsTilt) ...[
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _calibrate,
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: const Color(0xE6171A1E),
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.line),
                ),
                child: const Icon(Icons.center_focus_strong, size: 16, color: AppColors.muted),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _editPanel(Size size) {
    final id = _selected;
    final def = id == null ? null : layout.defs.firstWhere((d) => d.id == id);
    final cfg = id == null ? null : layout.config(id);
    const actions = XAction.values;
    return Align(
      alignment: _panelAtBottom ? Alignment.bottomCenter : Alignment.topCenter,
      child: Container(
        width: size.width.clamp(0, 560).toDouble(),
        margin: const EdgeInsets.all(6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xF0171A1E),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: Text(def == null ? 'Drag controls to move · tap one to edit' : def.label,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            IconButton(
              tooltip: 'Move panel',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _panelAtBottom = !_panelAtBottom),
              icon: Icon(_panelAtBottom ? Icons.vertical_align_top : Icons.vertical_align_bottom, size: 18),
            ),
            TextButton(
              onPressed: () {
                layout.resetPositions();
                _layoutChanged();
              },
              child: const Text('Reset all'),
            ),
            FilledButton(
              onPressed: () {
                setState(() {
                  _editing = false;
                  _selected = null;
                });
                _layoutChanged();
              },
              child: const Text('Done'),
            ),
          ]),
          if (def != null && cfg != null)
            Row(children: [
              const Text('Size', style: TextStyle(color: AppColors.muted, fontSize: 12)),
              Expanded(
                child: Slider(
                  value: cfg.scale,
                  min: 0.5,
                  max: 2.0,
                  divisions: 30,
                  label: '${(cfg.scale * 100).round()}%',
                  onChanged: (v) => setState(() => cfg.scale = v),
                ),
              ),
              if (def.remappable)
                DropdownButton<XAction>(
                  value: cfg.action,
                  isDense: true,
                  items: [for (final a in actions) DropdownMenuItem(value: a, child: Text(a.label))],
                  onChanged: (a) => setState(() => cfg.action = a ?? def.action),
                ),
              IconButton(
                tooltip: cfg.visible ? 'Hide' : 'Show',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => cfg.visible = !cfg.visible),
                icon: Icon(cfg.visible ? Icons.visibility : Icons.visibility_off, size: 18),
              ),
              IconButton(
                tooltip: 'Reset this control',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => layout.resetControl(def.id)),
                icon: const Icon(Icons.restart_alt, size: 18),
              ),
            ]),
        ]),
      ),
    );
  }

  Widget _banner(String text) => Align(
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xF0171A1E),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.warn),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text(text),
          ]),
        ),
      );

  Widget _toastView() => Align(
        alignment: const Alignment(0, 0.85),
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(color: const Color(0xF0171A1E), borderRadius: BorderRadius.circular(8)),
            child: Text(_toast!, style: const TextStyle(fontSize: 13)),
          ),
        ),
      );
}
