import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../shared/protocol.dart';
import 'button_hold.dart';

/// What the server needs from a virtual controller. [VirtualPad] implements
/// this for real; tests use a fake.
abstract class PadSink {
  bool update({
    required int buttons,
    required int lt,
    required int rt,
    required int lx,
    required int ly,
    required int rx,
    required int ry,
  });
  void reset();
  void unplug();
  int? get userIndex;
}

typedef PadFactory = PadSink? Function(int slot);

class HostSettings {
  HostSettings({this.pinEnabled = false, String? pin, this.hostName = '', this.unplugDelaySeconds = 60})
      : pin = pin ?? _randomPin();

  bool pinEnabled;
  String pin;
  String hostName;

  /// How long a virtual pad stays plugged in after its phone leaves, so a
  /// quick reconnect keeps the same Xbox player number. 0 = unplug at once.
  int unplugDelaySeconds;

  static String _randomPin() => (1000 + math.Random.secure().nextInt(9000)).toString();

  void regeneratePin() => pin = _randomPin();

  Map<String, Object?> toJson() =>
      {'pinEnabled': pinEnabled, 'pin': pin, 'hostName': hostName, 'unplugDelaySeconds': unplugDelaySeconds};

  static HostSettings fromJson(Object? raw) {
    final j = raw is Map ? raw : const {};
    final pin = j['pin']?.toString() ?? '';
    return HostSettings(
      pinEnabled: j['pinEnabled'] == true,
      pin: RegExp(r'^\d{4}$').hasMatch(pin) ? pin : null,
      hostName: sanitizeName(j['hostName'], max: 32, fallback: ''),
      unplugDelaySeconds: ((j['unplugDelaySeconds'] as num?)?.toInt() ?? 60).clamp(0, 600),
    );
  }
}

class LayoutProfile {
  LayoutProfile({
    required this.id,
    required this.name,
    required this.owner,
    required this.mode,
    required this.layout,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String owner;
  final String mode;
  final Map<String, Object?> layout;
  final int updatedAt;

  Map<String, Object?> summary() => {'id': id, 'name': name, 'owner': owner, 'mode': mode, 'updatedAt': updatedAt};

  Map<String, Object?> toJson() => {...summary(), 'layout': layout};

  static LayoutProfile? fromJson(Object? raw) {
    if (raw is! Map || raw['layout'] is! Map) return null;
    return LayoutProfile(
      id: raw['id']?.toString() ?? '',
      name: sanitizeProfileName(raw['name']),
      owner: sanitizeName(raw['owner'], fallback: 'Shared'),
      mode: raw['mode'] == 'wheel' ? 'wheel' : 'gamepad',
      layout: Map<String, Object?>.from(raw['layout'] as Map),
      updatedAt: (raw['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

String sanitizeProfileName(Object? raw) {
  final s = (raw?.toString() ?? '').replaceAll(RegExp(r'[^a-zA-Z0-9 _\-]'), '').trim();
  return s.length > 30 ? s.substring(0, 30) : s;
}

class LogEntry {
  LogEntry(this.text, {this.level = 0}) : time = DateTime.now();
  final DateTime time;
  final String text;
  final int level; // 0 info, 1 warn, 2 error
}

class PhoneSession {
  PhoneSession(this.socket) : address = socket.remoteAddress.address;

  final Socket socket;
  final String address;
  String device = 'Phone';
  int? slot;
  bool closed = false;

  void send(Map<String, Object?> msg) {
    if (closed) return;
    try {
      socket.add(encodeMessage(msg));
    } catch (_) {}
  }
}

class PlayerState {
  PlayerState(this.slot);

  final int slot;
  PhoneSession? session;
  String name = '';
  String mode = 'gamepad';
  int token = 0;
  PadSink? pad;
  Timer? unplugTimer;
  Timer? holdTimer;
  final MinHoldFilter hold = MinHoldFilter();

  InputFrame frame = InputFrame(slot: 0, token: 0, seq: 0);
  int lastSeq = 0;
  bool haveSeq = false;
  DateTime lastPacket = DateTime.fromMillisecondsSinceEpoch(0);
  bool stalled = false;

  int packets = 0;
  int rejected = 0;
  int pps = 0;
  int _windowCount = 0;
  int? rtt;
  int rumbleLarge = 0;
  int rumbleSmall = 0;
  int? xboxIndex;
  DateTime? joinedAt;

  bool get active => session != null;
}

/// The Windows host: discovery responder, TCP control server, UDP input
/// receiver, and owner of the virtual pads.
class HostServer extends ChangeNotifier {
  HostServer({required this.padFactory, this.storageDir, HostSettings? settings})
      : settings = settings ?? HostSettings() {
    for (var i = 1; i <= kMaxPlayers; i++) {
      players[i] = PlayerState(i);
    }
  }

  final PadFactory padFactory;
  final Directory? storageDir;
  HostSettings settings;

  final Map<int, PlayerState> players = {};
  final Set<PhoneSession> sessions = {};
  final Map<String, LayoutProfile> profiles = {};
  final List<LogEntry> log = [];
  List<String> lanAddresses = [];

  ServerSocket? _tcp;
  RawDatagramSocket? _udp;
  RawDatagramSocket? _discovery;
  final List<Timer> _timers = [];
  bool _dirty = false;
  String? startError;
  bool running = false;

  int tcpPort = kTcpPort;
  int udpPort = kUdpPort;
  int discoveryPort = kDiscoveryPort;

  String get displayName => settings.hostName.isNotEmpty ? settings.hostName : Platform.localHostname;

  int get activeCount => players.values.where((p) => p.active).length;

  Future<void> start({int? tcp, int? udp, int? discovery}) async {
    tcpPort = tcp ?? tcpPort;
    udpPort = udp ?? udpPort;
    discoveryPort = discovery ?? discoveryPort;
    _loadState();
    try {
      _tcp = await ServerSocket.bind(InternetAddress.anyIPv4, tcpPort);
      tcpPort = _tcp!.port;
      _tcp!.listen(_onClient, onError: (Object e) => addLog('TCP error: $e', level: 2));

      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      udpPort = _udp!.port;
      _udp!.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        Datagram? d;
        while ((d = _udp!.receive()) != null) {
          _onInput(d!.data);
        }
      });

      try {
        _discovery = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
        _discovery!.broadcastEnabled = true;
        discoveryPort = _discovery!.port;
        _discovery!.listen((ev) {
          if (ev != RawSocketEvent.read) return;
          Datagram? d;
          while ((d = _discovery!.receive()) != null) {
            _onDiscovery(d!);
          }
        });
      } catch (e) {
        addLog('Auto-discovery unavailable (port $discoveryPort busy). Phones can still connect by IP.', level: 1);
      }
      running = true;
      addLog('Listening: TCP $tcpPort, UDP $udpPort, discovery $discoveryPort');
    } catch (e) {
      startError = 'Could not open network ports ($e). Is another VController host already running?';
      addLog(startError!, level: 2);
    }

    await refreshAddresses();
    _timers.add(Timer.periodic(const Duration(milliseconds: 100), (_) => _watchdog()));
    _timers.add(Timer.periodic(const Duration(seconds: 1), (_) => _perSecond()));
    _timers.add(Timer.periodic(const Duration(milliseconds: 33), (_) {
      if (_dirty) {
        _dirty = false;
        notifyListeners();
      }
    }));
    markDirty();
  }

  Future<void> stop() async {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    for (final s in sessions.toList()) {
      s.send({'t': 'kicked', 'reason': 'Host closed'});
      _closeSession(s);
    }
    for (final p in players.values) {
      p.unplugTimer?.cancel();
      p.holdTimer?.cancel();
      p.pad?.reset();
      p.pad?.unplug();
      p.pad = null;
    }
    await _tcp?.close();
    _udp?.close();
    _discovery?.close();
    running = false;
  }

  void markDirty() => _dirty = true;

  void addLog(String text, {int level = 0}) {
    log.add(LogEntry(text, level: level));
    if (log.length > 300) log.removeRange(0, log.length - 300);
    markDirty();
  }

  // ---------------------------------------------------------------- network

  Future<void> refreshAddresses() async {
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      int score(NetworkInterface i) {
        final n = i.name.toLowerCase();
        var s = 0;
        if (RegExp(r'wi-?fi|wlan|wireless').hasMatch(n)) s += 100;
        if (n.contains('ethernet')) s += 40;
        if (RegExp(r'virtual|vmware|hyper-v|vethernet|loopback|tap|tun|wsl|bluetooth').hasMatch(n)) s -= 100;
        return s;
      }

      ifaces.sort((a, b) => score(b) - score(a));
      lanAddresses = [
        for (final i in ifaces)
          for (final a in i.addresses)
            // 192.168.56.x is VirtualBox's host-only network: never reachable from a phone.
            if (!a.isLoopback && !a.isLinkLocal && !a.address.startsWith('192.168.56.')) a.address,
      ];
    } catch (_) {
      lanAddresses = [];
    }
    markDirty();
  }

  void _onDiscovery(Datagram d) {
    final text = utf8.decode(d.data, allowMalformed: true).trim();
    if (text != kDiscoveryQuery) return;
    final reply = jsonEncode({
      'vctrl': kProtocolVersion,
      'name': displayName,
      'tcp': tcpPort,
      'udp': udpPort,
      'pin': settings.pinEnabled,
      'players': activeCount,
      'max': kMaxPlayers,
    });
    try {
      _discovery?.send(utf8.encode(reply), d.address, d.port);
    } catch (_) {}
  }

  void _onClient(Socket socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    final s = PhoneSession(socket);
    sessions.add(s);
    s.send({
      't': 'welcome',
      'v': kProtocolVersion,
      'host': displayName,
      'pin': settings.pinEnabled,
      'max': kMaxPlayers,
      'udp': udpPort,
    });
    s.send(_lobbyMessage());
    s.send(_profilesMessage());

    socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen(
      (line) {
        if (line.length > 64 * 1024) return;
        final msg = decodeMessage(line);
        if (msg != null) _onMessage(s, msg);
      },
      onDone: () => _closeSession(s),
      onError: (_) => _closeSession(s),
      cancelOnError: true,
    );
    markDirty();
  }

  void _closeSession(PhoneSession s) {
    if (s.closed) return;
    s.closed = true;
    sessions.remove(s);
    final slot = s.slot;
    if (slot != null) _releaseSlot(slot, s, reason: 'disconnected');
    try {
      s.socket.destroy();
    } catch (_) {}
    markDirty();
  }

  void _onMessage(PhoneSession s, Map<String, Object?> msg) {
    switch (msg['t']) {
      case 'hello':
        s.device = sanitizeName(msg['device'], max: 40, fallback: 'Phone');
      case 'join':
        _join(s, msg);
      case 'leave':
        final slot = s.slot;
        if (slot != null) _releaseSlot(slot, s, reason: 'left');
      case 'ping':
        s.send({'t': 'pong', 'ts': msg['ts']});
        final slot = s.slot;
        final rtt = (msg['rtt'] as num?)?.toInt();
        if (slot != null && rtt != null) {
          players[slot]!.rtt = rtt.clamp(0, 9999);
          markDirty();
        }
      case 'profiles_get':
        s.send(_profilesMessage());
      case 'profile_save':
        _saveProfile(s, msg);
      case 'profile_load':
        final p = profiles[msg['id']?.toString()];
        if (p == null) {
          s.send({'t': 'error', 'msg': 'Profile not found'});
        } else {
          s.send({'t': 'profile', 'id': p.id, 'name': p.name, 'mode': p.mode, 'layout': p.layout});
        }
      case 'profile_delete':
        if (profiles.remove(msg['id']?.toString()) != null) {
          _saveProfiles();
          _broadcast(_profilesMessage());
        }
    }
  }

  void _join(PhoneSession s, Map<String, Object?> msg) {
    final slot = (msg['slot'] as num?)?.toInt() ?? 0;
    if (slot < 1 || slot > kMaxPlayers) {
      s.send({'t': 'error', 'msg': 'Invalid slot'});
      return;
    }
    if (settings.pinEnabled && msg['pin']?.toString() != settings.pin) {
      s.send({'t': 'error', 'code': 'pin', 'msg': 'Wrong PIN. Check the PIN on the host screen.'});
      addLog('Rejected ${s.address}: wrong PIN', level: 1);
      return;
    }
    final p = players[slot]!;
    if (p.session != null && p.session != s) {
      s.send({'t': 'error', 'code': 'taken', 'msg': 'P$slot is already taken by ${p.name}'});
      return;
    }
    final previous = s.slot;
    if (previous != null && previous != slot) _releaseSlot(previous, s, reason: 'switched slot');

    p.unplugTimer?.cancel();
    p.unplugTimer = null;
    if (p.pad == null) {
      p.pad = padFactory(slot);
      if (p.pad == null) {
        s.send({
          't': 'error',
          'code': 'pad',
          'msg': 'The host could not create a virtual Xbox controller. Is ViGEmBus installed?',
        });
        addLog('P$slot: virtual controller unavailable', level: 2);
        return;
      }
    }
    p.session = s;
    p.name = sanitizeName(msg['name'], fallback: 'Player $slot');
    p.mode = msg['mode'] == 'wheel' ? 'wheel' : 'gamepad';
    p.token = math.Random.secure().nextInt(0x7FFFFFFF) + 1;
    p.haveSeq = false;
    p.stalled = false;
    p.lastPacket = DateTime.now();
    p.frame = InputFrame.neutral(slot);
    p.hold.reset();
    p.packets = 0;
    p.rejected = 0;
    p.rumbleLarge = p.rumbleSmall = 0;
    p.joinedAt = DateTime.now();
    p.pad!.reset();
    p.xboxIndex = p.pad!.userIndex;
    s.slot = slot;

    s.send({'t': 'joined', 'slot': slot, 'token': p.token, 'color': slotColor(slot), 'xbox': p.xboxIndex});
    addLog('P$slot joined: ${p.name} (${p.mode}) from ${s.address}');
    _broadcast(_lobbyMessage());
  }

  void _releaseSlot(int slot, PhoneSession s, {required String reason}) {
    final p = players[slot]!;
    if (p.session != s) return;
    p.session = null;
    s.slot = null;
    p.token = 0;
    p.rtt = null;
    p.holdTimer?.cancel();
    p.hold.reset();
    p.frame = InputFrame.neutral(slot);
    p.pad?.reset();
    final delay = settings.unplugDelaySeconds;
    if (delay <= 0) {
      p.pad?.unplug();
      p.pad = null;
    } else {
      p.unplugTimer?.cancel();
      p.unplugTimer = Timer(Duration(seconds: delay), () {
        if (p.session == null) {
          p.pad?.unplug();
          p.pad = null;
          p.xboxIndex = null;
          addLog('P$slot virtual controller unplugged');
        }
      });
    }
    addLog('P$slot ${p.name} $reason', level: reason == 'disconnected' ? 1 : 0);
    _broadcast(_lobbyMessage());
  }

  /// Dashboard action: disconnect a player.
  void kick(int slot) {
    final s = players[slot]?.session;
    if (s == null) return;
    s.send({'t': 'kicked', 'reason': 'Removed by host'});
    _releaseSlot(slot, s, reason: 'was removed by host');
    Future.delayed(const Duration(milliseconds: 200), () => _closeSession(s));
  }

  /// Dashboard action: buzz the phone so a player can identify it.
  void identify(int slot) {
    players[slot]?.session?.send({'t': 'rumble', 'l': 200, 's': 200, 'ms': 400});
  }

  /// Forwarded from ViGEm when a game sets force-feedback motors.
  void onRumble(int slot, int large, int small) {
    final p = players[slot];
    if (p == null) return;
    p.rumbleLarge = large;
    p.rumbleSmall = small;
    p.session?.send({'t': 'rumble', 'l': large, 's': small});
    markDirty();
  }

  // ------------------------------------------------------------------ input

  void _onInput(Uint8List data) {
    final f = InputFrame.decode(data);
    if (f == null) return;
    final p = players[f.slot]!;
    if (!p.active || p.token == 0 || f.token != p.token) {
      p.rejected++;
      return;
    }
    if (p.haveSeq && !isNewerSeq(f.seq, p.lastSeq)) {
      p.rejected++; // late / duplicated datagram
      return;
    }
    p.haveSeq = true;
    p.lastSeq = f.seq;
    p.lastPacket = DateTime.now();
    p.packets++;
    p._windowCount++;
    if (p.stalled) {
      p.stalled = false;
      addLog('P${p.slot} input resumed');
    }
    p.frame = f;
    _submit(p);
  }

  void _submit(PlayerState p) {
    final pad = p.pad;
    if (pad == null) return;
    final (mask, recheck) = p.hold.apply(p.frame.buttons, DateTime.now());
    final f = p.frame;
    pad.update(buttons: mask, lt: f.lt, rt: f.rt, lx: f.lx, ly: f.ly, rx: f.rx, ry: f.ry);
    p.holdTimer?.cancel();
    p.holdTimer = recheck == null ? null : Timer(recheck, () => _submit(p));
    markDirty();
  }

  void _watchdog() {
    final now = DateTime.now();
    for (final p in players.values) {
      if (!p.active || p.stalled) continue;
      if (now.difference(p.lastPacket) > kInputStallTimeout) {
        p.stalled = true;
        if (!p.frame.isNeutral) {
          p.frame = InputFrame.neutral(p.slot);
          p.hold.reset();
          p.holdTimer?.cancel();
          p.pad?.reset();
        }
        addLog('P${p.slot} input stalled — controls released', level: 1);
      }
    }
  }

  void _perSecond() {
    for (final p in players.values) {
      p.pps = p._windowCount;
      p._windowCount = 0;
      if (p.pad != null && p.active) {
        final idx = p.pad!.userIndex;
        if (idx != p.xboxIndex) {
          p.xboxIndex = idx;
          p.session?.send({'t': 'xbox', 'xbox': idx});
        }
      }
    }
    _broadcast(_lobbyMessage());
    markDirty();
  }

  // --------------------------------------------------------------- messages

  Map<String, Object?> _lobbyMessage() => {
        't': 'lobby',
        'slots': [
          for (final p in players.values)
            LobbySlot(
              slot: p.slot,
              taken: p.active,
              name: p.active ? p.name : '',
              mode: p.active ? p.mode : '',
              ping: p.rtt,
              xboxIndex: p.active ? p.xboxIndex : null,
            ).toJson(),
        ],
      };

  Map<String, Object?> _profilesMessage() {
    final list = profiles.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return {
      't': 'profiles',
      'list': [for (final p in list) p.summary()],
    };
  }

  void _broadcast(Map<String, Object?> msg) {
    final bytes = encodeMessage(msg);
    for (final s in sessions) {
      if (s.closed) continue;
      try {
        s.socket.add(bytes);
      } catch (_) {}
    }
  }

  void _saveProfile(PhoneSession s, Map<String, Object?> msg) {
    final name = sanitizeProfileName(msg['name']);
    final layout = msg['layout'];
    if (name.isEmpty || layout is! Map) {
      s.send({'t': 'error', 'msg': 'Profile name required'});
      return;
    }
    final slot = s.slot;
    final owner = slot != null ? players[slot]!.name : sanitizeName(msg['owner'], fallback: 'Shared');
    final mode = msg['mode'] == 'wheel' ? 'wheel' : 'gamepad';
    final id = '$owner::$mode::$name';
    profiles[id] = LayoutProfile(
      id: id,
      name: name,
      owner: owner,
      mode: mode,
      layout: Map<String, Object?>.from(layout),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _saveProfiles();
    s.send({'t': 'info', 'msg': 'Profile "$name" saved on host'});
    _broadcast(_profilesMessage());
    addLog('Profile saved: $name by $owner');
  }

  // ---------------------------------------------------------------- storage

  File? _file(String name) => storageDir == null ? null : File('${storageDir!.path}${Platform.pathSeparator}$name');

  void _loadState() {
    try {
      final f = _file('host_settings.json');
      if (f != null && f.existsSync()) settings = HostSettings.fromJson(jsonDecode(f.readAsStringSync()));
    } catch (_) {}
    try {
      final f = _file('profiles.json');
      if (f != null && f.existsSync()) {
        final raw = jsonDecode(f.readAsStringSync());
        if (raw is List) {
          for (final item in raw) {
            final p = LayoutProfile.fromJson(item);
            if (p != null && p.id.isNotEmpty) profiles[p.id] = p;
          }
        }
      }
    } catch (_) {}
  }

  void saveSettings() {
    _write('host_settings.json', jsonEncode(settings.toJson()));
    _broadcastWelcomeFlags();
    markDirty();
  }

  void _broadcastWelcomeFlags() =>
      _broadcast({'t': 'host', 'host': displayName, 'pin': settings.pinEnabled});

  void _saveProfiles() => _write('profiles.json', jsonEncode([for (final p in profiles.values) p.toJson()]));

  void deleteProfile(String id) {
    if (profiles.remove(id) != null) {
      _saveProfiles();
      _broadcast(_profilesMessage());
      markDirty();
    }
  }

  void _write(String name, String content) {
    final f = _file(name);
    if (f == null) return;
    try {
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp')..writeAsStringSync(content, flush: true);
      tmp.renameSync(f.path);
    } catch (e) {
      addLog('Could not save $name: $e', level: 2);
    }
  }
}
