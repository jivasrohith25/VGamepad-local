// Wire protocol shared by the Android controller and the Windows host.
//
// Transport:
//   * UDP  [kDiscoveryPort]  phone broadcasts [kDiscoveryQuery]; host answers
//                            with a JSON description of itself.
//   * TCP  [kTcpPort]        newline-delimited JSON control messages
//                            (join, lobby, ping, rumble, profiles...).
//   * UDP  [kUdpPort]        fixed 24-byte binary input frames, sent at up to
//                            ~125 Hz while a phone is joined.

import 'dart:convert';
import 'dart:typed_data';

const int kTcpPort = 39500;
const int kUdpPort = 39501;
const int kDiscoveryPort = 39502;
const int kProtocolVersion = 1;
const int kMaxPlayers = 8;
const String kDiscoveryQuery = 'VCTRL_DISCOVER_1';

/// How long the host keeps the last input before treating a phone as stalled
/// and releasing every control (prevents stuck buttons on Wi-Fi dropouts).
const Duration kInputStallTimeout = Duration(milliseconds: 900);

/// The phone re-sends its current state at least this often, even when idle.
const Duration kKeepAliveInterval = Duration(milliseconds: 100);

const List<int> kSlotColors = [
  0xFFD7A84B, // 1 gold
  0xFF3A86FF, // 2 blue
  0xFFEF4444, // 3 red
  0xFF2A9D8F, // 4 teal
  0xFF8B5CF6, // 5 violet
  0xFFFF8C00, // 6 orange
  0xFFEC4899, // 7 pink
  0xFF84CC16, // 8 lime
];

int slotColor(int slot) => kSlotColors[(slot - 1).clamp(0, kSlotColors.length - 1)];

/// Xbox 360 actions a control can produce. Digital buttons use XUSB bit
/// values so the host can hand the mask straight to ViGEm. LT/RT are analog
/// triggers; when a digital control is mapped to them it presses fully.
enum XAction {
  a('A', 0x1000),
  b('B', 0x2000),
  x('X', 0x4000),
  y('Y', 0x8000),
  lb('LB', 0x0100),
  rb('RB', 0x0200),
  lt('LT', 0),
  rt('RT', 0),
  start('Start', 0x0010),
  back('Back', 0x0020),
  guide('Guide', 0x0400),
  ls('LS click', 0x0040),
  rs('RS click', 0x0080),
  up('D-pad Up', 0x0001),
  down('D-pad Down', 0x0002),
  left('D-pad Left', 0x0004),
  right('D-pad Right', 0x0008),
  none('Disabled', 0);

  const XAction(this.label, this.bit);
  final String label;
  final int bit;

  static XAction parse(Object? value, XAction fallback) {
    final s = value?.toString().toLowerCase();
    for (final a in XAction.values) {
      if (a.name == s) return a;
    }
    return fallback;
  }
}

const int kDpadMask = 0x000F;

int _axis(double v) {
  final c = v.isNaN ? 0.0 : v.clamp(-1.0, 1.0);
  return c >= 1.0 ? 32767 : (c <= -1.0 ? -32768 : (c * 32767).round());
}

int _trigger(double v) => ((v.isNaN ? 0.0 : v.clamp(0.0, 1.0)) * 255).round();

/// One snapshot of a controller. Axes use XInput conventions: X right is
/// positive, Y up is positive.
class InputFrame {
  InputFrame({
    required this.slot,
    required this.token,
    required this.seq,
    this.buttons = 0,
    this.lt = 0,
    this.rt = 0,
    this.lx = 0,
    this.ly = 0,
    this.rx = 0,
    this.ry = 0,
  });

  static const int byteLength = 24;
  static const int _magic0 = 0x56; // 'V'
  static const int _magic1 = 0x43; // 'C'

  final int slot;
  final int token;
  final int seq;
  final int buttons; // XUSB bitmask
  final int lt; // 0..255
  final int rt; // 0..255
  final int lx; // int16
  final int ly;
  final int rx;
  final int ry;

  factory InputFrame.fromNormalized({
    required int slot,
    required int token,
    required int seq,
    required int buttons,
    required double lt,
    required double rt,
    required double lx,
    required double ly,
    required double rx,
    required double ry,
  }) {
    return InputFrame(
      slot: slot,
      token: token,
      seq: seq,
      buttons: buttons & 0xFFFF,
      lt: _trigger(lt),
      rt: _trigger(rt),
      lx: _axis(lx),
      ly: _axis(ly),
      rx: _axis(rx),
      ry: _axis(ry),
    );
  }

  static InputFrame neutral(int slot) => InputFrame(slot: slot, token: 0, seq: 0);

  bool get isNeutral =>
      buttons == 0 && lt == 0 && rt == 0 && lx == 0 && ly == 0 && rx == 0 && ry == 0;

  InputFrame copyWith({int? buttons, int? lt, int? rt}) => InputFrame(
        slot: slot,
        token: token,
        seq: seq,
        buttons: buttons ?? this.buttons,
        lt: lt ?? this.lt,
        rt: rt ?? this.rt,
        lx: lx,
        ly: ly,
        rx: rx,
        ry: ry,
      );

  /// True when two frames would produce the same controller state.
  bool sameStateAs(InputFrame o) =>
      buttons == o.buttons &&
      lt == o.lt &&
      rt == o.rt &&
      lx == o.lx &&
      ly == o.ly &&
      rx == o.rx &&
      ry == o.ry;

  Uint8List encode() {
    final data = ByteData(byteLength);
    data.setUint8(0, _magic0);
    data.setUint8(1, _magic1);
    data.setUint8(2, kProtocolVersion);
    data.setUint8(3, slot & 0xFF);
    data.setUint32(4, token & 0xFFFFFFFF, Endian.little);
    data.setUint32(8, seq & 0xFFFFFFFF, Endian.little);
    data.setUint16(12, buttons & 0xFFFF, Endian.little);
    data.setUint8(14, lt & 0xFF);
    data.setUint8(15, rt & 0xFF);
    data.setInt16(16, lx, Endian.little);
    data.setInt16(18, ly, Endian.little);
    data.setInt16(20, rx, Endian.little);
    data.setInt16(22, ry, Endian.little);
    return data.buffer.asUint8List();
  }

  /// Returns null for anything that is not a valid frame.
  static InputFrame? decode(Uint8List bytes) {
    if (bytes.length != byteLength) return null;
    final d = ByteData.sublistView(bytes);
    if (d.getUint8(0) != _magic0 || d.getUint8(1) != _magic1) return null;
    if (d.getUint8(2) != kProtocolVersion) return null;
    final slot = d.getUint8(3);
    if (slot < 1 || slot > kMaxPlayers) return null;
    return InputFrame(
      slot: slot,
      token: d.getUint32(4, Endian.little),
      seq: d.getUint32(8, Endian.little),
      buttons: d.getUint16(12, Endian.little),
      lt: d.getUint8(14),
      rt: d.getUint8(15),
      lx: d.getInt16(16, Endian.little),
      ly: d.getInt16(18, Endian.little),
      rx: d.getInt16(20, Endian.little),
      ry: d.getInt16(22, Endian.little),
    );
  }
}

/// True if [seq] is newer than [last], tolerating 32-bit wrap-around.
bool isNewerSeq(int seq, int last) {
  final diff = (seq - last) & 0xFFFFFFFF;
  return diff != 0 && diff < 0x80000000;
}

/// Encodes a control message as one JSON line.
List<int> encodeMessage(Map<String, Object?> msg) => utf8.encode('${jsonEncode(msg)}\n');

/// Parses one control line; returns null for malformed input.
Map<String, Object?>? decodeMessage(String line) {
  try {
    final v = jsonDecode(line);
    if (v is Map<String, Object?> && v['t'] is String) return v;
  } catch (_) {}
  return null;
}

/// Phone-side view of one lobby slot, as broadcast by the host.
class LobbySlot {
  const LobbySlot({
    required this.slot,
    required this.taken,
    this.name = '',
    this.mode = '',
    this.ping,
    this.xboxIndex,
  });

  final int slot;
  final bool taken;
  final String name;
  final String mode;
  final int? ping;
  final int? xboxIndex;

  Map<String, Object?> toJson() => {
        'slot': slot,
        'taken': taken,
        'name': name,
        'mode': mode,
        'ping': ping,
        'xbox': xboxIndex,
      };

  static LobbySlot fromJson(Map<String, Object?> j) => LobbySlot(
        slot: (j['slot'] as num?)?.toInt() ?? 0,
        taken: j['taken'] == true,
        name: j['name']?.toString() ?? '',
        mode: j['mode']?.toString() ?? '',
        ping: (j['ping'] as num?)?.toInt(),
        xboxIndex: (j['xbox'] as num?)?.toInt(),
      );
}

String sanitizeName(Object? raw, {int max = 24, String fallback = 'Player'}) {
  final s = (raw?.toString() ?? '').replaceAll(RegExp(r'[\x00-\x1F]'), '').trim();
  if (s.isEmpty) return fallback;
  return s.length > max ? s.substring(0, max) : s;
}
