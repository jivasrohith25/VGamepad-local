import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shared/protocol.dart';
import '../shared/theme.dart';
import 'host_server.dart';
import 'pad_view.dart';
import 'vigem.dart';

const _vigemDownloadUrl = 'https://github.com/nefarius/ViGEmBus/releases/latest';

class _PadAdapter implements PadSink {
  _PadAdapter(this.pad);
  final VirtualPad pad;

  @override
  bool update({
    required int buttons,
    required int lt,
    required int rt,
    required int lx,
    required int ly,
    required int rx,
    required int ry,
  }) =>
      pad.update(buttons: buttons, lt: lt, rt: rt, lx: lx, ly: ly, rx: rx, ry: ry);

  @override
  void reset() => pad.reset();

  @override
  void unplug() => pad.unplug();

  @override
  int? get userIndex => pad.userIndex;
}

class HostApp extends StatelessWidget {
  const HostApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VController Host',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const HostHome(),
    );
  }
}

class HostHome extends StatefulWidget {
  const HostHome({super.key});

  @override
  State<HostHome> createState() => _HostHomeState();
}

class _HostHomeState extends State<HostHome> {
  late final Vigem vigem;
  late final HostServer server;
  late final AppLifecycleListener _lifecycle;
  final _nameCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    vigem = Vigem();
    vigem.start();
    final appData = Platform.environment['APPDATA'];
    server = HostServer(
      storageDir: appData == null ? null : Directory('$appData${Platform.pathSeparator}VController'),
      padFactory: (slot) {
        final pad = vigem.plug(slot);
        return pad == null ? null : _PadAdapter(pad);
      },
    );
    vigem.onRumble = (slot, large, small, _) => server.onRumble(slot, large, small);
    server.addListener(_refresh);
    server.start().then((_) {
      _nameCtrl.text = server.settings.hostName;
      server.addLog(vigem.ready ? 'ViGEmBus ready' : vigem.message, level: vigem.ready ? 0 : 2);
    });
    _lifecycle = AppLifecycleListener(onExitRequested: () async {
      await server.stop();
      vigem.dispose();
      return AppExitResponse.exit;
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    server.removeListener(_refresh);
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _openUrl(String url) => Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);

  Future<void> _allowFirewall() async {
    const rules = 'netsh advfirewall firewall delete rule name=VController-TCP >nul & '
        'netsh advfirewall firewall delete rule name=VController-UDP >nul & '
        'netsh advfirewall firewall add rule name=VController-TCP dir=in action=allow protocol=TCP '
        'localport=$kTcpPort profile=any & '
        'netsh advfirewall firewall add rule name=VController-UDP dir=in action=allow protocol=UDP '
        'localport=$kUdpPort-$kDiscoveryPort profile=any';
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "Start-Process cmd -Verb RunAs -WindowStyle Hidden -ArgumentList '/c $rules'",
      ]);
      server.addLog(r.exitCode == 0 ? 'Firewall rules requested (approve the admin prompt)' : 'Firewall: ${r.stderr}',
          level: r.exitCode == 0 ? 0 : 1);
    } catch (e) {
      server.addLog('Firewall: $e', level: 2);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _header(),
            const SizedBox(height: 14),
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SizedBox(width: 330, child: ListView(children: _sidebar())),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(flex: 5, child: _playerGrid()),
                    const SizedBox(height: 14),
                    Expanded(flex: 2, child: _bottomTabs()),
                  ]),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _header() {
    final driverOk = vigem.ready;
    return Row(children: [
      const Icon(Icons.sports_esports, color: AppColors.accent, size: 28),
      const SizedBox(width: 10),
      const Text('VController Host', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      const SizedBox(width: 16),
      StatusPill(driverOk ? 'ViGEmBus ready' : 'Driver missing',
          color: driverOk ? AppColors.good : AppColors.bad, icon: driverOk ? Icons.check_circle : Icons.error),
      const SizedBox(width: 8),
      StatusPill(server.running ? 'Listening' : 'Offline',
          color: server.running ? AppColors.good : AppColors.bad, icon: Icons.wifi),
      const SizedBox(width: 8),
      StatusPill('${server.activeCount}/$kMaxPlayers players', color: AppColors.accent, icon: Icons.people),
      const Spacer(),
      Text(server.displayName, style: const TextStyle(color: AppColors.muted)),
    ]);
  }

  List<Widget> _sidebar() {
    final s = server.settings;
    final gap = const SizedBox(height: 12);
    return [
      _card('Connect a phone', [
        const Text('1. Install VController.apk on the phone.\n'
            '2. Join the same Wi-Fi network as this PC.\n'
            '3. Open the app — this PC appears automatically.\n'
            '   Or type one of these addresses:',
            style: TextStyle(color: AppColors.muted, height: 1.45)),
        const SizedBox(height: 8),
        if (server.lanAddresses.isEmpty)
          const Text('No network adapter found', style: TextStyle(color: AppColors.bad))
        else
          for (final ip in server.lanAddresses)
            Row(children: [
              Expanded(
                child: SelectableText(ip,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, fontFamily: 'Consolas')),
              ),
              IconButton(
                tooltip: 'Copy',
                icon: const Icon(Icons.copy, size: 16),
                onPressed: () => Clipboard.setData(ClipboardData(text: ip)),
              ),
            ]),
        Text('Ports: TCP ${server.tcpPort} · UDP ${server.udpPort} · discovery ${server.discoveryPort}',
            style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        if (server.startError != null) ...[
          const SizedBox(height: 6),
          Text(server.startError!, style: const TextStyle(color: AppColors.bad)),
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
              onPressed: server.refreshAddresses, icon: const Icon(Icons.refresh, size: 16), label: const Text('Refresh')),
          OutlinedButton.icon(
              onPressed: _allowFirewall, icon: const Icon(Icons.shield, size: 16), label: const Text('Allow firewall')),
        ]),
      ]),
      gap,
      _card('Pairing PIN', [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Require PIN to join'),
          subtitle: const Text('Blocks other devices on the network', style: TextStyle(color: AppColors.muted)),
          value: s.pinEnabled,
          onChanged: (v) {
            s.pinEnabled = v;
            server.saveSettings();
          },
        ),
        if (s.pinEnabled)
          Row(children: [
            Text(s.pin,
                style: const TextStyle(
                    fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 8, color: AppColors.accent)),
            const Spacer(),
            TextButton(
                onPressed: () {
                  s.regeneratePin();
                  server.saveSettings();
                },
                child: const Text('New PIN')),
          ]),
      ]),
      gap,
      _card('Virtual controller driver', [
        Text(vigem.ready ? 'ViGEmBus is installed. Each phone becomes an Xbox 360 controller.' : vigem.message,
            style: TextStyle(color: vigem.ready ? AppColors.muted : AppColors.bad)),
        if (!vigem.ready) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            FilledButton.icon(
                onPressed: () => _openUrl(_vigemDownloadUrl),
                icon: const Icon(Icons.download, size: 16),
                label: const Text('Get ViGEmBus')),
            OutlinedButton(
                onPressed: () {
                  vigem.start();
                  server.addLog(vigem.ready ? 'ViGEmBus ready' : vigem.message, level: vigem.ready ? 0 : 2);
                },
                child: const Text('Retry')),
          ]),
        ],
      ]),
      gap,
      _card('Host settings', [
        TextField(
          controller: _nameCtrl,
          decoration: InputDecoration(labelText: 'Host name shown on phones', hintText: Platform.localHostname),
          maxLength: 32,
          onSubmitted: (v) {
            s.hostName = sanitizeName(v, max: 32, fallback: '');
            server.saveSettings();
          },
        ),
        Row(children: [
          const Expanded(child: Text('Keep pad plugged after phone leaves')),
          DropdownButton<int>(
            value: s.unplugDelaySeconds,
            items: const [
              DropdownMenuItem(value: 0, child: Text('No')),
              DropdownMenuItem(value: 15, child: Text('15 s')),
              DropdownMenuItem(value: 60, child: Text('1 min')),
              DropdownMenuItem(value: 300, child: Text('5 min')),
            ],
            onChanged: (v) {
              s.unplugDelaySeconds = v ?? 60;
              server.saveSettings();
            },
          ),
        ]),
        const Text('Keeping the pad plugged lets a phone reconnect without the game losing the controller.',
            style: TextStyle(color: AppColors.muted, fontSize: 12)),
      ]),
    ];
  }

  Widget _card(String title, List<Widget> children) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title.toUpperCase(),
              style: const TextStyle(fontSize: 12, letterSpacing: 1.2, color: AppColors.muted, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          ...children,
        ]),
      ),
    );
  }

  Widget _playerGrid() {
    return LayoutBuilder(builder: (context, c) {
      const cols = 4;
      const spacing = 12.0;
      final cellW = (c.maxWidth - spacing * (cols - 1)) / cols;
      final cellH = (c.maxHeight - spacing) / 2;
      return GridView.count(
        crossAxisCount: cols,
        mainAxisSpacing: spacing,
        crossAxisSpacing: spacing,
        childAspectRatio: cellW / cellH,
        physics: const NeverScrollableScrollPhysics(),
        children: [for (var i = 1; i <= kMaxPlayers; i++) _playerCard(server.players[i]!)],
      );
    });
  }

  Widget _playerCard(PlayerState p) {
    final color = Color(slotColor(p.slot));
    final active = p.active;
    final ping = p.rtt;
    final pingColor = ping == null ? AppColors.muted : (ping < 25 ? AppColors.good : (ping < 60 ? AppColors.warn : AppColors.bad));
    return Card(
      shape: RoundedRectangleBorder(
        side: BorderSide(color: active ? color.withValues(alpha: 0.7) : AppColors.line),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Text('P${p.slot}', style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(active ? p.name : 'Open',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: active ? AppColors.text : AppColors.muted, fontWeight: FontWeight.w600)),
            ),
            if (active)
              Icon(p.mode == 'wheel' ? Icons.album_outlined : Icons.sports_esports, size: 16, color: AppColors.muted),
          ]),
          const SizedBox(height: 4),
          if (active)
            Text(
              [
                if (p.xboxIndex != null) 'Xbox #${p.xboxIndex! + 1}',
                ping == null ? '-- ms' : '$ping ms',
                '${p.pps} pkt/s',
                if (p.stalled) 'STALLED',
                if (p.rumbleLarge + p.rumbleSmall > 0) 'rumble',
              ].join(' · '),
              style: TextStyle(color: p.stalled ? AppColors.warn : pingColor, fontSize: 11),
            )
          else
            Text(p.pad != null ? 'Pad kept plugged for reconnect' : 'Waiting for a phone',
                style: const TextStyle(color: AppColors.muted, fontSize: 11)),
          const SizedBox(height: 6),
          Expanded(
            child: Opacity(
              opacity: active ? 1 : 0.35,
              child: PadView(frame: p.frame, color: color, wheel: p.mode == 'wheel'),
            ),
          ),
          if (active)
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              IconButton(
                  tooltip: 'Buzz phone',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => server.identify(p.slot),
                  icon: const Icon(Icons.vibration, size: 18)),
              IconButton(
                  tooltip: 'Remove player',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => server.kick(p.slot),
                  icon: const Icon(Icons.logout, size: 18)),
            ]),
        ]),
      ),
    );
  }

  Widget _bottomTabs() {
    return Card(
      child: DefaultTabController(
        length: 2,
        child: Column(children: [
          const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [Tab(text: 'Activity'), Tab(text: 'Shared layout profiles')],
          ),
          Expanded(
            child: TabBarView(children: [
              _logView(),
              _profilesView(),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _logView() {
    final entries = server.log.reversed.toList();
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      itemCount: entries.length,
      itemBuilder: (_, i) {
        final e = entries[i];
        final t = e.time;
        final ts = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:'
            '${t.second.toString().padLeft(2, '0')}';
        final color = [AppColors.muted, AppColors.warn, AppColors.bad][e.level];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text('$ts  ${e.text}', style: TextStyle(color: color, fontFamily: 'Consolas', fontSize: 12)),
        );
      },
    );
  }

  Widget _profilesView() {
    final list = server.profiles.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (list.isEmpty) {
      return const Center(
          child: Text('Layouts saved from a phone appear here and can be loaded by every player.',
              style: TextStyle(color: AppColors.muted)));
    }
    return ListView(
      children: [
        for (final p in list)
          ListTile(
            dense: true,
            leading: Icon(p.mode == 'wheel' ? Icons.album_outlined : Icons.sports_esports, size: 18),
            title: Text(p.name),
            subtitle: Text('${p.owner} · ${p.mode}', style: const TextStyle(color: AppColors.muted)),
            trailing: IconButton(
                tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: () => server.deleteProfile(p.id)),
          ),
      ],
    );
  }
}
