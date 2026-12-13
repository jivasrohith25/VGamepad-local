import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vcontroller/host/host_server.dart';
import 'package:vcontroller/shared/protocol.dart';

class FakePad implements PadSink {
  FakePad(this.slot);
  final int slot;
  final List<List<int>> updates = [];
  final List<DateTime> times = [];
  int resets = 0;
  bool unplugged = false;

  List<int> get last => updates.isEmpty ? const [0, 0, 0, 0, 0, 0, 0] : updates.last;

  @override
  bool update({
    required int buttons,
    required int lt,
    required int rt,
    required int lx,
    required int ly,
    required int rx,
    required int ry,
  }) {
    updates.add([buttons, lt, rt, lx, ly, rx, ry]);
    times.add(DateTime.now());
    return true;
  }

  @override
  void reset() {
    resets++;
    updates.add(const [0, 0, 0, 0, 0, 0, 0]);
    times.add(DateTime.now());
  }

  @override
  void unplug() => unplugged = true;

  @override
  int? get userIndex => slot - 1;
}

/// Minimal phone used to drive the real server over loopback.
class TestPhone {
  TestPhone._(this.socket, this.udp);

  final Socket socket;
  final RawDatagramSocket udp;
  final List<Map<String, Object?>> received = [];
  final _waiters = <(String, Completer<Map<String, Object?>>)>[];

  static Future<TestPhone> connect(int port) async {
    final s = await Socket.connect(InternetAddress.loopbackIPv4, port);
    final u = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = TestPhone._(s, u);
    s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      final m = decodeMessage(line);
      if (m == null) return;
      p.received.add(m);
      for (final w in p._waiters.toList()) {
        if (w.$1 == m['t']) {
          p._waiters.remove(w);
          w.$2.complete(m);
        }
      }
    });
    return p;
  }

  void send(Map<String, Object?> m) => socket.add(encodeMessage(m));

  Future<Map<String, Object?>> next(String type) {
    final c = Completer<Map<String, Object?>>();
    _waiters.add((type, c));
    return c.future.timeout(const Duration(seconds: 3));
  }

  /// send() returns 0 when the socket is momentarily not writable; retry.
  void input(int port, InputFrame f) {
    final bytes = f.encode();
    for (var i = 0; i < 1000; i++) {
      if (udp.send(bytes, InternetAddress.loopbackIPv4, port) > 0) return;
    }
    fail('UDP send kept returning 0');
  }

  Future<void> close() async {
    udp.close();
    await socket.close();
  }
}

Future<void> settle([int ms = 60]) => Future.delayed(Duration(milliseconds: ms));

/// Waits until [cond] holds (polling), so tests don't depend on machine load.
Future<void> eventually(bool Function() cond, {Duration timeout = const Duration(seconds: 3)}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) break;
    await Future.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late HostServer server;
  late Map<int, FakePad> pads;
  late Directory dir;

  setUp(() async {
    pads = {};
    dir = await Directory.systemTemp.createTemp('vctrl_test');
    server = HostServer(
      storageDir: dir,
      padFactory: (slot) => pads[slot] = FakePad(slot),
      settings: HostSettings(unplugDelaySeconds: 0),
    );
    await server.start(tcp: 0, udp: 0, discovery: 0);
    server.settings.unplugDelaySeconds = 0;
  });

  tearDown(() async {
    await server.stop();
    await dir.delete(recursive: true);
  });

  test('join, send input, receive it on the virtual pad, leave', () async {
    final phone = await TestPhone.connect(server.tcpPort);
    final joined = phone.next('joined');
    phone.send({'t': 'join', 'slot': 2, 'name': 'Tester', 'mode': 'wheel'});
    final j = await joined;
    expect(j['slot'], 2);
    final token = (j['token'] as num).toInt();
    expect(token, isNot(0));
    expect(server.players[2]!.name, 'Tester');
    expect(server.players[2]!.mode, 'wheel');

    phone.input(
        server.udpPort,
        InputFrame.fromNormalized(
            slot: 2, token: token, seq: 1, buttons: XAction.a.bit, lt: 0, rt: 1, lx: 0.5, ly: 0, rx: 0, ry: 0));
    await eventually(() => pads[2]!.last[0] == XAction.a.bit);
    expect(pads[2]!.last[0], XAction.a.bit);
    expect(pads[2]!.last[2], 255);
    expect(pads[2]!.last[3], (0.5 * 32767).round());

    // Wrong token and stale sequence numbers are ignored.
    phone.input(server.udpPort, InputFrame(slot: 2, token: token + 1, seq: 5, buttons: XAction.b.bit));
    phone.input(server.udpPort, InputFrame(slot: 2, token: token, seq: 1, buttons: XAction.x.bit));
    await eventually(() => server.players[2]!.rejected == 2);
    expect(pads[2]!.last[0], XAction.a.bit);
    expect(server.players[2]!.rejected, 2);

    phone.send({'t': 'leave'});
    await eventually(() => !server.players[2]!.active);
    expect(server.players[2]!.active, isFalse);
    expect(pads[2]!.unplugged, isTrue);
    await phone.close();
  });

  test('a second phone cannot steal a taken slot', () async {
    final a = await TestPhone.connect(server.tcpPort);
    final b = await TestPhone.connect(server.tcpPort);
    final aj = a.next('joined');
    a.send({'t': 'join', 'slot': 1, 'name': 'A'});
    await aj;
    final err = b.next('error');
    b.send({'t': 'join', 'slot': 1, 'name': 'B'});
    expect((await err)['code'], 'taken');
    expect(server.players[1]!.name, 'A');
    await a.close();
    await b.close();
  });

  test('PIN is enforced when enabled', () async {
    server.settings
      ..pinEnabled = true
      ..pin = '4321';
    final p = await TestPhone.connect(server.tcpPort);
    final err = p.next('error');
    p.send({'t': 'join', 'slot': 1, 'name': 'X', 'pin': '0000'});
    expect((await err)['code'], 'pin');
    final ok = p.next('joined');
    p.send({'t': 'join', 'slot': 1, 'name': 'X', 'pin': '4321'});
    expect((await ok)['slot'], 1);
    await p.close();
  });

  test('stalled input releases every control; disconnect frees the slot', () async {
    final p = await TestPhone.connect(server.tcpPort);
    final joined = p.next('joined');
    p.send({'t': 'join', 'slot': 3, 'name': 'Drop'});
    final token = ((await joined)['token'] as num).toInt();
    p.input(server.udpPort, InputFrame(slot: 3, token: token, seq: 1, buttons: XAction.y.bit, rt: 255));
    await eventually(() => pads[3]!.last[0] == XAction.y.bit);
    expect(pads[3]!.last[0], XAction.y.bit);

    await eventually(() => server.players[3]!.stalled, timeout: kInputStallTimeout * 4);
    expect(server.players[3]!.stalled, isTrue);
    expect(pads[3]!.last, [0, 0, 0, 0, 0, 0, 0]);

    p.socket.destroy();
    await eventually(() => !server.players[3]!.active);
    expect(server.players[3]!.active, isFalse);
    p.udp.close();
  });

  test('quick taps are held for the minimum time', () async {
    final p = await TestPhone.connect(server.tcpPort);
    final joined = p.next('joined');
    p.send({'t': 'join', 'slot': 4, 'name': 'Tap'});
    final token = ((await joined)['token'] as num).toInt();
    p.input(server.udpPort, InputFrame(slot: 4, token: token, seq: 1, buttons: XAction.a.bit));
    p.input(server.udpPort, InputFrame(slot: 4, token: token, seq: 2, buttons: 0));
    await eventually(() => server.players[4]!.packets == 2 && pads[4]!.last[0] == 0);
    final pad = pads[4]!;
    final pressAt = pad.times[pad.updates.indexWhere((u) => u[0] == XAction.a.bit)];
    final releaseAt = pad.times[pad.updates.lastIndexWhere((u) => u[0] == 0)];
    // The phone released after ~0 ms, but the pad saw A for at least the minimum hold.
    expect(releaseAt.difference(pressAt).inMilliseconds, greaterThanOrEqualTo(33));
    expect(pad.last[0], 0);
    await p.close();
  });

  test('profiles are saved, listed, loaded and persisted to disk', () async {
    final p = await TestPhone.connect(server.tcpPort);
    final joined = p.next('joined');
    p.send({'t': 'join', 'slot': 1, 'name': 'Owner'});
    await joined;
    final list = p.next('profiles');
    p.send({
      't': 'profile_save',
      'name': 'Drift setup!',
      'mode': 'wheel',
      'layout': {'opacity': 0.4},
    });
    final profiles = (await list)['list'] as List;
    expect(profiles, hasLength(1));
    final id = (profiles.first as Map)['id'] as String;
    expect((profiles.first as Map)['name'], 'Drift setup');

    final loaded = p.next('profile');
    p.send({'t': 'profile_load', 'id': id});
    expect(((await loaded)['layout'] as Map)['opacity'], 0.4);

    final file = File('${dir.path}${Platform.pathSeparator}profiles.json');
    expect(file.existsSync(), isTrue);
    expect(file.readAsStringSync(), contains('Drift setup'));
    await p.close();
  });

  test('discovery answers the query with host details', () async {
    final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final reply = Completer<Map<String, Object?>>();
    sock.listen((ev) {
      final d = sock.receive();
      if (d != null && !reply.isCompleted) reply.complete(jsonDecode(utf8.decode(d.data)) as Map<String, Object?>);
    });
    sock.send(utf8.encode(kDiscoveryQuery), InternetAddress.loopbackIPv4, server.discoveryPort);
    final r = await reply.future.timeout(const Duration(seconds: 3));
    expect(r['vctrl'], kProtocolVersion);
    expect(r['tcp'], server.tcpPort);
    expect(r['udp'], server.udpPort);
    sock.close();
  });
}
