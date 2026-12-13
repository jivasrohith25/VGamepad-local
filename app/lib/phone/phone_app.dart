import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shared/protocol.dart';
import '../shared/theme.dart';
import 'client.dart';
import 'layout.dart';
import 'native.dart';
import 'play_screen.dart';
import 'storage.dart';

class PhoneApp extends StatelessWidget {
  const PhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VController',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const PhoneHome(),
    );
  }
}

class PhoneHome extends StatefulWidget {
  const PhoneHome({super.key});

  @override
  State<PhoneHome> createState() => _PhoneHomeState();
}

class _PhoneHomeState extends State<PhoneHome> {
  final client = ControllerClient();
  final discovery = Discovery();
  LocalStore? store;
  String sensorKind = 'none';

  final _nameCtrl = TextEditingController();
  final _ipCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  PlayMode mode = PlayMode.gamepad;
  int selectedSlot = 1;
  final Map<PlayMode, ControllerLayout> layouts = {
    PlayMode.gamepad: ControllerLayout(PlayMode.gamepad),
    PlayMode.wheel: ControllerLayout(PlayMode.wheel),
  };
  bool _autoConnectTried = false;
  bool _playing = false;
  StreamSubscription<ClientEvent>? _events;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    client.addListener(_onClient);
    discovery.addListener(_onDiscovery);
    _events = client.events.listen(_onEvent);
    _init();
  }

  Future<void> _init() async {
    final info = await NativeBridge.deviceInfo();
    client.deviceName = info['model']?.toString() ?? 'Phone';
    sensorKind = info['sensor']?.toString() ?? 'none';
    final s = await LocalStore.open(info['filesDir']?.toString() ?? '.');
    store = s;
    _nameCtrl.text = s.get<String>('name') ?? '';
    _ipCtrl.text = s.get<String>('lastHost') ?? '';
    _pinCtrl.text = s.get<String>('pin') ?? '';
    mode = PlayMode.parse(s.get<String>('mode'));
    selectedSlot = (s.get<num>('slot')?.toInt() ?? 1).clamp(1, kMaxPlayers);
    for (final m in PlayMode.values) {
      final raw = s.get<Map<String, Object?>>('layout_${m.name}');
      if (raw != null) layouts[m] = ControllerLayout.fromJson(m, raw);
    }
    if (mounted) setState(() {});
    discovery.start();
  }

  @override
  void dispose() {
    _events?.cancel();
    client.removeListener(_onClient);
    discovery.removeListener(_onDiscovery);
    discovery.dispose();
    client.dispose();
    _nameCtrl.dispose();
    _ipCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  void _onDiscovery() {
    // Reconnect automatically to the host used last time.
    final last = store?.get<String>('lastHost');
    if (!_autoConnectTried && last != null && client.status == ClientStatus.idle) {
      final match = discovery.hosts[last];
      if (match != null) {
        _autoConnectTried = true;
        _connect(match.address, match.tcpPort);
      }
    }
    if (mounted) setState(() {});
  }

  void _onClient() {
    if (!mounted) return;
    if (client.isJoined && !_playing) {
      _startPlaying();
    }
    setState(() {});
  }

  void _onEvent(ClientEvent e) {
    if (!mounted) return;
    switch (e) {
      case KickedEvent(:final reason):
        if (_playing) Navigator.of(context).popUntil((r) => r.isFirst);
        _snack(reason);
      case MessageEvent(:final text, :final error):
        if (!_playing && error) _snack(text);
      default:
        break;
    }
  }

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));

  Future<void> _connect(String address, [int port = kTcpPort]) async {
    FocusScope.of(context).unfocus();
    _ipCtrl.text = address;
    final ok = await client.connect(address, port: port);
    if (ok) await store?.set('lastHost', address);
  }

  void _join() {
    final name = sanitizeName(_nameCtrl.text, fallback: 'Player $selectedSlot');
    store?.set('name', name);
    store?.set('mode', mode.name);
    store?.set('slot', selectedSlot);
    store?.set('pin', _pinCtrl.text.trim());
    client.join(slot: selectedSlot, name: name, mode: mode.name, pin: _pinCtrl.text.trim());
  }

  Future<void> _startPlaying() async {
    _playing = true;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayScreen(
        client: client,
        layout: layouts[mode]!,
        sensorKind: sensorKind,
        onSave: (l) {
          layouts[l.mode] = l;
          store?.set('layout_${l.mode.name}', l.toJson());
        },
      ),
    ));
    _playing = false;
    if (client.status == ClientStatus.joined || client.status == ClientStatus.reconnecting) {
      if (client.status == ClientStatus.reconnecting) {
        await client.disconnect();
      } else {
        client.leave();
      }
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final connected = client.status == ClientStatus.connected || client.status == ClientStatus.joined;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 5, child: _hostPanel(connected)),
            const SizedBox(width: 12),
            Expanded(flex: 6, child: _playerPanel(connected)),
          ]),
        ),
      ),
    );
  }

  Widget _hostPanel(bool connected) {
    final hosts = discovery.list;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Row(children: [
            Icon(Icons.sports_esports, color: AppColors.accent),
            SizedBox(width: 8),
            Text('VController', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          ]),
          const SizedBox(height: 4),
          const Text('Phone gamepad & steering wheel for Windows', style: TextStyle(color: AppColors.muted, fontSize: 12)),
          const SizedBox(height: 12),
          if (connected)
            _connectedHost()
          else ...[
            Row(children: [
              const Text('PCs on this Wi-Fi', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              if (discovery.running)
                const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6)),
            ]),
            const SizedBox(height: 6),
            Expanded(
              child: hosts.isEmpty
                  ? const Center(
                      child: Text('Searching… open VController Host on your PC.\nBoth devices must be on the same Wi-Fi.',
                          textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
                    )
                  : ListView(children: [
                      for (final h in hosts)
                        Card(
                          color: AppColors.panelSoft,
                          child: ListTile(
                            leading: const Icon(Icons.computer),
                            title: Text(h.name),
                            subtitle: Text('${h.address} · ${h.players}/${h.maxPlayers} players',
                                style: const TextStyle(color: AppColors.muted)),
                            trailing: h.pinRequired ? const Icon(Icons.lock, size: 16) : const Icon(Icons.chevron_right),
                            onTap: client.status == ClientStatus.connecting ? null : () => _connect(h.address, h.tcpPort),
                          ),
                        ),
                    ]),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _ipCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(hintText: 'Or enter PC address, e.g. 192.168.1.20'),
                  onSubmitted: (v) => _connect(v),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: client.status == ClientStatus.connecting ? null : () => _connect(_ipCtrl.text),
                child: Text(client.status == ClientStatus.connecting ? '…' : 'Connect'),
              ),
            ]),
            if (client.lastError != null) ...[
              const SizedBox(height: 6),
              Text(client.lastError!, style: const TextStyle(color: AppColors.bad, fontSize: 12)),
            ],
          ],
        ]),
      ),
    );
  }

  Widget _connectedHost() {
    return Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const StatusPill('Connected', color: AppColors.good, icon: Icons.check_circle),
          const SizedBox(width: 8),
          if (client.rtt != null) StatusPill('${client.rtt} ms', color: AppColors.muted),
        ]),
        const SizedBox(height: 10),
        Text(client.hostName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        Text(client.hostAddress ?? '', style: const TextStyle(color: AppColors.muted)),
        const SizedBox(height: 12),
        const Text('Players', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Expanded(
          child: ListView(children: [
            for (final s in client.lobby.where((s) => s.taken))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Text('P${s.slot}', style: TextStyle(color: Color(slotColor(s.slot)), fontWeight: FontWeight.w800)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(s.name, overflow: TextOverflow.ellipsis)),
                  Text(s.mode == 'wheel' ? 'wheel' : 'gamepad', style: const TextStyle(color: AppColors.muted, fontSize: 12)),
                ]),
              ),
            if (!client.lobby.any((s) => s.taken))
              const Text('Nobody has joined yet.', style: TextStyle(color: AppColors.muted)),
          ]),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            _autoConnectTried = true;
            await client.disconnect();
          },
          icon: const Icon(Icons.link_off, size: 16),
          label: const Text('Disconnect'),
        ),
      ]),
    );
  }

  Widget _playerPanel(bool connected) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: ListView(children: [
          const Text('Controller', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          SegmentedButton<PlayMode>(
            segments: const [
              ButtonSegment(value: PlayMode.gamepad, icon: Icon(Icons.sports_esports), label: Text('Gamepad')),
              ButtonSegment(value: PlayMode.wheel, icon: Icon(Icons.album_outlined), label: Text('Racing wheel')),
            ],
            selected: {mode},
            onSelectionChanged: (s) => setState(() => mode = s.first),
          ),
          const SizedBox(height: 6),
          Text(
            mode == PlayMode.wheel
                ? 'Tilt the phone like a wheel (or drag it). Slide the pedals for analog gas and brake.'
                : 'Full Xbox layout. Turn on tilt steering in the menu for racing in gamepad mode.',
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            maxLength: 24,
            decoration: const InputDecoration(labelText: 'Player name', counterText: ''),
          ),
          const SizedBox(height: 12),
          const Text('Player slot', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          _slotGrid(),
          if (connected && client.pinRequired) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _pinCtrl,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(labelText: 'PIN shown on the PC', counterText: ''),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: connected && !_slotTaken(selectedSlot) ? _join : null,
              icon: const Icon(Icons.play_arrow),
              label: Text(connected ? 'Join as P$selectedSlot' : 'Connect to a PC first'),
            ),
          ),
        ]),
      ),
    );
  }

  bool _slotTaken(int slot) => client.lobby.any((s) => s.slot == slot && s.taken);

  Widget _slotGrid() {
    return GridView.count(
      crossAxisCount: 4,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 6,
      crossAxisSpacing: 6,
      childAspectRatio: 2.3,
      children: [
        for (var i = 1; i <= kMaxPlayers; i++) _slotTile(i),
      ],
    );
  }

  Widget _slotTile(int slot) {
    final taken = client.lobby.where((s) => s.slot == slot && s.taken).firstOrNull;
    final color = Color(slotColor(slot));
    final selected = slot == selectedSlot;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: taken != null ? null : () => setState(() => selectedSlot = slot),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.18) : AppColors.panelSoft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? color : AppColors.line, width: selected ? 2 : 1),
        ),
        child: Row(children: [
          Text('P$slot', style: TextStyle(color: color, fontWeight: FontWeight.w800)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(taken?.name ?? 'open',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: taken != null ? AppColors.muted : AppColors.text)),
          ),
        ]),
      ),
    );
  }
}
