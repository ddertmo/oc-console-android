import 'package:shared_preferences/shared_preferences.dart';

/// Tiny persistent in-app log so crashes/failures can be read in Profile
/// (next to the GitHub connection) instead of being lost. Keeps only the
/// most recent lines and stores them in SharedPreferences.
class AppLog {
  AppLog._();

  static const String _key = 'app_log_lines';
  static const int _maxLines = 200;

  static final List<String> _lines = [];
  static SharedPreferences? _prefs;

  static Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      final saved = _prefs!.getStringList(_key) ?? const [];
      _lines
        ..clear()
        ..addAll(
          saved.length > _maxLines
              ? saved.sublist(saved.length - _maxLines)
              : saved,
        );
    } catch (_) {
      // Logging must never break startup.
    }
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  static void add(String message) {
    // Suppress repeats of the same line within the last few entries (e.g.
    // a polling/opening failure logged over and over) so the log stays
    // readable instead of flooding with identical errors.
    final recent = _lines.length > 5
        ? _lines.sublist(_lines.length - 5)
        : _lines;
    if (recent.any((line) => line.endsWith(' $message'))) return;
    _lines.add('${_stamp(DateTime.now())} $message');
    if (_lines.length > _maxLines) {
      _lines.removeRange(0, _lines.length - _maxLines);
    }
    // Best effort persistence; failures here must never crash the app.
    try {
      _prefs?.setStringList(_key, List.of(_lines));
    } catch (_) {}
  }

  static void logError(String where, Object error, [StackTrace? stack]) {
    add('$where: $error');
    if (stack != null) {
      final short = stack.toString().split('\n').take(4).join('\n');
      if (short.trim().isNotEmpty) add(short);
    }
  }

  static List<String> get lines => List.unmodifiable(_lines);

  static String dump() => _lines.join('\n');

  static Future<void> clear() async {
    _lines.clear();
    try {
      await _prefs?.setStringList(_key, const []);
    } catch (_) {}
  }
}
