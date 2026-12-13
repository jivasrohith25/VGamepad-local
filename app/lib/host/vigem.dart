// Minimal dart:ffi binding for ViGEmClient.dll (virtual Xbox 360 pads).
// Requires the ViGEmBus driver: https://github.com/nefarius/ViGEmBus/releases

import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class XusbReport extends Struct {
  @Uint16()
  external int wButtons;
  @Uint8()
  external int bLeftTrigger;
  @Uint8()
  external int bRightTrigger;
  @Int16()
  external int sThumbLX;
  @Int16()
  external int sThumbLY;
  @Int16()
  external int sThumbRX;
  @Int16()
  external int sThumbRY;
}

const int vigemErrorNone = 0x20000000;
const int vigemErrorBusNotFound = 0xE0000001;
const int vigemErrorNoFreeSlot = 0xE0000002;
const int vigemErrorBusVersionMismatch = 0xE0000008;
const int vigemErrorBusAccessFailed = 0xE0000009;

String describeVigemError(int code) {
  switch (code) {
    case vigemErrorNone:
      return 'OK';
    case vigemErrorBusNotFound:
      return 'ViGEmBus driver is not installed';
    case vigemErrorNoFreeSlot:
      return 'No free virtual controller slot';
    case vigemErrorBusVersionMismatch:
      return 'ViGEmBus driver version mismatch';
    case vigemErrorBusAccessFailed:
      return 'Access to ViGEmBus failed';
    default:
      return 'ViGEm error 0x${code.toRadixString(16).toUpperCase()}';
  }
}

typedef _NotifyNative = Void Function(
    Pointer<Void> client, Pointer<Void> target, Uint8 large, Uint8 small, Uint8 led, Pointer<Void> user);

typedef RumbleHandler = void Function(int slot, int large, int small, int led);

enum VigemState { notLoaded, dllMissing, busMissing, error, ready }

/// One plugged-in virtual Xbox 360 controller.
class VirtualPad {
  VirtualPad._(this._vigem, this.slot, this._target);

  final Vigem _vigem;
  final int slot;
  final Pointer<Void> _target;
  bool _alive = true;

  bool get alive => _alive;

  /// XInput user index (0..3) reported by Windows, or null if unknown / >4 pads.
  int? get userIndex => _vigem._userIndex(_target);

  bool update({
    required int buttons,
    required int lt,
    required int rt,
    required int lx,
    required int ly,
    required int rx,
    required int ry,
  }) {
    if (!_alive) return false;
    return _vigem._update(_target, buttons, lt, rt, lx, ly, rx, ry);
  }

  void reset() => update(buttons: 0, lt: 0, rt: 0, lx: 0, ly: 0, rx: 0, ry: 0);

  void unplug() {
    if (!_alive) return;
    _alive = false;
    _vigem._remove(_target);
  }
}

class Vigem {
  Vigem({this.onRumble});

  RumbleHandler? onRumble;

  VigemState state = VigemState.notLoaded;
  String message = 'Not started';

  late final DynamicLibrary _lib;
  Pointer<Void> _client = nullptr;
  Pointer<XusbReport> _report = nullptr;
  NativeCallable<_NotifyNative>? _notify;

  late final Pointer<Void> Function() _alloc;
  late final void Function(Pointer<Void>) _free;
  late final int Function(Pointer<Void>) _connect;
  late final void Function(Pointer<Void>) _disconnect;
  late final Pointer<Void> Function() _x360Alloc;
  late final void Function(Pointer<Void>) _targetFree;
  late final int Function(Pointer<Void>, Pointer<Void>) _targetAdd;
  late final int Function(Pointer<Void>, Pointer<Void>) _targetRemove;
  late final int Function(Pointer<Void>, Pointer<Void>, XusbReport) _x360Update;
  late final int Function(Pointer<Void>, Pointer<Void>, Pointer<NativeFunction<_NotifyNative>>, Pointer<Void>)
      _x360Register;
  late final void Function(Pointer<Void>) _x360Unregister;
  late final int Function(Pointer<Void>, Pointer<Void>, Pointer<Uint32>) _x360UserIndex;

  bool get ready => state == VigemState.ready;

  /// Loads the DLL and connects to the bus. Safe to call again to retry.
  void start() {
    if (ready) return;
    if (state == VigemState.notLoaded || state == VigemState.dllMissing) {
      try {
        _lib = DynamicLibrary.open('ViGEmClient.dll');
        _bind();
      } catch (e) {
        state = VigemState.dllMissing;
        message = 'ViGEmClient.dll could not be loaded ($e)';
        return;
      }
    }
    if (_client == nullptr) _client = _alloc();
    if (_client == nullptr) {
      state = VigemState.error;
      message = 'vigem_alloc failed';
      return;
    }
    final err = _connect(_client);
    if (err != vigemErrorNone) {
      state = err == vigemErrorBusNotFound ? VigemState.busMissing : VigemState.error;
      message = describeVigemError(err);
      return;
    }
    _report = calloc<XusbReport>();
    _notify = NativeCallable<_NotifyNative>.listener(_onNotify);
    state = VigemState.ready;
    message = 'ViGEmBus connected';
  }

  void _bind() {
    _alloc = _lib.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>('vigem_alloc');
    _free = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('vigem_free');
    _connect = _lib.lookupFunction<Uint32 Function(Pointer<Void>), int Function(Pointer<Void>)>('vigem_connect');
    _disconnect =
        _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('vigem_disconnect');
    _x360Alloc =
        _lib.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>('vigem_target_x360_alloc');
    _targetFree =
        _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('vigem_target_free');
    _targetAdd = _lib.lookupFunction<Uint32 Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)>('vigem_target_add');
    _targetRemove = _lib.lookupFunction<Uint32 Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)>('vigem_target_remove');
    _x360Update = _lib.lookupFunction<Uint32 Function(Pointer<Void>, Pointer<Void>, XusbReport),
        int Function(Pointer<Void>, Pointer<Void>, XusbReport)>('vigem_target_x360_update');
    _x360Register = _lib.lookupFunction<
        Uint32 Function(Pointer<Void>, Pointer<Void>, Pointer<NativeFunction<_NotifyNative>>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>, Pointer<NativeFunction<_NotifyNative>>,
            Pointer<Void>)>('vigem_target_x360_register_notification');
    _x360Unregister = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
        'vigem_target_x360_unregister_notification');
    _x360UserIndex = _lib.lookupFunction<Uint32 Function(Pointer<Void>, Pointer<Void>, Pointer<Uint32>),
        int Function(Pointer<Void>, Pointer<Void>, Pointer<Uint32>)>('vigem_target_x360_get_user_index');
  }

  void _onNotify(Pointer<Void> client, Pointer<Void> target, int large, int small, int led, Pointer<Void> user) {
    onRumble?.call(user.address, large, small, led);
  }

  /// Plugs in a new virtual Xbox 360 controller for [slot].
  VirtualPad? plug(int slot) {
    if (!ready) return null;
    final target = _x360Alloc();
    if (target == nullptr) return null;
    final err = _targetAdd(_client, target);
    if (err != vigemErrorNone) {
      _targetFree(target);
      message = describeVigemError(err);
      return null;
    }
    final cb = _notify;
    if (cb != null) {
      _x360Register(_client, target, cb.nativeFunction, Pointer<Void>.fromAddress(slot));
    }
    final pad = VirtualPad._(this, slot, target);
    pad.reset();
    return pad;
  }

  bool _update(Pointer<Void> target, int buttons, int lt, int rt, int lx, int ly, int rx, int ry) {
    final r = _report.ref
      ..wButtons = buttons & 0xFFFF
      ..bLeftTrigger = lt.clamp(0, 255)
      ..bRightTrigger = rt.clamp(0, 255)
      ..sThumbLX = lx.clamp(-32768, 32767)
      ..sThumbLY = ly.clamp(-32768, 32767)
      ..sThumbRX = rx.clamp(-32768, 32767)
      ..sThumbRY = ry.clamp(-32768, 32767);
    return _x360Update(_client, target, r) == vigemErrorNone;
  }

  int? _userIndex(Pointer<Void> target) {
    if (!ready) return null;
    final out = calloc<Uint32>();
    try {
      final err = _x360UserIndex(_client, target, out);
      return err == vigemErrorNone ? out.value : null;
    } finally {
      calloc.free(out);
    }
  }

  void _remove(Pointer<Void> target) {
    if (!ready) return;
    _x360Unregister(target);
    _targetRemove(_client, target);
    _targetFree(target);
  }

  void dispose() {
    if (ready) {
      _disconnect(_client);
      _free(_client);
      calloc.free(_report);
    }
    _notify?.close();
    _notify = null;
    _client = nullptr;
    state = VigemState.notLoaded;
  }
}
