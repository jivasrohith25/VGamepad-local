import 'dart:async';

import 'package:flutter/material.dart';

import '../shared/steering.dart';
import '../shared/theme.dart';
import 'client.dart';
import 'layout.dart';

Future<void> showSettingsSheet({
  required BuildContext context,
  required ControllerLayout layout,
  required ControllerClient client,
  required String sensorKind,
  required double Function() liveSteer,
  required double Function() liveAngle,
  required VoidCallback onCalibrate,
  required VoidCallback onChanged,
}) {
  client.requestProfiles();
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.panel,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.94,
      child: _SettingsBody(
        layout: layout,
        client: client,
        sensorKind: sensorKind,
        liveSteer: liveSteer,
        liveAngle: liveAngle,
        onCalibrate: onCalibrate,
        onChanged: onChanged,
      ),
    ),
  );
}

class _SettingsBody extends StatefulWidget {
  const _SettingsBody({
    required this.layout,
    required this.client,
    required this.sensorKind,
    required this.liveSteer,
    required this.liveAngle,
    required this.onCalibrate,
    required this.onChanged,
  });

  final ControllerLayout layout;
  final ControllerClient client;
  final String sensorKind;
  final double Function() liveSteer;
  final double Function() liveAngle;
  final VoidCallback onCalibrate;
  final VoidCallback onChanged;

  @override
  State<_SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends State<_SettingsBody> {
  ControllerLayout get l => widget.layout;
  late final Timer _meter;
  final _profileName = TextEditingController();

  @override
  void initState() {
    super.initState();
    _meter = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (mounted) setState(() {});
    });
    widget.client.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _meter.cancel();
    widget.client.removeListener(_refresh);
    _profileName.dispose();
    super.dispose();
  }

  void _set(VoidCallback f) {
    setState(f);
    widget.onChanged();
  }

  void _steer(SteeringConfig Function(SteeringConfig) f) => _set(() => l.steering = f(l.steering));

  @override
  Widget build(BuildContext context) {
    final wheel = l.mode == PlayMode.wheel;
    final showSteering = wheel || l.tiltSteer;
    final sensorText = switch (widget.sensorKind) {
      'gyro' => 'Gyroscope fusion (smooth, recommended)',
      'gravity' => 'Gravity sensor',
      'accelerometer' => 'Accelerometer only — expect some jitter; raise smoothing',
      _ => 'No motion sensor detected',
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
      child: Column(children: [
        Row(children: [
          Text('${l.mode.label} settings', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const Spacer(),
          IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
        ]),
        Expanded(
          child: ListView(children: [
            _section('General'),
            _slider('Control opacity', l.opacity, 0.2, 1, (v) => _set(() => l.opacity = v), fmt: _pct),
            _switch('Vibrate on press', l.haptics, (v) => _set(() => l.haptics = v)),
            _switch('Game rumble (force feedback)', l.rumble, (v) => _set(() => l.rumble = v)),
            if (!wheel) ...[
              _section('Sticks'),
              _slider('Stick deadzone', l.stickDeadzone, 0, 0.4, (v) => _set(() => l.stickDeadzone = v), fmt: _pct),
              _switch('Floating sticks (center where you touch)', l.floatingSticks,
                  (v) => _set(() => l.floatingSticks = v)),
              _switch('Tilt steering on left stick X', l.tiltSteer, (v) => _set(() => l.tiltSteer = v)),
            ],
            if (wheel) ...[
              _section('Wheel'),
              _segmented<SteerSource>(
                'Steer with',
                l.steerSource,
                const {SteerSource.tilt: 'Tilt phone', SteerSource.touch: 'Drag wheel'},
                (v) => _set(() => l.steerSource = v),
              ),
              if (l.steerSource == SteerSource.touch)
                _slider('Wheel rotation lock-to-lock', l.touchLock, 90, 900, (v) => _set(() => l.touchLock = v),
                    fmt: (v) => '${v.round()}°'),
              _segmented<PedalMode>(
                'Pedals',
                l.pedalMode,
                const {PedalMode.analog: 'Analog (slide)', PedalMode.digital: 'On / off'},
                (v) => _set(() => l.pedalMode = v),
              ),
              _switch('Tilt forward to accelerate, back to brake', l.tiltPedals, (v) => _set(() => l.tiltPedals = v)),
              if (l.tiltPedals)
                _slider('Tilt for full pedal', l.tiltPedalRange, 8, 60, (v) => _set(() => l.tiltPedalRange = v),
                    fmt: (v) => '${v.round()}°'),
            ],
            if (showSteering) ...[
              _section('Steering response'),
              Text('Sensor: $sensorText', style: const TextStyle(color: AppColors.muted, fontSize: 12)),
              const SizedBox(height: 8),
              _meterView(),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                    onPressed: widget.onCalibrate,
                    icon: const Icon(Icons.center_focus_strong, size: 16),
                    label: const Text('Center now')),
              ),
              if (!(wheel && l.steerSource == SteerSource.touch)) ...[
                _slider('Tilt for full lock', l.steering.range, SteeringConfig.minRange, 90,
                    (v) => _steer((s) => s.copyWith(range: v)), fmt: (v) => '${v.round()}°'),
                _slider('Deadzone', l.steering.deadzone, 0, SteeringConfig.maxDeadzone,
                    (v) => _steer((s) => s.copyWith(deadzone: v)), fmt: (v) => '${v.toStringAsFixed(1)}°'),
                _slider('Smoothing', l.steering.smoothing, 0, SteeringConfig.maxSmoothing,
                    (v) => _steer((s) => s.copyWith(smoothing: v)), fmt: _pct),
              ],
              _slider('Response curve', l.steering.curve, SteeringConfig.minCurve, SteeringConfig.maxCurve,
                  (v) => _steer((s) => s.copyWith(curve: v)),
                  fmt: (v) => v < 0.95 ? 'Aggressive ${v.toStringAsFixed(1)}' : (v > 1.05 ? 'Precise ${v.toStringAsFixed(1)}' : 'Linear')),
              _slider('Anti-deadzone (beat game deadzone)', l.steering.antiDeadzone, 0, SteeringConfig.maxAntiDeadzone,
                  (v) => _steer((s) => s.copyWith(antiDeadzone: v)), fmt: _pct),
              _switch('Invert steering', l.steering.invert, (v) => _steer((s) => s.copyWith(invert: v))),
            ],
            _section('Layout profiles on host'),
            const Text('Save this layout to the PC so you or other players can load it.',
                style: TextStyle(color: AppColors.muted, fontSize: 12)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _profileName,
                  maxLength: 30,
                  decoration: const InputDecoration(hintText: 'Profile name', counterText: ''),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () {
                  final name = _profileName.text.trim();
                  if (name.isEmpty) return;
                  widget.client.saveProfile(name, l.mode.name, l.toJson());
                  _profileName.clear();
                },
                child: const Text('Save'),
              ),
            ]),
            const SizedBox(height: 6),
            ..._profiles(),
          ]),
        ),
      ]),
    );
  }

  List<Widget> _profiles() {
    final list = widget.client.profiles.where((p) => PlayMode.parse(p.mode) == l.mode).toList();
    if (list.isEmpty) {
      return const [Text('No saved profiles for this mode yet.', style: TextStyle(color: AppColors.muted))];
    }
    return [
      for (final p in list)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(p.name),
          subtitle: Text(p.owner, style: const TextStyle(color: AppColors.muted)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(
                onPressed: () {
                  widget.client.loadProfile(p.id);
                  Navigator.pop(context);
                },
                child: const Text('Load')),
            IconButton(
                tooltip: 'Delete',
                onPressed: () => widget.client.deleteProfile(p.id),
                icon: const Icon(Icons.delete_outline, size: 18)),
          ]),
        ),
    ];
  }

  Widget _meterView() {
    final v = widget.liveSteer().clamp(-1.0, 1.0);
    final angle = widget.liveAngle();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LayoutBuilder(builder: (context, c) {
          final w = c.maxWidth;
          final x = w / 2 + v * w / 2;
          return Container(
            height: 18,
            decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(4)),
            child: Stack(children: [
              Positioned(left: w / 2 - 1, top: 0, bottom: 0, child: Container(width: 2, color: AppColors.line)),
              Positioned(
                left: v < 0 ? x : w / 2,
                width: (x - w / 2).abs(),
                top: 3,
                bottom: 3,
                child: Container(color: AppColors.accent),
              ),
            ]),
          );
        }),
        const SizedBox(height: 4),
        Text('Output ${(v * 100).round()}%   ·   tilt ${angle.toStringAsFixed(1)}°',
            style: const TextStyle(color: AppColors.muted, fontSize: 12)),
      ]),
    );
  }

  String _pct(double v) => '${(v * 100).round()}%';

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 6),
        child: Text(title.toUpperCase(),
            style: const TextStyle(fontSize: 12, letterSpacing: 1.2, color: AppColors.accent, fontWeight: FontWeight.w700)),
      );

  Widget _slider(String label, double value, double min, double max, ValueChanged<double> onChanged,
      {required String Function(double) fmt}) {
    return Row(children: [
      SizedBox(width: 190, child: Text(label, style: const TextStyle(fontSize: 13))),
      Expanded(child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged)),
      SizedBox(width: 92, child: Text(fmt(value), textAlign: TextAlign.right, style: const TextStyle(color: AppColors.muted, fontSize: 12))),
    ]);
  }

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) => SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label, style: const TextStyle(fontSize: 13)),
        value: value,
        onChanged: onChanged,
      );

  Widget _segmented<T>(String label, T value, Map<T, String> options, ValueChanged<T> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 190, child: Text(label, style: const TextStyle(fontSize: 13))),
        Expanded(
          child: SegmentedButton<T>(
            segments: [for (final e in options.entries) ButtonSegment(value: e.key, label: Text(e.value))],
            selected: {value},
            onSelectionChanged: (s) => onChanged(s.first),
          ),
        ),
      ]),
    );
  }
}
