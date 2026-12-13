import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../shared/protocol.dart';
import 'native.dart';

class DiscoveredHost {
  DiscoveredHost({
    required this.address,
    required this.name,
    required this.tcpPort,
    required this.pinRequired,
    required this.players,
    required this.maxPlayers,
  }) : seen = DateTime.now();

  final String address;
  final String name;
  final int tcpPort;
  final bool pinRequired;
  final int players;
  final int maxPlayers;
  DateTime seen;
}

/// Finds hosts on the local network by UDP broadcast.
class Discovery extends ChangeNotifier {
  RawDatagramSocket? _sock;
  Timer? _timer;
  final Map<String, DiscoveredHost> hosts = {};
  bool running = false;

  List<DiscoveredHost> get list => hosts.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  Future<void> start() async {
    if (running) return;
    running = true;
    try {
      await NativeBridge.multicastLock(true);
      _sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _sock!.broadcastEnabled = true;
      _sock!.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        Datagram? d;
        while ((d = _sock?.receive()) != null) {
          _onReply(d!);
        }
      });
      _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) => _query());
      _query();
    } catch (_) {
      running = false;
    }
  }

  Future<void> _query() async {
    final targets = {'255.255.255.255', ...await NativeBridge.broadcastAddresses()};
    final data = utf8.encode(kDiscoveryQuery);
    for (final t in targets) {
      try {
        _sock?.send(data, InternetAddress(t), kDiscoveryPort);
      } catch (_) {}
    }
    final before = hosts.length;
    hosts.removeWhere((_, h) => DateTime.now().difference(h.seen) > const Duration(seconds: 5));
    if (hosts.length != before) notifyListeners();
  }

  void _onReply(Datagram d) {
    try {
      final j = jsonDecode(utf8.decode(d.data));
      if (j is! Map || j['vctrl'] == null) return;
      final addr = d.address.address;
      hosts[addr] = DiscoveredHost(
        address: addr,
        name: sanitizeName(j['name'], max: 32, fallback: addr),
        tcpPort: (j['tcp'] as num?)?.toInt() ?? kTcpPort,
        pinRequired: j['pin'] == true,
        players: (j['players'] as num?)?.toInt() ?? 0,
        maxPlayers: (j['max'] as num?)?.toInt() ?? kMaxPlayers,
      );
      notifyListeners();
    } catch (_) {}
  }

  void stop() {
    running = false;
    _timer?.cancel();
    _timer = null;
    _sock?.close();
    _sock = null;
    NativeBridge.multicastLock(false);
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

enum ClientStatus { idle, connecting, connected, joined, reconnecting }

sealed class ClientEvent {}

class RumbleEvent extends ClientEvent {
  RumbleEvent(this.large, this.small, this.ms);
  final int large, small;
  final int? ms;
}

class MessageEvent extends ClientEvent {
  MessageEvent(this.text, {this.error = false, this.code});
  final String text;
  final bool error;
  final String? code;
}

class KickedEvent extends ClientEvent {
  KickedEvent(this.reason);
  final String reason;
}

class ProfileEvent extends ClientEvent {
  ProfileEvent(this.name, this.mode, this.layout);
  final String name;
  final String mode;
  final Map<String, Object?> layout;
}

class ProfileSummary {
  const ProfileSummary(this.id, this.name, this.owner, this.mode);
  final String id, name, owner, mode;
}

/// TCP control connection + UDP input sender for one host.
class ControllerClient extends ChangeNotifier {
  ClientStatus status = ClientStatus.idle;
  String? hostAddress;
  int tcpPort = kTcpPort;
  int udpPort = kUdpPort;
  String hostName = '';
  bool pinRequired = false;
  List<LobbySlot> lobby = const [];
  List<ProfileSummary> profiles = const [];
  int? slot;
  int token = 0;
  int? xboxIndex;
  int? rtt;
  String? lastError;
  String deviceName = 'Phone';

  final _events = StreamController<ClientEvent>.broadcast();
  Stream<ClientEvent> get events => _events.stream;

  Socket? _sock;
  RawDatagramSocket? _udp;
  InternetAddress? _udpTarget;
  StreamSubscription<String>? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Map<String, Object?>? _joinRequest;
  bool _wantConnected = false;
  int _seq = 0;
  InputFrame? _lastSent;
  DateTime _lastSentAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isJoined => status == ClientStatus.joined && slot != null;

  Future<bool> connect(String address, {int port = kTcpPort}) async {
    await disconnect();
    hostAddress = address.trim();
    tcpPort = port;
    _wantConnected = true;
    status = ClientStatus.connecting;
    lastError = null;
    notifyListeners();
    return _open();
  }

  Future<bool> _open() async {
    final address = hostAddress;
    if (address == null) return false;
    try {
      final sock = await Socket.connect(address, tcpPort, timeout: const Duration(seconds: 3));
      sock.setOption(SocketOption.tcpNoDelay, true);
      _sock = sock;
      _udpTarget = sock.remoteAddress;
      _udp ??= await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _sub = sock.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen(
            _onLine,
            onDone: _onClosed,
            onError: (_) => _onClosed(),
            cancelOnError: true,
          );
      _send({'t': 'hello', 'v': kProtocolVersion, 'device': deviceName});
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 1), (_) => _ping());
      _ping();
      if (status != ClientStatus.reconnecting || _joinRequest == null) {
        status = ClientStatus.connected;
      }
      notifyListeners();
      return true;
    } catch (e) {
      if (status == ClientStatus.reconnecting) {
        _scheduleReconnect();
      } else {
        status = ClientStatus.idle;
        lastError = 'Could not reach $address. Check that the host app is running and both devices share Wi-Fi.';
        _wantConnected = false;
      }
      notifyListeners();
      return false;
    }
  }

  void _onClosed() {
    _pingTimer?.cancel();
    _sub?.cancel();
    _sub = null;
    _sock?.destroy();
    _sock = null;
    if (_wantConnected && _joinRequest != null) {
      // Dropped mid-game: keep trying and rejoin the same slot.
      status = ClientStatus.reconnecting;
      slot = null;
      token = 0;
      _scheduleReconnect();
    } else if (_wantConnected) {
      status = ClientStatus.idle;
      lastError = 'Connection to host lost';
      _wantConnected = false;
    }
    notifyListeners();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(milliseconds: 1500), () {
      if (_wantConnected && status == ClientStatus.reconnecting) _open();
    });
  }

  Future<void> disconnect() async {
    _wantConnected = false;
    _joinRequest = null;
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    if (slot != null) _send({'t': 'leave'});
    await _sub?.cancel();
    _sub = null;
    try {
      await _sock?.flush();
    } catch (_) {}
    _sock?.destroy();
    _sock = null;
    slot = null;
    token = 0;
    rtt = null;
    lobby = const [];
    status = ClientStatus.idle;
    notifyListeners();
  }

  void join({required int slot, required String name, required String mode, String? pin}) {
    _joinRequest = {'t': 'join', 'slot': slot, 'name': name, 'mode': mode, 'pin': pin};
    _send(_joinRequest!);
  }

  /// Leave the slot but stay connected (back to lobby).
  void leave() {
    _joinRequest = null;
    if (slot != null) _send({'t': 'leave'});
    slot = null;
    token = 0;
    if (status == ClientStatus.joined) status = ClientStatus.connected;
    notifyListeners();
  }

  void requestProfiles() => _send({'t': 'profiles_get'});
  void saveProfile(String name, String mode, Map<String, Object?> layout) =>
      _send({'t': 'profile_save', 'name': name, 'mode': mode, 'layout': layout});
  void loadProfile(String id) => _send({'t': 'profile_load', 'id': id});
  void deleteProfile(String id) => _send({'t': 'profile_delete', 'id': id});

  void _ping() => _send({'t': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch, 'rtt': rtt});

  void _send(Map<String, Object?> msg) {
    try {
      _sock?.add(encodeMessage(msg));
    } catch (_) {}
  }

  void _onLine(String line) {
    final m = decodeMessage(line);
    if (m == null) return;
    switch (m['t']) {
      case 'welcome':
        hostName = m['host']?.toString() ?? hostAddress ?? '';
        pinRequired = m['pin'] == true;
        udpPort = (m['udp'] as num?)?.toInt() ?? kUdpPort;
        final rejoin = _joinRequest;
        if (status == ClientStatus.reconnecting && rejoin != null) _send(rejoin);
      case 'host':
        hostName = m['host']?.toString() ?? hostName;
        pinRequired = m['pin'] == true;
      case 'lobby':
        final slots = m['slots'];
        if (slots is List) {
          lobby = [for (final s in slots) if (s is Map<String, Object?>) LobbySlot.fromJson(s)];
        }
      case 'joined':
        slot = (m['slot'] as num?)?.toInt();
        token = (m['token'] as num?)?.toInt() ?? 0;
        xboxIndex = (m['xbox'] as num?)?.toInt();
        _seq = 0;
        _lastSent = null;
        status = ClientStatus.joined;
        lastError = null;
      case 'xbox':
        xboxIndex = (m['xbox'] as num?)?.toInt();
      case 'pong':
        final ts = (m['ts'] as num?)?.toInt();
        if (ts != null) rtt = (DateTime.now().millisecondsSinceEpoch - ts).clamp(0, 9999);
      case 'rumble':
        _events.add(RumbleEvent(
            (m['l'] as num?)?.toInt() ?? 0, (m['s'] as num?)?.toInt() ?? 0, (m['ms'] as num?)?.toInt()));
        return;
      case 'error':
        final text = m['msg']?.toString() ?? 'Error';
        lastError = text;
        if (status == ClientStatus.reconnecting) {
          // e.g. slot taken while we were away — give up on auto-rejoin.
          _joinRequest = null;
          status = ClientStatus.connected;
        }
        _events.add(MessageEvent(text, error: true, code: m['code']?.toString()));
      case 'info':
        _events.add(MessageEvent(m['msg']?.toString() ?? ''));
        return;
      case 'kicked':
        _joinRequest = null;
        slot = null;
        token = 0;
        status = ClientStatus.connected;
        _events.add(KickedEvent(m['reason']?.toString() ?? 'Disconnected by host'));
      case 'profiles':
        final list = m['list'];
        if (list is List) {
          profiles = [
            for (final p in list)
              if (p is Map)
                ProfileSummary(p['id']?.toString() ?? '', p['name']?.toString() ?? '', p['owner']?.toString() ?? '',
                    p['mode']?.toString() ?? 'gamepad'),
          ];
        }
      case 'profile':
        final layout = m['layout'];
        if (layout is Map) {
          _events.add(ProfileEvent(
              m['name']?.toString() ?? '', m['mode']?.toString() ?? 'gamepad', Map<String, Object?>.from(layout)));
        }
        return;
    }
    notifyListeners();
  }

  /// Sends the controller state if it changed, or as a keep-alive.
  void pushState({
    required int buttons,
    required double lt,
    required double rt,
    required double lx,
    required double ly,
    required double rx,
    required double ry,
  }) {
    final s = slot;
    final udp = _udp;
    final target = _udpTarget;
    if (s == null || token == 0 || udp == null || target == null || status != ClientStatus.joined) return;
    final frame = InputFrame.fromNormalized(
        slot: s, token: token, seq: _seq + 1, buttons: buttons, lt: lt, rt: rt, lx: lx, ly: ly, rx: rx, ry: ry);
    final now = DateTime.now();
    final last = _lastSent;
    if (last != null && last.sameStateAs(frame) && now.difference(_lastSentAt) < kKeepAliveInterval) return;
    try {
      // send() returns 0 if the socket is momentarily busy; leave _lastSent
      // untouched so the next tick (8 ms later) retries the same state.
      if (udp.send(frame.encode(), target, udpPort) > 0) {
        _seq = (_seq + 1) & 0xFFFFFFFF;
        _lastSent = frame;
        _lastSentAt = now;
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    disconnect();
    _udp?.close();
    _events.close();
    super.dispose();
  }
}
