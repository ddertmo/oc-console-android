import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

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
  final _token = TextEditingController();
  final _owner = TextEditingController(text: 'ddertmo');
  final _repo = TextEditingController(text: 'opencode-console');
  final _issue = TextEditingController(text: '1');
  final _task = TextEditingController();

  final List<XFile> _images = [];
  final List<_Reply> _replies = [];

  Timer? _timer;
  bool _busy = false;
  bool _refreshing = false;
  bool _showSettings = true;
  bool _showToken = false;
  bool _statusIsError = false;
  String? _status;
  String? _sentCommentUrl;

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
    _token.dispose();
    _owner.dispose();
    _repo.dispose();
    _issue.dispose();
    _task.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _token.text = prefs.getString('token') ?? '';
    _owner.text = prefs.getString('owner') ?? 'ddertmo';
    _repo.text = prefs.getString('repo') ?? 'opencode-console';
    _issue.text = prefs.getString('issue') ?? '1';
    if (!mounted) return;
    setState(() {
      _showSettings = _token.text.trim().isEmpty;
    });
    if (_token.text.trim().isNotEmpty) {
      await _refreshReplies();
      _startPolling();
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('token', _token.text.trim());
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
        'Authorization': 'Bearer ${_token.text.trim()}',
        'X-GitHub-Api-Version': '2022-11-28',
        if (json) 'Content-Type': 'application/json',
      };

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
    final res = await http.put(
      uri,
      headers: _headers(json: true),
      body: jsonEncode({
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
    final token = _token.text.trim();

    if (token.isEmpty) {
      setState(() => _showSettings = true);
      _setStatus('Add your GitHub token first.', error: true);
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

      final res = await http.post(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues/$_issueNumber/comments',
        ),
        headers: _headers(json: true),
        body: jsonEncode({'body': body.toString()}),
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
    if (_token.text.trim().isEmpty) return;
    _refreshing = true;
    try {
      final res = await http.get(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues/$_issueNumber/comments?per_page=100',
        ),
        headers: _headers(),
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

  Widget _buildConnection() {
    final connected = _token.text.trim().isNotEmpty;
    return Card(
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => _showSettings = !_showSettings),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(
                    connected ? Icons.link : Icons.link_off,
                    size: 20,
                    color: connected ? _accent : _amber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Connection',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          connected
                              ? '$_slug · issue #$_issueNumber'
                              : 'Add a GitHub token to start',
                          style: const TextStyle(color: _muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _showSettings ? Icons.expand_less : Icons.expand_more,
                    color: _muted,
                  ),
                ],
              ),
            ),
          ),
          if (_showSettings)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _token,
                    obscureText: !_showToken,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'GitHub token',
                      hintText: 'ghp_... or github_pat_...',
                      suffixIcon: IconButton(
                        onPressed: () =>
                            setState(() => _showToken = !_showToken),
                        icon: Icon(
                          _showToken
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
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
                    decoration: const InputDecoration(
                      labelText: 'Issue number',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: () async {
                            await _save();
                            _startPolling();
                            await _refreshReplies(manual: true);
                          },
                          child: const Text('Save'),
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
                  const SizedBox(height: 10),
                  const Text(
                    'Token stays on this phone. It needs Issues: read/write and '
                    'Contents: read/write on the console repo (classic tokens: “repo” scope). '
                    'Screenshots are uploaded to the private console repo, never made public.',
                    style: TextStyle(color: _muted, fontSize: 11.5, height: 1.45),
                  ),
                ],
              ),
            ),
        ],
      ),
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
