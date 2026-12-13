import 'dart:convert';
import 'dart:io';

/// Tiny JSON key-value store in the app's private files directory.
class LocalStore {
  LocalStore._(this._file, this._data);

  final File _file;
  final Map<String, Object?> _data;

  static Future<LocalStore> open(String dir) async {
    final f = File('$dir${Platform.pathSeparator}vcontroller_settings.json');
    Map<String, Object?> data = {};
    try {
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map<String, Object?>) data = raw;
      }
    } catch (_) {}
    return LocalStore._(f, data);
  }

  T? get<T>(String key) {
    final v = _data[key];
    return v is T ? v : null;
  }

  Future<void> set(String key, Object? value) async {
    _data[key] = value;
    try {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_data), flush: true);
      await tmp.rename(_file.path);
    } catch (_) {}
  }
}
