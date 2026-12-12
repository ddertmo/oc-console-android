import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'github_device_flow.dart';

const _bg = Color(0xFF07090C);
const _card = Color(0xFF0E1319);
const _field = Color(0xFF0A0E13);
const _border = Color(0xFF232C38);
const _text = Color(0xFFE6EDF3);
const _muted = Color(0xFF8B949E);
const _accent = Color(0xFF3FB950);
const _amber = Color(0xFFD29922);
const _red = Color(0xFFF85149);
const _blue = Color(0xFF58A6FF);
const _orange = Color(0xFFFB923C);

// Build-time GitHub sign-in configuration (public client ID only, never a
// secret). Set via --dart-define=GITHUB_CLIENT_ID=... from the repo variable
// GITHUB_DEVICE_CLIENT_ID. See README "Connect GitHub setup (app owner)".
const _githubClientId = String.fromEnvironment('GITHUB_CLIENT_ID');
const _githubAuthScopeRaw =
    String.fromEnvironment('GITHUB_AUTH_SCOPE', defaultValue: 'offline_access');
const _githubRepositoryId =
    String.fromEnvironment('GITHUB_DEVICE_REPOSITORY_ID');

/// Pre-filled "create GitHub App" page (name/permissions already set).
/// The user only ticks "Enable Device Flow" and taps Create.
const _createGithubAppUrl =
    'https://github.com/settings/apps/new?name=OC-Console&description=Sign%20in%20for%20OC%20Console&url=https://github.com/ddertmo/oc-console-android&callback_urls[]=https://github.com/login/device&public=false&webhook_active=false&issues=write&contents=write';

// GitHub Apps use offline_access (expiring token + refresh token). An OAuth
// App owner can override with e.g. GITHUB_AUTH_SCOPE=repo.
String get _effectiveAuthScope =>
    _githubAuthScopeRaw.trim().isEmpty ? 'offline_access' : _githubAuthScopeRaw.trim();

Widget _githubMarkImage({double size = 24}) {
  return Image.asset(
    'assets/github-mark.png',
    width: size,
    height: size,
    fit: BoxFit.contain,
    errorBuilder: (_, __, ___) => Icon(Icons.code, size: size, color: _text),
  );
}

void main() {
  runApp(const OcConsoleApp());
}

class OcConsoleApp extends StatelessWidget {
  const OcConsoleApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _accent,
      brightness: Brightness.dark,
    ).copyWith(
      primary: _accent,
      onPrimary: const Color(0xFF03170A),
      surface: _card,
      onSurface: _text,
    );

    return MaterialApp(
      title: 'OC Console',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: scheme,
        scaffoldBackgroundColor: _bg,
        textTheme: ThemeData.dark().textTheme.apply(
              bodyColor: _text,
              displayColor: _text,
            ),
        cardTheme: const CardThemeData(
          color: _card,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(18)),
            side: BorderSide(color: _border),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: _field,
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          hintStyle: const TextStyle(color: Color(0xFF5D6A78)),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _accent, width: 1.4),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            textStyle:
                const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: _text,
            side: const BorderSide(color: _border),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: _accent),
        ),
        dividerColor: _border,
      ),
      home: const ConsolePage(),
    );
  }
}

class _Reply {
  const _Reply({
    required this.body,
    required this.url,
    required this.created,
  });

  final String body;
  final String url;
  final DateTime? created;

  bool get isAck => body.contains('Working on it');
  bool get isDone => body.contains('✅') || body.contains('Done');
  bool get isFailed => body.contains('❌') || body.contains('Failed');

  String? get prUrl =>
      RegExp(r'https://github\.com/[^\s)>\]]+/pull/\d+').firstMatch(body)?.group(0);

  String? get runUrl =>
      RegExp(r'https://github\.com/[^\s)>\]]+/actions/runs/\d+')
          .firstMatch(body)
          ?.group(0);

  String? get apkUrl =>
      RegExp(r'https://github\.com/[^\s)>\]]+/releases/download/[^\s)>\]]+')
          .firstMatch(body)
          ?.group(0);
}

class ConsolePage extends StatefulWidget {
  const ConsolePage({super.key});

  @override
  State<ConsolePage> createState() => _ConsolePageState();
}

class _ConsolePageState extends State<ConsolePage> {
  // Advanced/manual fallback only. The normal flow never shows a token field;
  // the access token lives in secure storage (Android Keystore), never in the UI.
  final _manualToken = TextEditingController();
  final _clientId = TextEditingController();
  final _owner = TextEditingController(text: 'ddertmo');
  final _repo = TextEditingController(text: 'opencode-console');
  final _issue = TextEditingController(text: '1');
  final _task = TextEditingController();

  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  final List<XFile> _images = [];
  final List<_Reply> _replies = [];

  Timer? _timer;
  bool _busy = false;
  bool _refreshing = false;
  bool _showAdvanced = false;
  bool _showManualToken = false;
  bool _connecting = false;
  bool _statusIsError = false;
  String? _status;
  String? _sentCommentUrl;

  String _accessToken = '';
  String _runtimeClientId = '';
  String? _refreshToken;
  DateTime? _accessExpiresAt;
  String? _login;
  String? _avatarUrl;
  Future<bool>? _refreshInFlight;

  bool get _connected => _accessToken.isNotEmpty;

  /// Client ID pasted in Advanced settings wins; the build-time value
  /// (repo variable) is only a fallback. No rebuild needed either way.
  String get _effectiveClientId => _runtimeClientId.trim().isNotEmpty
      ? _runtimeClientId.trim()
      : _githubClientId.trim();

  bool get _githubConfigured => _effectiveClientId.isNotEmpty;

  String get _slug => '${_owner.text.trim()}/${_repo.text.trim()}';
  int get _issueNumber => int.tryParse(_issue.text.trim()) ?? 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _manualToken.dispose();
    _clientId.dispose();
    _owner.dispose();
    _repo.dispose();
    _issue.dispose();
    _task.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _owner.text = prefs.getString('owner') ?? 'ddertmo';
    _repo.text = prefs.getString('repo') ?? 'opencode-console';
    _issue.text = prefs.getString('issue') ?? '1';
    _runtimeClientId = prefs.getString('gh_client_id') ?? '';
    _clientId.text = _runtimeClientId;

    // Non-sensitive profile cache for instant display on startup.
    final cachedLogin = prefs.getString('gh_login');
    final cachedAvatar = prefs.getString('gh_avatar_url');

    // Access/refresh tokens: Android Keystore-backed secure storage only.
    var stored = await _secure.read(key: 'gh_access_token');

    // One-time migration: older builds kept the token in SharedPreferences.
    final legacy = prefs.getString('token') ?? '';
    if (legacy.isNotEmpty) {
      if ((stored ?? '').isEmpty) {
        stored = legacy.trim();
        await _secure.write(key: 'gh_access_token', value: stored);
      }
      await prefs.remove('token');
    }

    _refreshToken = await _secure.read(key: 'gh_refresh_token');
    final expiryText = await _secure.read(key: 'gh_access_expires_at');
    _accessExpiresAt =
        expiryText == null ? null : DateTime.tryParse(expiryText);
    _accessToken = (stored ?? '').trim();

    if (!mounted) return;
    setState(() {
      _login = cachedLogin;
      _avatarUrl = cachedAvatar;
    });

    if (_connected) {
      await _validateSession();
      if (!mounted || !_connected) return;
      _startPolling();
      await _refreshReplies();
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('owner', _owner.text.trim());
    await prefs.setString('repo', _repo.text.trim());
    await prefs.setString('issue', _issue.text.trim());
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      _refreshReplies();
    });
  }

  Map<String, String> _headers({bool json = false}) => {
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer $_accessToken',
        'X-GitHub-Api-Version': '2022-11-28',
        if (json) 'Content-Type': 'application/json',
      };

  Future<void> _storeAccessToken(
    String token, {
    String? refreshToken,
    int? expiresIn,
    bool resetRefresh = false,
  }) async {
    _accessToken = token.trim();
    if (_accessToken.isEmpty) {
      await _secure.delete(key: 'gh_access_token');
    } else {
      await _secure.write(key: 'gh_access_token', value: _accessToken);
    }

    if (refreshToken != null && refreshToken.isNotEmpty) {
      _refreshToken = refreshToken;
      await _secure.write(key: 'gh_refresh_token', value: refreshToken);
    } else if (resetRefresh) {
      _refreshToken = null;
      await _secure.delete(key: 'gh_refresh_token');
    }

    if (expiresIn != null) {
      _accessExpiresAt =
          DateTime.now().add(Duration(seconds: expiresIn));
      await _secure.write(
        key: 'gh_access_expires_at',
        value: _accessExpiresAt!.toIso8601String(),
      );
    } else if (resetRefresh) {
      _accessExpiresAt = null;
      await _secure.delete(key: 'gh_access_expires_at');
    }
  }

  Future<void> _clearConnection() async {
    _timer?.cancel();
    _accessToken = '';
    _refreshToken = null;
    _accessExpiresAt = null;
    _login = null;
    _avatarUrl = null;
    await Future.wait([
      _secure.delete(key: 'gh_access_token'),
      _secure.delete(key: 'gh_refresh_token'),
      _secure.delete(key: 'gh_access_expires_at'),
      _secure.delete(key: 'gh_login'),
      _secure.delete(key: 'gh_avatar_url'),
    ]);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('gh_login');
    await prefs.remove('gh_avatar_url');
    await prefs.remove('token');
    if (!mounted) return;
    setState(() {
      _replies.clear();
      _sentCommentUrl = null;
    });
  }

  /// Refreshes an expiring GitHub App token before it expires.
  /// Returns false only when a needed refresh was attempted and failed.
  Future<bool> _ensureFreshToken({bool force = false}) async {
    if (!_connected) return false;
    final refresh = _refreshToken;
    if (refresh == null || refresh.isEmpty || !_githubConfigured) {
      // Manual PAT / non-expiring OAuth token: nothing to refresh.
      return true;
    }
    final expiry = _accessExpiresAt;
    if (!force &&
        expiry != null &&
        DateTime.now().isBefore(expiry.subtract(const Duration(minutes: 1)))) {
      return true;
    }
    if (_refreshInFlight != null) return _refreshInFlight!;
    _refreshInFlight = _doRefreshToken(refresh);
    try {
      return await _refreshInFlight!;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<bool> _doRefreshToken(String refreshToken) async {
    try {
      final result = await refreshDeviceToken(
        clientId: _effectiveClientId,
        refreshToken: refreshToken,
      );
      await _storeAccessToken(
        result.accessToken,
        refreshToken: result.refreshToken,
        expiresIn: result.expiresIn,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Loads login/avatar for the current token.
  /// True = usable (or temporarily unreachable). False = rejected (401),
  /// in which case the stored connection has been cleared.
  Future<bool> _fetchAndStoreUser() async {
    try {
      final res = await http
          .get(Uri.parse('https://api.github.com/user'), headers: _headers())
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final login = data['login']?.toString();
        final avatar = data['avatar_url']?.toString();
        if (login != null && login.isNotEmpty) _login = login;
        if (avatar != null && avatar.isNotEmpty) _avatarUrl = avatar;
        await _secure.write(key: 'gh_login', value: _login ?? '');
        await _secure.write(key: 'gh_avatar_url', value: _avatarUrl ?? '');
        final prefs = await SharedPreferences.getInstance();
        if (_login != null) await prefs.setString('gh_login', _login!);
        if (_avatarUrl != null) {
          await prefs.setString('gh_avatar_url', _avatarUrl!);
        }
        if (mounted) setState(() {});
        return true;
      }
      if (res.statusCode == 401) {
        await _clearConnection();
        _setStatus(
          'GitHub rejected this connection. Connect GitHub again.',
          error: true,
        );
        return false;
      }
      return _connected;
    } catch (_) {
      return _connected;
    }
  }

  Future<bool> _validateSession() async {
    if (!_connected) return false;
    final fresh = await _ensureFreshToken();
    if (!fresh) {
      final expiry = _accessExpiresAt;
      if (_refreshToken != null &&
          expiry != null &&
          DateTime.now().isAfter(expiry)) {
        await _clearConnection();
        _setStatus(
          'Your GitHub session expired. Connect GitHub again.',
          error: true,
        );
        return false;
      }
      return _connected;
    }
    return _fetchAndStoreUser();
  }

  Future<http.Response> _authedGet(Uri uri) async {
    await _ensureFreshToken();
    var res = await http.get(uri, headers: _headers());
    if (res.statusCode == 401 &&
        (_refreshToken?.isNotEmpty ?? false) &&
        await _ensureFreshToken(force: true)) {
      res = await http.get(uri, headers: _headers());
    }
    return res;
  }

  Future<http.Response> _authedPost(Uri uri, String body) async {
    await _ensureFreshToken();
    var res = await http.post(uri, headers: _headers(json: true), body: body);
    if (res.statusCode == 401 &&
        (_refreshToken?.isNotEmpty ?? false) &&
        await _ensureFreshToken(force: true)) {
      res =
          await http.post(uri, headers: _headers(json: true), body: body);
    }
    return res;
  }

  Future<http.Response> _authedPut(Uri uri, String body) async {
    await _ensureFreshToken();
    var res = await http.put(uri, headers: _headers(json: true), body: body);
    if (res.statusCode == 401 &&
        (_refreshToken?.isNotEmpty ?? false) &&
        await _ensureFreshToken(force: true)) {
      res = await http.put(uri, headers: _headers(json: true), body: body);
    }
    return res;
  }

  Future<void> _showNotConfigured() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('One-time setup (1 minute)'),
        content: const Text(
          '1. Tap “Create GitHub App” below\n'
          '2. Tick “Enable Device Flow”, then tap “Create GitHub App”\n'
          '3. Copy the Client ID shown\n'
          '4. Back here: open “Advanced settings”, paste it, tap '
          '“Save Client ID”\n\n'
          'Then tap “Connect GitHub”. That’s it — no secret, '
          'no repo settings, no rebuild.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              setState(() => _showAdvanced = true);
              _open(_createGithubAppUrl);
            },
            child: const Text('Create GitHub App'),
          ),
        ],
      ),
    );
  }

  Future<void> _connectGitHub() async {
    if (_connecting) return;
    if (!_githubConfigured) {
      await _showNotConfigured();
      return;
    }
    setState(() => _connecting = true);
    try {
      final result = await showModalBottomSheet<DeviceTokenResult>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _AuthorizeSheet(
          clientId: _effectiveClientId,
          scope: _effectiveAuthScope,
          repositoryId: _githubRepositoryId,
        ),
      );
      if (!mounted || result == null) return;

      await _storeAccessToken(
        result.accessToken,
        refreshToken: result.refreshToken,
        expiresIn: result.expiresIn,
        resetRefresh: true,
      );
      if (mounted) setState(() {});
      final ok = await _fetchAndStoreUser();
      if (!mounted) return;
      if (ok) {
        _setStatus(
          _login != null
              ? 'Connected as @$_login. You can send tasks now.'
              : 'Connected. You can send tasks now.',
        );
        _startPolling();
        await _refreshReplies();
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _disconnect() async {
    _timer?.cancel();
    await _clearConnection();
    _manualToken.clear();
    if (!mounted) return;
    setState(() {});
    _setStatus('Disconnected. Your GitHub token was removed from this phone.');
  }

  Future<void> _saveClientId() async {
    final value = _clientId.text.trim();
    final prefs = await SharedPreferences.getInstance();
    if (value.isEmpty) {
      await prefs.remove('gh_client_id');
    } else {
      await prefs.setString('gh_client_id', value);
    }
    if (!mounted) return;
    setState(() => _runtimeClientId = value);
    _setStatus(
      value.isEmpty
          ? 'Client ID cleared.'
          : 'Saved. Now tap “Connect GitHub” above.',
    );
  }

  Future<void> _useManualToken() async {
    final token = _manualToken.text.trim();
    if (token.isEmpty) {
      _setStatus('Paste a token first, or use Connect GitHub.', error: true);
      return;
    }
    await _storeAccessToken(token, resetRefresh: true);
    if (mounted) setState(() {});
    final ok = await _fetchAndStoreUser();
    if (!mounted || !_connected) return;
    _manualToken.clear();
    _setStatus(
      _login != null
          ? 'Connected as @$_login (manual token).'
          : 'Connected with manual token.',
    );
    if (ok) {
      _startPolling();
      await _refreshReplies();
    }
  }

  void _setStatus(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusIsError = error;
    });
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) _setStatus('Could not open the link.', error: true);
  }

  String _errorMessage(http.Response res) {
    try {
      final data = jsonDecode(res.body);
      if (data is Map && data['message'] != null) return data['message'].toString();
    } catch (_) {}
    return res.body.length > 240 ? res.body.substring(0, 240) : res.body;
  }

  Future<void> _pickImages() async {
    if (_images.length >= 3) {
      _setStatus('You can attach up to 3 screenshots.', error: true);
      return;
    }
    try {
      final picked = await ImagePicker().pickMultiImage(
        imageQuality: 82,
        maxWidth: 1600,
      );
      if (picked.isEmpty) return;
      setState(() {
        for (final image in picked) {
          if (_images.length >= 3) break;
          _images.add(image);
        }
      });
    } catch (e) {
      _setStatus('Could not open the photo picker: $e', error: true);
    }
  }

  Future<String?> _uploadImage(XFile image, int index) async {
    final bytes = await image.readAsBytes();
    final rawName = image.name.toLowerCase();
    final ext = rawName.endsWith('.jpg') || rawName.endsWith('.jpeg')
        ? 'jpg'
        : rawName.endsWith('.webp')
            ? 'webp'
            : 'png';
    final path =
        'console-uploads/${DateTime.now().millisecondsSinceEpoch}-$index.$ext';
    final uri =
        Uri.parse('https://api.github.com/repos/$_slug/contents/$path');
    final res = await _authedPut(
      uri,
      jsonEncode({
        'message': 'console: screenshot for task',
        'content': base64Encode(bytes),
      }),
    );
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception(
        'image upload failed (${res.statusCode}): ${_errorMessage(res)}',
      );
    }
    return 'https://raw.githubusercontent.com/$_slug/HEAD/$path';
  }

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    final task = _task.text.trim();

    if (!_connected) {
      setState(() => _showAdvanced = true);
      _setStatus('Connect GitHub first.', error: true);
      return;
    }
    if (task.isEmpty) {
      _setStatus('Describe the bug or feature first.', error: true);
      return;
    }

    setState(() {
      _busy = true;
      _status = null;
      _sentCommentUrl = null;
    });

    try {
      await _save();

      final imageUrls = <String>[];
      final uploadErrors = <String>[];
      for (var i = 0; i < _images.length; i++) {
        _setStatus('Uploading screenshot ${i + 1} of ${_images.length}...');
        try {
          final url = await _uploadImage(_images[i], i + 1);
          if (url != null) imageUrls.add(url);
        } catch (e) {
          uploadErrors.add('$e');
        }
      }

      _setStatus('Sending task to OpenCode...');
      final body = StringBuffer('/oc ')
        ..writeln(task)
        ..writeln();
      if (imageUrls.isNotEmpty) {
        body.writeln('Screenshots:');
        for (final url in imageUrls) {
          body.writeln(url);
        }
        body.writeln();
      }
      body.writeln('_Sent from OC Console on Android._');

      final res = await _authedPost(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues/$_issueNumber/comments',
        ),
        jsonEncode({'body': body.toString()}),
      );

      if (res.statusCode != 201) {
        _setStatus(
          'GitHub rejected the task (${res.statusCode}): ${_errorMessage(res)}',
          error: true,
        );
        return;
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      setState(() {
        _sentCommentUrl = data['html_url']?.toString();
        _task.clear();
        _images.clear();
      });

      final warning = uploadErrors.isEmpty
          ? ''
          : ' (Screenshots could not be uploaded: ${uploadErrors.first})';
      _setStatus(
        'Sent. The bot will reply “Working on it…” first, then post the result.$warning',
        error: uploadErrors.isNotEmpty,
      );

      await _refreshReplies();
      _startPolling();
    } catch (e) {
      _setStatus('Failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshReplies({bool manual = false}) async {
    if (_refreshing) return;
    if (!_connected) return;
    _refreshing = true;
    try {
      final res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues/$_issueNumber/comments?per_page=100',
        ),
      );
      if (res.statusCode != 200) {
        if (manual) {
          _setStatus(
            'Could not load activity (${res.statusCode}): ${_errorMessage(res)}',
            error: true,
          );
        }
        return;
      }

      final list = (jsonDecode(res.body) as List).cast<dynamic>();
      final parsed = <_Reply>[];
      for (final item in list) {
        if (item is! Map) continue;
        final user = ((item['user'] as Map?)?['login'] ?? '').toString();
        if (!user.contains('github-actions') && !user.contains('opencode')) {
          continue;
        }
        final created =
            DateTime.tryParse((item['created_at'] ?? '').toString())?.toLocal();
        parsed.add(
          _Reply(
            body: (item['body'] ?? '').toString(),
            url: (item['html_url'] ?? '').toString(),
            created: created,
          ),
        );
      }
      parsed.sort((a, b) => (b.created ?? DateTime(2000))
          .compareTo(a.created ?? DateTime(2000)));

      if (!mounted) return;
      setState(() {
        _replies
          ..clear()
          ..addAll(parsed.take(6));
      });
      if (manual) {
        _setStatus(
          parsed.isEmpty
              ? 'No bot replies yet. Send a task or tap refresh again.'
              : 'Activity updated.',
        );
      }
    } catch (e) {
      if (manual) _setStatus('Could not load activity: $e', error: true);
    } finally {
      _refreshing = false;
    }
  }

  String _shortBody(String value) {
    var text = value
        .replaceAll(RegExp(r'<sub>[\s\S]*?</sub>'), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    if (text.length > 1100) text = '${text.substring(0, 1100)}…';
    return text;
  }

  String _ago(DateTime? time) {
    if (time == null) return '';
    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
          children: [
            _buildHeader(),
            const SizedBox(height: 18),
            _buildComposer(),
            const SizedBox(height: 14),
            _buildConnection(),
            const SizedBox(height: 14),
            _buildActivity(),
            const SizedBox(height: 18),
            _buildFooter(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Container(
          width: 52,
          height: 52,
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _border),
          ),
          child: Image.asset(
            'assets/github-mark.png',
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) =>
                const Icon(Icons.terminal, color: _text),
          ),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'OC Console',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'OpenCode on your phone',
                style: TextStyle(color: _muted, fontSize: 13),
              ),
            ],
          ),
        ),
        if (_busy)
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
      ],
    );
  }

  Widget _buildComposer() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.edit_note, size: 20, color: _accent),
                SizedBox(width: 8),
                Text(
                  'New task',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _task,
              minLines: 4,
              maxLines: 12,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText:
                    'Describe the bug or feature. Example: the lyrics screen looks broken when there are no lyrics. Show “No lyrics found” instead.',
              ),
            ),
            const SizedBox(height: 12),
            if (_images.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < _images.length; i++)
                      Chip(
                        avatar: const Icon(Icons.image_outlined, size: 18),
                        label: Text(
                          _images[i].name.length > 24
                              ? '${_images[i].name.substring(0, 21)}…'
                              : _images[i].name,
                          style: const TextStyle(fontSize: 12),
                        ),
                        onDeleted: _busy
                            ? null
                            : () => setState(() => _images.removeAt(i)),
                        side: const BorderSide(color: _border),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickImages,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: const Text('Screenshot'),
                ),
                const SizedBox(width: 10),
                Text(
                  '${_images.length}/3 images',
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busy ? null : _send,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFF03170A),
                      ),
                    )
                  : const Icon(Icons.send_rounded, size: 19),
              label: Text(_busy ? 'Working...' : 'Send to OpenCode'),
            ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              _buildStatus(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatus() {
    final color = _statusIsError ? _red : _accent;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _statusIsError ? Icons.error_outline : Icons.check_circle_outline,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _status!,
              style: TextStyle(color: color, fontSize: 12.5, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(bool connected) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: connected ? const Color(0xFF0E2E1B) : const Color(0xFF38200E),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        connected ? 'Connected' : 'Not connected',
        style: TextStyle(
          color: connected ? _accent : _orange,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  ButtonStyle _greenPillStyle() => FilledButton.styleFrom(
        backgroundColor: const Color(0xFF12994A),
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      );

  ButtonStyle _outlinePillStyle() => OutlinedButton.styleFrom(
        foregroundColor: _text,
        side: const BorderSide(color: _border),
        minimumSize: const Size.fromHeight(50),
        shape: const StadiumBorder(),
        textStyle:
            const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      );

  Widget _buildConnection() {
    final connected = _connected;
    final hasAvatar = _avatarUrl != null && _avatarUrl!.isNotEmpty;
    return Card(
      color: const Color(0xFF090B0E),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text(
                  'Connection',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const Spacer(),
                _statusPill(connected),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                if (connected && hasAvatar)
                  ClipOval(
                    child: Image.network(
                      _avatarUrl!,
                      width: 38,
                      height: 38,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) =>
                          _githubMarkImage(size: 36),
                    ),
                  )
                else
                  _githubMarkImage(size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'GitHub account',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        connected
                            ? (_login != null ? '@$_login' : 'Connected')
                            : 'Connect your account to OC Console.',
                        style: const TextStyle(color: _muted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                if (connected)
                  const Icon(Icons.check_circle, color: _accent, size: 26),
              ],
            ),
            const SizedBox(height: 18),
            if (!connected) ...[
              FilledButton.icon(
                onPressed: _connecting ? null : _connectGitHub,
                style: _greenPillStyle(),
                icon: _connecting
                    ? const SizedBox(
                        width: 19,
                        height: 19,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : _githubMarkImage(size: 21),
                label: Text(_connecting ? 'Connecting...' : 'Connect GitHub'),
              ),
              const SizedBox(height: 12),
              const Text(
                'Secure authorization through GitHub. No manual token creation.',
                textAlign: TextAlign.center,
                style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
              ),
            ] else ...[
              const Divider(height: 1),
              const SizedBox(height: 14),
              Text(
                'Repository: $_slug',
                style: const TextStyle(color: _muted, fontSize: 13.5),
              ),
              const SizedBox(height: 14),
              OutlinedButton(
                onPressed: _disconnect,
                style: _outlinePillStyle(),
                child: const Text('Disconnect GitHub'),
              ),
            ],
            const SizedBox(height: 6),
            _buildAdvancedSettings(),
          ],
        ),
      ),
    );
  }

  Widget _buildAdvancedSettings() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
            icon: Icon(
              _showAdvanced ? Icons.expand_less : Icons.expand_more,
              size: 18,
            ),
            label: const Text('Advanced settings'),
          ),
        ),
        if (_showAdvanced) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _owner,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Owner'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _repo,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Repo'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _issue,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Issue number'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: () async {
                    await _save();
                    _setStatus('Settings saved.');
                    await _refreshReplies(manual: true);
                  },
                  child: const Text('Save settings'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () =>
                    _open('https://github.com/$_slug/issues/$_issueNumber'),
                icon: const Icon(Icons.open_in_new, size: 17),
                label: const Text('Issue'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),
          const Text(
            'GitHub sign-in setup (one time, about 1 minute)',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            '1. Tap “Create GitHub App”\n'
            '2. Tick “Enable Device Flow”, then “Create GitHub App”\n'
            '3. Copy the Client ID\n'
            '4. Paste it below and tap “Save Client ID”',
            style: TextStyle(color: _muted, fontSize: 12.5, height: 1.55),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _clientId,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'GitHub Client ID',
              hintText: 'Iv1... or Iv23...',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: () => _open(_createGithubAppUrl),
                  child: const Text('Create GitHub App'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: _saveClientId,
                  child: const Text('Save Client ID'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'No secret. No repo settings. This ID is public and stays '
            'only on your phone.',
            style: TextStyle(color: _muted, fontSize: 11.5, height: 1.45),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),
          TextField(
            controller: _manualToken,
            obscureText: !_showManualToken,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Manual token (advanced fallback)',
              hintText: 'ghp_... or github_pat_...',
              suffixIcon: IconButton(
                onPressed: () =>
                    setState(() => _showManualToken = !_showManualToken),
                icon: Icon(
                  _showManualToken
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _useManualToken,
            child: const Text('Use manual token'),
          ),
          const SizedBox(height: 8),
          const Text(
            'Prefer “Connect GitHub” above — no token to copy. '
            'Tokens are stored only on this phone (Android Keystore). '
            'Screenshots are uploaded to the private console repo, never made public.',
            style: TextStyle(color: _muted, fontSize: 11.5, height: 1.45),
          ),
        ],
      ],
    );
  }

  Widget _buildActivity() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.bolt, size: 20, color: _accent),
                const SizedBox(width: 8),
                const Text(
                  'Activity',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: () => _refreshReplies(manual: true),
                  icon: const Icon(Icons.refresh, size: 20),
                ),
              ],
            ),
            if (_replies.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No bot replies yet. Send a task and the “Working on it…” '
                  'message will appear here automatically.',
                  style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
                ),
              )
            else
              for (final reply in _replies) _buildReply(reply),
            if (_sentCommentUrl != null) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _open(_sentCommentUrl!),
                  icon: const Icon(Icons.chat_bubble_outline, size: 16),
                  label: const Text('Open my last comment'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildReply(_Reply reply) {
    final color = reply.isFailed
        ? _red
        : reply.isDone
            ? _accent
            : reply.isAck
                ? _amber
                : _blue;
    final label = reply.isFailed
        ? 'Failed'
        : reply.isDone
            ? 'Done'
            : reply.isAck
                ? 'Working on it'
                : 'Bot reply';
    final icon = reply.isFailed
        ? Icons.error_outline
        : reply.isDone
            ? Icons.check_circle_outline
            : reply.isAck
                ? Icons.hourglass_top
                : Icons.smart_toy_outlined;

    final links = <(String, String)>[
      if (reply.prUrl != null) ('Merge PR', reply.prUrl!),
      if (reply.runUrl != null) ('View run', reply.runUrl!),
      if (reply.apkUrl != null) ('Download APK', reply.apkUrl!),
      ('GitHub', reply.url),
    ];

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                _ago(reply.created),
                style: const TextStyle(color: _muted, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _shortBody(reply.body),
            maxLines: 10,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              height: 1.5,
              color: Color(0xFFC9D1D9),
            ),
          ),
          if (links.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 2,
              children: [
                for (final (linkLabel, url) in links)
                  TextButton.icon(
                    onPressed: () => _open(url),
                    icon: const Icon(Icons.open_in_new, size: 14),
                    label: Text(
                      linkLabel,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFooter() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'FLOW',
          style: TextStyle(
            color: _muted,
            fontSize: 11,
            letterSpacing: 1.6,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          '1. Send the task + screenshots\n'
          '2. Bot plans, researches, reviews, then codes\n'
          '3. You merge the pull request\n'
          '4. The APK builds and appears below',
          style: TextStyle(color: _muted, fontSize: 12.5, height: 1.6),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            TextButton.icon(
              onPressed: () =>
                  _open('https://github.com/$_slug/issues/$_issueNumber'),
              icon: const Icon(Icons.terminal, size: 16),
              label: const Text('Console issue'),
            ),
            TextButton.icon(
              onPressed: () => _open(
                'https://github.com/ddertmo/sonora/releases/tag/apk-latest',
              ),
              icon: const Icon(Icons.android, size: 16),
              label: const Text('Sonora APK'),
            ),
            TextButton.icon(
              onPressed: () =>
                  _open('https://github.com/ddertmo/oc-console-android'),
              icon: const Icon(Icons.code, size: 16),
              label: const Text('Source'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'OC Console is a thin client: your phone sends the task, GitHub Actions does the work.',
          style: TextStyle(color: Color(0xFF5D6A78), fontSize: 11, height: 1.5),
        ),
      ],
    );
  }
}

class _AuthorizeSheet extends StatefulWidget {
  const _AuthorizeSheet({
    required this.clientId,
    required this.scope,
    required this.repositoryId,
  });

  final String clientId;
  final String scope;
  final String repositoryId;

  @override
  State<_AuthorizeSheet> createState() => _AuthorizeSheetState();
}

class _AuthorizeSheetState extends State<_AuthorizeSheet> {
  DeviceAuthorization? _auth;
  String? _error;
  bool _loading = true;
  bool _waiting = false;
  bool _cancelled = false;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  Future<void> _start() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _waiting = false;
        _error = null;
        _auth = null;
        _copied = false;
      });
    }
    try {
      final auth = await requestDeviceAuthorization(
        clientId: widget.clientId,
        scope: widget.scope,
      );
      if (!mounted || _cancelled) return;
      setState(() {
        _auth = auth;
        _loading = false;
        _waiting = true;
      });
      final result = await pollDeviceToken(
        clientId: widget.clientId,
        authorization: auth,
        repositoryId: widget.repositoryId,
        isCancelled: () => _cancelled,
      );
      if (!mounted || _cancelled) return;
      Navigator.of(context).pop(result);
    } on DeviceFlowCancelled {
      return;
    } catch (e) {
      if (!mounted || _cancelled) return;
      setState(() {
        _loading = false;
        _waiting = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _openGitHub() async {
    final url = _auth?.verificationUri ?? 'https://github.com/login/device';
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      setState(
        () => _error =
            'Could not open GitHub. Go to github.com/login/device and '
            'enter the code manually.',
      );
    }
  }

  Future<void> _copyCode() async {
    final code = _auth?.userCode;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _cancel() {
    _cancelled = true;
    Navigator.of(context).pop();
  }

  ButtonStyle _greenPill() => FilledButton.styleFrom(
        backgroundColor: const Color(0xFF12994A),
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      );

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0B0D10),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: _border,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Authorize GitHub',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _githubMarkImage(size: 28),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Connect your GitHub account to OC Console.',
                style: TextStyle(color: _muted, fontSize: 13.5),
              ),
              const SizedBox(height: 18),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      CircularProgressIndicator(color: _accent, strokeWidth: 2.4),
                      SizedBox(height: 14),
                      Text(
                        'Getting your one-time code...',
                        style: TextStyle(color: _muted, fontSize: 13),
                      ),
                    ],
                  ),
                )
              else if (_auth == null)
                _buildErrorPanel()
              else
                _buildCodePanel(),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.center,
                child: TextButton(
                  onPressed: _cancel,
                  child: const Text('Cancel'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _red.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _red.withValues(alpha: 0.35)),
          ),
          child: Text(
            _error ?? 'Something went wrong. Please try again.',
            style: const TextStyle(color: _red, fontSize: 13, height: 1.5),
          ),
        ),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _start,
          style: _greenPill(),
          child: const Text('Try again'),
        ),
      ],
    );
  }

  Widget _buildCodePanel() {
    final auth = _auth!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: const Color(0xFF191D22),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'YOUR ONE-TIME AUTHORIZATION CODE',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _muted,
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                auth.userCode,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 3,
                ),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _copyCode,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _text,
                  side: const BorderSide(color: _border),
                  minimumSize: const Size.fromHeight(48),
                  shape: const StadiumBorder(),
                ),
                icon: Icon(
                  _copied ? Icons.check : Icons.content_copy,
                  size: 18,
                ),
                label: Text(_copied ? 'Copied' : 'Copy code'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _openGitHub,
          style: _greenPill(),
          icon: const Icon(Icons.open_in_new, size: 19),
          label: const Text('Open GitHub to authorize'),
        ),
        const SizedBox(height: 14),
        if (_error != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _red.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _red.withValues(alpha: 0.35)),
            ),
            child: Text(
              _error!,
              style: const TextStyle(color: _red, fontSize: 12.5, height: 1.5),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _start,
            style: _greenPill(),
            child: const Text('Try again'),
          ),
        ] else if (_waiting)
          const Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  color: _accent,
                  strokeWidth: 2.2,
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Waiting for GitHub authorization...',
                  style: TextStyle(color: _text, fontSize: 13.5),
                ),
              ),
            ],
          ),
        const SizedBox(height: 10),
        const Text(
          'Enter the code on GitHub and approve access. '
          'Return here when finished.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
      ],
    );
  }
}
