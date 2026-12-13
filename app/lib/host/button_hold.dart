/// Keeps every digital button held for at least [minHold] so very quick taps
/// are never missed by games that poll the controller slowly.
class MinHoldFilter {
  MinHoldFilter({this.minHold = const Duration(milliseconds: 35)});

  final Duration minHold;
  final Map<int, DateTime> _pressedAt = {};
  int _held = 0;

  /// Bits that are released by the phone but still being held.
  int get pendingMask => _held;

  /// Returns the mask to send to the pad, and when it should be re-evaluated
  /// (null if no button is being artificially held).
  (int mask, Duration? recheckIn) apply(int incoming, DateTime now) {
    var out = incoming;
    Duration? soonest;
    _held = 0;

    for (var bit = 1; bit <= 0x8000; bit <<= 1) {
      final down = incoming & bit != 0;
      if (down) {
        _pressedAt.putIfAbsent(bit, () => now);
        continue;
      }
      final started = _pressedAt[bit];
      if (started == null) continue;
      final remaining = minHold - now.difference(started);
      if (remaining > Duration.zero) {
        out |= bit;
        _held |= bit;
        if (soonest == null || remaining < soonest) soonest = remaining;
      } else {
        _pressedAt.remove(bit);
      }
    }
    return (out, soonest);
  }

  void reset() {
    _pressedAt.clear();
    _held = 0;
  }
}
