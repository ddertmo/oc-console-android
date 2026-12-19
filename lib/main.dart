import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pinenacl/x25519.dart' show SealedBox, PublicKey;
import 'package:pinenacl/api.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_log.dart';
import 'github_device_flow.dart';
import 'workflow_templates.dart';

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

// GitHub App client ID for the approve-by-code (device flow) sign-in.
// Client IDs are public identifiers (not secrets), so a default is safe;
// token paste (see _makeTokenUrl below) remains as the fallback path.
const _githubClientId = String.fromEnvironment(
  'GITHUB_CLIENT_ID',
  defaultValue: 'Iv23liEGK9Idv8IDxB9L',
);

/// One-tap token creation: GitHub's classic token page with the token
/// name ("OC Console") and the `repo` + `workflow` scopes already filled
/// in. `workflow` is required or GitHub rejects bot pushes that create or
/// update `.github/workflows/*` files (e.g. a repo's build-apk.yml).
/// The user only taps "Generate token" and copies the result.
const _makeTokenUrl =
    'https://github.com/settings/tokens/new?description=OC%20Console&scopes=repo,workflow';

/// In-app updater endpoints (public release, no token needed).
const _updateCheckUrl =
    'https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/version.json';
const _updateApkUrl =
    'https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/OC-Console.apk';
const _installerChannel = MethodChannel('oc_console/installer');

Widget _githubMarkImage({double size = 24}) {
  return Image.asset(
    'assets/github-mark.png',
    width: size,
    height: size,
    fit: BoxFit.contain,
    errorBuilder: (_, __, ___) => Icon(Icons.code, size: size, color: _text),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppLog.init().timeout(const Duration(seconds: 3), onTimeout: () {});
  FlutterError.onError = (details) {
    AppLog.logError('FLUTTER', details.exception, details.stack);
    FlutterError.presentError(details);
  };
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    AppLog.logError('PLATFORM', error, stack);
    return true;
  };
  runZonedGuarded(() => runApp(const OcConsoleApp()), (error, stack) {
    AppLog.logError('UNCAUGHT', error, stack);
    debugPrint('Uncaught error: $error');
  });
}

class OcConsoleApp extends StatelessWidget {
  const OcConsoleApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme =
        ColorScheme.fromSeed(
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
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 14,
          ),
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
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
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

/// Translates GitHub's cryptic integration-permission 403 (shown when
/// signed in via approve-code/GitHub App without Actions/Secrets
/// permission) into plain words with the fix. Pure helper.
String friendlyGitHubMessage(String serverMessage) {
  if (serverMessage.contains('Resource not accessible by integration')) {
    return '$serverMessage — approve-code sign-in lacks permission for '
        'this. Use token sign-in, or set Actions/Secrets permissions on '
        'the GitHub App and reconnect.';
  }
  return serverMessage;
}

/// Extracts the ready-to-send task block the chat assistant appends when
/// the user describes a bug/feature (see PREFERENCES.md in the console
/// repo): text between `---TASK---` and `---END TASK---` markers.
String? extractTaskPrompt(String body) {
  final match = RegExp(r'---TASK---\s*([\s\S]*?)\s*---END TASK---')
      .firstMatch(body);
  final prompt = match?.group(1)?.trim();
  return (prompt == null || prompt.isEmpty) ? null : prompt;
}

/// Human-readable change list from `version.json`. Tolerant of missing or
/// wrong-typed fields so an older version.json never breaks the update page.
List<String> updateChangesFromInfo(Map<String, dynamic> info) {
  final raw = info['changes'];
  final Iterable<dynamic> items;
  if (raw is List) {
    items = raw;
  } else if (raw is String) {
    items = [raw];
  } else {
    return const <String>[];
  }
  return items
      .where((e) => e != null)
      .map((e) => e.toString().trim())
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
}

/// Formats `published_at` (UTC ISO-8601) for the update page without `intl`.
/// Returns null for missing/unparseable values.
String? formatUpdatePublishedAt(Map<String, dynamic> info) {
  final parsed = DateTime.tryParse((info['published_at'] ?? '').toString());
  if (parsed == null) return null;
  final utc = parsed.toUtc();
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final hh = utc.hour.toString().padLeft(2, '0');
  final mm = utc.minute.toString().padLeft(2, '0');
  return '${months[utc.month - 1]} ${utc.day}, ${utc.year} at $hh:$mm UTC';
}

/// Human-readable APK size for the update page. '' for missing/<=0 sizes so
/// the UI omits the suffix instead of showing a misleading "0 B".
String formatUpdateSizeLabel(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// True when a previously downloaded APK can be reused for [remoteVersionCode]
/// instead of downloading again. Requires a matching persisted version, an
/// existing file, a matching size (when published) and a matching SHA-256.
bool shouldReuseDownloadedApk({
  int? savedVersionCode,
  required int remoteVersionCode,
  required bool fileExists,
  required int actualSize,
  required int expectedSize,
  required bool shaMatches,
}) {
  return savedVersionCode != null &&
      savedVersionCode == remoteVersionCode &&
      remoteVersionCode > 0 &&
      fileExists &&
      (expectedSize <= 0 || actualSize == expectedSize) &&
      shaMatches;
}

/// True when the silent launch check should auto-open the update page: a
/// newer version exists and this exact code has not been auto-shown before.
/// Pure helper (unit-testable).
bool shouldAutoShowUpdatePage({
  required int remoteCode,
  required int currentCode,
  int? lastAutoShownCode,
}) {
  return remoteCode > 0 &&
      remoteCode > currentCode &&
      remoteCode != lastAutoShownCode;
}

/// Chat channels (issues) still visible after local hides. Order is stable
/// (the order returned by GitHub / the app's presets).
List<({int number, String title})> visibleChatChannels(
  Iterable<({int number, String title})> options,
  Iterable<int> hidden,
) => options.where((o) => !hidden.contains(o.number)).toList(growable: false);

/// The channel to switch to after [removedNumber] is hidden on this phone.
/// Prefers the next visible channel, then the previous one. Returns null when
/// no channel remains (callers must block hiding the last one).
({int number, String title})? nextChatChannelAfterRemoval(
  Iterable<({int number, String title})> visibleOptions,
  int removedNumber,
) {
  final options = visibleOptions.toList(growable: false);
  final i = options.indexWhere((o) => o.number == removedNumber);
  if (options.isEmpty) return null;
  if (i >= 0 && i + 1 < options.length) return options[i + 1];
  if (i > 0) return options[i - 1];
  return options.first;
}

/// Builds the exact comment body sent by the app. Used by both [_send] and the
/// live "what will be sent" preview so the preview can never drift from the
/// real message. Pure: no uploads, no repo detection, no side effects.
String buildOutgoingComment({
  required String text,
  required bool isChat,
  required String commandPrefix,
  required String buildSlug,
  required String projectType,
  required String buildWorkflow,
  required String releaseTag,
  required String apkAsset,
  Iterable<String> imageUrls = const <String>[],
}) {
  final buffer = StringBuffer();
  if (isChat) {
    buffer
      ..writeln('$commandPrefix [CHAT] ')
      ..writeln(text)
      ..writeln();
  } else {
    final typeLabel = switch (projectType) {
      'web' => 'Web project',
      'desktop' => 'Desktop project',
      'other' => 'Other project',
      _ => 'Android app project',
    };
    final workflowName = buildWorkflow.trim();
    final buildInstruction = workflowName.isEmpty
        ? "Project type: $typeLabel. Run the repo's existing tests/checks."
        : 'Project type: $typeLabel. Build workflow: $workflowName. '
              'Follow existing patterns in this repo and make that workflow '
              'pass (tests + build for this project type).';
    final releaseLine = apkAsset.trim().isEmpty
        ? ''
        : ' Release tag: $releaseTag, asset: $apkAsset.';
    buffer
      ..writeln('$commandPrefix ')
      ..writeln(text)
      ..writeln()
      ..writeln('Build repo: $buildSlug. $buildInstruction$releaseLine')
      ..writeln();
  }
  if (imageUrls.isNotEmpty) {
    buffer.writeln('Screenshots:');
    for (final url in imageUrls) {
      buffer.writeln(url);
    }
    buffer.writeln();
  }
  buffer.writeln('_Sent from OC Console on Android._');
  return buffer.toString();
}

/// Trims trailing slashes from a server base URL.
String _trimTrailingSlash(String url) {
  var s = url.trim();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Parses a pasted OpenCode pairing credential into (baseUrl, code).
///
/// Accepts both printed forms of `opencode pair`:
/// - the link line: `https://<host>/auth/connect/<code>`
/// - the QR payload JSON: `{"code":"...","urls":["https://..."]}`
///   (first non-loopback URL wins, matching the CLI's QR choice).
/// Returns null when neither form is found.
({String baseUrl, String code})? parseRemotePairLink(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;
  if (text.startsWith('{')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        final code = (decoded['code'] ?? '').toString();
        final urls = decoded['urls'];
        if (code.isNotEmpty && urls is List && urls.isNotEmpty) {
          String? chosen;
          String? fallback;
          for (final u in urls) {
            final s = u.toString().trim();
            if (s.isEmpty) continue;
            fallback ??= s;
            final host = Uri.tryParse(s)?.host ?? '';
            if (host != 'localhost' && host != '127.0.0.1' && host != '::1') {
              chosen = s;
              break;
            }
          }
          final picked = chosen ?? fallback;
          if (picked != null) {
            return (baseUrl: _trimTrailingSlash(picked), code: code);
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }
  final match =
      RegExp(r'(https?://[^\s]+?)/auth/connect/([A-Za-z0-9_\-\.]+)')
          .firstMatch(text);
  if (match == null) return null;
  return (
    baseUrl: _trimTrailingSlash(match.group(1)!),
    code: match.group(2)!,
  );
}

/// First reply body (iterable is newest-first) from the bot carrying
/// a pair link whose [key] is not in [beforeKeys]. Used by the Pair VM
/// progress flow to spot the fresh link reply. Pure (unit-testable).
String? newPairLinkReplyBody(
  Iterable<({bool isMine, String body, String key})> replies,
  Set<String> beforeKeys,
) {
  for (final r in replies) {
    if (r.isMine || beforeKeys.contains(r.key)) continue;
    if (parseRemotePairLink(r.body) != null) return r.body;
  }
  return null;
}

/// Basic-auth header for the OpenCode v2 API: user `opencode`, password is
/// the server password or the token redeemed from a pairing code.
String remoteBasicAuthHeader(String token) =>
    'Basic ${base64Encode(utf8.encode('opencode:$token'))}';

/// Sessions from `GET /api/session` (`{data: [...]}`), newest first.
List<({String id, String title, int updatedMs, String directory})>
parseRemoteSessions(dynamic decoded) {
  final out = <({String id, String title, int updatedMs, String directory})>[];
  if (decoded is! Map) return out;
  final data = decoded['data'];
  if (data is! List) return out;
  for (final entry in data) {
    if (entry is! Map) continue;
    final id = (entry['id'] ?? '').toString();
    if (id.isEmpty) continue;
    final title = (entry['title'] ?? '').toString().trim();
    final time = entry['time'];
    final updatedMs = time is Map ? (time['updated'] as num?)?.toInt() ?? 0 : 0;
    final location = entry['location'];
    final directory =
        location is Map ? (location['directory'] ?? '').toString() : '';
    out.add((
      id: id,
      title: title.isEmpty ? 'Untitled session' : title,
      updatedMs: updatedMs,
      directory: directory,
    ));
  }
  out.sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
  return out;
}

/// Display messages (oldest first) from `GET /api/session/{id}/message`.
/// The API returns newest-first; user messages carry `text`, assistant
/// messages carry text parts in `content`.
List<({bool mine, String text})> parseRemoteMessages(dynamic decoded) {
  final out = <({bool mine, String text})>[];
  if (decoded is! Map) return out;
  final data = decoded['data'];
  if (data is! List) return out;
  for (final entry in data.reversed) {
    if (entry is! Map) continue;
    final type = (entry['type'] ?? '').toString();
    if (type == 'user') {
      final text = (entry['text'] ?? '').toString();
      if (text.trim().isNotEmpty) out.add((mine: true, text: text));
    } else if (type == 'assistant') {
      final buffer = StringBuffer();
      final content = entry['content'];
      if (content is List) {
        for (final part in content) {
          if (part is Map && part['type'] == 'text') {
            buffer.write((part['text'] ?? '').toString());
          }
        }
      }
      final text = buffer.toString().trim();
      if (text.isNotEmpty) out.add((mine: false, text: text));
    }
  }
  return out;
}

/// Id of the newest completed assistant message (its `time.completed` is
/// set), or '' when none has completed yet. Used to detect a finished
/// reply while polling after sending a prompt.
String remoteCompletedAssistantId(dynamic decoded) {
  if (decoded is! Map) return '';
  final data = decoded['data'];
  if (data is! List) return '';
  for (final entry in data) {
    if (entry is! Map) continue;
    if (entry['type'] != 'assistant') continue;
    final time = entry['time'];
    if (time is Map && time['completed'] != null) {
      return (entry['id'] ?? '').toString();
    }
  }
  return '';
}


/// Finds an explicit `Build repo: owner/name` mention in free text.
/// Returns the slug exactly as written, or null.
String? detectExplicitBuildRepo(String text) {
  final match = RegExp(
    r'Build repo:\s*([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return null;
  // A sentence period after the slug ("Build repo: ddertmo/sonora.") must
  // not become part of the repo name.
  final repo = (match.group(2) ?? '').replaceAll(RegExp(r'[.\-]+$'), '');
  if (repo.isEmpty) return null;
  return '${match.group(1)}/$repo';
}

class _BuildInfo {
  const _BuildInfo({
    required this.status,
    this.conclusion,
    this.url,
    this.downloadUrl,
  });

  final String status;
  final String? conclusion;
  final String? url;

  /// Direct APK download URL resolved from the PR repo's own latest
  /// release (see [apkDownloadUrlFromReleases]). Null until the build has
  /// completed successfully and the release lookup has run.
  final String? downloadUrl;
}

/// Picks the installable APK download URL from a GitHub releases-list
/// payload (`GET /repos/{owner}/{repo}/releases`, newest first). Rolling
/// releases (tag ending in `-latest`, e.g. Sonora's `apk-latest` or
/// CivilWatch's `release-latest`) are preferred over versioned ones
/// wherever they sit in the list, because the rolling asset is the fresh
/// build a finished task should hand the user. `.sha256` sidecars and
/// other non-APK assets are skipped. Pure helper (unit-testable); returns
/// null when no release carries an APK.
String? apkDownloadUrlFromReleases(dynamic decoded) {
  if (decoded is! List) return null;
  String? apkIn(Map release) {
    final assets = release['assets'];
    if (assets is! List) return null;
    for (final asset in assets) {
      if (asset is! Map) continue;
      final name = (asset['name'] ?? '').toString();
      final url = (asset['browser_download_url'] ?? '').toString();
      if (name.toLowerCase().endsWith('.apk') && url.isNotEmpty) return url;
    }
    return null;
  }

  for (final pass in [true, false]) {
    for (final release in decoded) {
      if (release is! Map) continue;
      final tag = (release['tag_name'] ?? '').toString();
      final isRolling = tag.endsWith('-latest');
      if (pass != isRolling) continue;
      final url = apkIn(release);
      if (url != null) return url;
    }
  }
  return null;
}

/// Per-app build-tracking profile: which workflow builds the app, which
/// rolling release tag it publishes to, and what its APK asset is called.
/// Stored per build-repo slug so switching apps in the Menu (or via a
/// task's "Builds in" / auto-detected repo) applies that app's own values
/// instead of one global tag/file left over from another app. Defaults
/// come from [defaultBuildProfileForRepo] and are then corrected against
/// the repo's real workflows/tags/assets fetched from GitHub.
class BuildTrackingProfile {
  const BuildTrackingProfile({
    required this.workflowFile,
    required this.releaseTag,
    required this.apkFile,
  });

  final String workflowFile;
  final String releaseTag;
  final String apkFile;

  Map<String, String> toJson() => {
    'workflow': workflowFile,
    'tag': releaseTag,
    'apk': apkFile,
  };

  static BuildTrackingProfile? fromJson(dynamic value) {
    if (value is! Map) return null;
    return BuildTrackingProfile(
      workflowFile: (value['workflow'] ?? '').toString(),
      releaseTag: (value['tag'] ?? '').toString(),
      apkFile: (value['apk'] ?? '').toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BuildTrackingProfile &&
      other.workflowFile == workflowFile &&
      other.releaseTag == releaseTag &&
      other.apkFile == apkFile;

  @override
  int get hashCode => Object.hash(workflowFile, releaseTag, apkFile);
}

/// Parses the persisted per-repo profile map; junk entries are skipped.
Map<String, BuildTrackingProfile> parseBuildProfiles(dynamic decoded) {
  final result = <String, BuildTrackingProfile>{};
  if (decoded is! Map) return result;
  for (final entry in decoded.entries) {
    final profile = BuildTrackingProfile.fromJson(entry.value);
    if (profile != null && entry.key.toString().isNotEmpty) {
      result[entry.key.toString()] = profile;
    }
  }
  return result;
}

/// The build-tracking defaults for [slug] before any GitHub fetch corrects
/// them. Known apps use their real rolling tag + APK name; any other
/// Flutter app repo defaults to `apk-latest` + `<repo>-latest.apk` (the
/// standard Build APK workflow pattern), which the release fetch then
/// repairs to the repo's actual asset name.
BuildTrackingProfile defaultBuildProfileForRepo(String slug) {
  switch (slug.toLowerCase()) {
    case 'ddertmo/oc-console-android':
      return const BuildTrackingProfile(
        workflowFile: 'build-apk.yml',
        releaseTag: 'apk-latest',
        apkFile: 'OC-Console.apk',
      );
    case 'ddertmo/civilwatch-app':
      return const BuildTrackingProfile(
        workflowFile: 'build-apk.yml',
        releaseTag: 'release-latest',
        apkFile: 'CivilWatch.apk',
      );
    case 'ddertmo/sonora':
      return const BuildTrackingProfile(
        workflowFile: 'build-apk.yml',
        releaseTag: 'apk-latest',
        apkFile: 'Sonora-latest.apk',
      );
    default:
      final repo = slug.split('/').last.trim();
      return BuildTrackingProfile(
        workflowFile: 'build-apk.yml',
        releaseTag: 'apk-latest',
        apkFile: '${repo.isEmpty ? 'app' : repo}-latest.apk',
      );
  }
}

/// Picks a release tag from a repo's real tags: our rolling conventions
/// first (`apk-latest`, then `release-latest`), then any other `-latest`
/// tag, then the first tag. Null when there are no tags.
String? pickReleaseTag(Iterable<String> tags) {
  final list = tags.where((t) => t.isNotEmpty).toList();
  if (list.isEmpty) return null;
  for (final preferred in const ['apk-latest', 'release-latest']) {
    if (list.contains(preferred)) return preferred;
  }
  for (final tag in list) {
    if (tag.endsWith('-latest')) return tag;
  }
  return list.first;
}

/// Picks an APK asset from a release's real assets for [repoSlug]:
/// prefer one whose name matches the repo (ignoring case/punctuation,
/// e.g. `CivilWatch.apk` for `civilwatch-app`), then a `-latest.apk`,
/// then the first APK. Null when the release carries no APK.
String? pickApkAsset(Iterable<String> assets, String repoSlug) {
  final list = assets
      .where((a) => a.toLowerCase().endsWith('.apk'))
      .toList();
  if (list.isEmpty) return null;
  String normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  var repoPart = normalize(repoSlug.split('/').last);
  // Asset names rarely repeat the repo suffix: CivilWatch.apk serves
  // civilwatch-app and OC-Console.apk serves oc-console-android, so match
  // on the distinctive core of the repo name.
  for (final suffix in const ['android', 'app']) {
    if (repoPart.endsWith(suffix) && repoPart.length > suffix.length + 2) {
      repoPart = repoPart.substring(0, repoPart.length - suffix.length);
      break;
    }
  }
  if (repoPart.isNotEmpty) {
    for (final asset in list) {
      if (normalize(asset).contains(repoPart)) return asset;
    }
  }
  for (final asset in list) {
    if (asset.toLowerCase().endsWith('-latest.apk')) return asset;
  }
  return list.first;
}

/// Picks a workflow file from a repo's real workflows: `build-apk.yml`
/// first, then the first listed file. Null when there are none.
String? pickWorkflowFile(Iterable<String> files) {
  final list = files.where((f) => f.isNotEmpty).toList();
  if (list.isEmpty) return null;
  if (list.contains('build-apk.yml')) return 'build-apk.yml';
  return list.first;
}

/// One GitHub Actions workflow run, as shown in the Inbox (the in-app
/// equivalent of the GitHub Mobile inbox rows).
class WorkflowRunInfo {
  const WorkflowRunInfo({
    required this.id,
    required this.repoSlug,
    required this.name,
    required this.title,
    this.status = '',
    this.conclusion,
    this.branch = '',
    this.createdAt,
    this.url = '',
  });

  final int id;
  final String repoSlug;
  final String name;
  final String title;
  final String status;
  final String? conclusion;
  final String branch;
  final DateTime? createdAt;
  final String url;

  bool get isCompleted => status == 'completed';
  bool get isSuccess => isCompleted && conclusion == 'success';
  /// A skipped run did nothing on purpose: in the console repo every
  /// comment triggers both the chat and the task workflows, and the sibling
  /// one (e.g. OC Chat for a task comment) completes as "skipped" while the
  /// real one runs. GitHub still records that run, so without this check
  /// every message appears twice — once running/success, once mislabelled
  /// "Failed". Skipped runs are neither success nor failure and are hidden
  /// from the Inbox list.
  bool get isSkipped => isCompleted && conclusion == 'skipped';
  bool get isFailure =>
      isCompleted && conclusion != 'success' && !isSkipped;
  bool get isRunning => status.isNotEmpty && !isCompleted;

  /// Stable identity of a run across repos: `<repoSlug>#<runId>`.
  String get key => workflowRunKey(repoSlug, id);
}

/// Stable identity of a workflow run across repos.
String workflowRunKey(String repoSlug, int id) => '$repoSlug#$id';

/// Stable identity of a chat/task activity card for local bulk selection.
/// Mirrors the id/url identity used when hiding a single activity.
String replySelectionKey(int id, String url) => id != 0 ? 'id:$id' : 'url:$url';

/// Inclusive slice of [ordered] between keys [a] and [b] (either direction).
/// Returns an empty list if either key is not present. Used by hold-and-drag
/// selection across the visible activity cards.
List<String> selectionKeysBetween(List<String> ordered, String a, String b) {
  final start = ordered.indexOf(a);
  final end = ordered.indexOf(b);
  if (start < 0 || end < 0) return const <String>[];
  final from = start < end ? start : end;
  final to = start < end ? end : start;
  return ordered.sublist(from, to + 1);
}

/// Keys of workflow runs that can be picked for bulk permanent deletion:
/// completed (success **and** failure/cancelled), not bookmarked, not
/// already deleted and not skipped (a skipped sibling workflow did nothing
/// and is hidden from the list anyway). Running runs are left alone so a
/// half-finished build can't disappear. [bookmarkedKeys] and [deletedKeys]
/// are checked again at delete time too.
List<String> selectableRunKeys(
  Iterable<WorkflowRunInfo> runs,
  Iterable<String> bookmarkedKeys, {
  Iterable<String> deletedKeys = const <String>{},
}) => runs
    .where(
      (r) =>
          r.isCompleted &&
          !r.isSkipped &&
          !bookmarkedKeys.contains(r.key) &&
          !deletedKeys.contains(r.key),
    )
    .map((r) => r.key)
    .toList(growable: false);

/// Whether a GitHub run-DELETE status code means the run is gone: 204 (just
/// deleted) or 404 (already gone). Any other 2xx is accepted defensively.
/// Pure helper so both the single and bulk delete paths share one rule.
bool isRunDeleteSuccess(int? statusCode) =>
    statusCode == 204 ||
    statusCode == 404 ||
    (statusCode != null && statusCode >= 200 && statusCode < 300);

/// Deletes [items] one at a time through [deleteOne] (which returns the
/// GitHub status code for that item plus a human-readable error message,
/// empty on success), then reports which were deleted and which failed, in
/// input order. Sequential on purpose: no `Future.wait`, so token refreshes
/// can't race and the API isn't hammered with parallel calls. A thrown
/// exception is recorded as a failure for that item and the loop keeps going
/// — a single failure never hides or aborts the rest. Shared by workflow-run
/// deletion and message (issue-comment) deletion.
///
/// [firstFailureMessage] keeps the *first* failure's reason (status code +
/// GitHub's message, already translated to plain words by the caller) so the
/// bulk-delete banner can show why GitHub refused — e.g. a 403 permission
/// error — instead of a bare "could not delete". Bulk failures almost always
/// share one cause, so the first reason is the useful one.
Future<
  ({List<T> deleted, List<T> failed, String? firstFailureMessage})
>
deleteItemsPermanently<T>(
  List<T> items,
  Future<({int statusCode, String errorMessage})> Function(T) deleteOne,
) async {
  final deleted = <T>[];
  final failed = <T>[];
  String? firstFailureMessage;
  for (final item in items) {
    try {
      final attempt = await deleteOne(item);
      if (isRunDeleteSuccess(attempt.statusCode)) {
        deleted.add(item);
      } else {
        failed.add(item);
        firstFailureMessage ??= attempt.errorMessage.isNotEmpty
            ? '${attempt.statusCode}: ${attempt.errorMessage}'
            : 'GitHub error ${attempt.statusCode}';
      }
    } catch (e) {
      failed.add(item);
      firstFailureMessage ??= e.toString();
    }
  }
  return (
    deleted: deleted,
    failed: failed,
    firstFailureMessage: firstFailureMessage,
  );
}

/// Permanently deletes workflow [runs] from GitHub, one at a time. Thin
/// wrapper over [deleteItemsPermanently] so run deletion and message
/// deletion share exactly one sequential loop and failure-reporting rule.
Future<
  ({
    List<WorkflowRunInfo> deleted,
    List<WorkflowRunInfo> failed,
    String? firstFailureMessage,
  })
>
deleteRunsPermanently(
  List<WorkflowRunInfo> runs,
  Future<({int statusCode, String errorMessage})> Function(WorkflowRunInfo)
  deleteOne,
) => deleteItemsPermanently<WorkflowRunInfo>(runs, deleteOne);

/// Honest wording for the bulk-delete confirmation. Both selected messages
/// (issue comments) and selected workflow runs are permanently deleted from
/// GitHub — success chats, failed tasks and finished runs alike — so the
/// confirm button is red. Anything still running is protected and stays.
({String title, String body, String button}) bulkDeleteCopy({
  required int replyCount,
  required int runCount,
}) {
  final parts = <String>[];
  if (replyCount > 0) {
    parts.add(
      '$replyCount ${replyCount == 1 ? 'message' : 'messages'} will be '
      'permanently deleted from GitHub.',
    );
  }
  if (runCount > 0) {
    parts.add(
      '$runCount ${runCount == 1 ? 'run' : 'runs'} will be permanently '
      'deleted from GitHub.',
    );
  }
  final String title;
  if (replyCount > 0 && runCount > 0) {
    title = 'Permanently delete $replyCount messages and $runCount runs?';
  } else if (replyCount > 0) {
    title =
        'Permanently delete $replyCount '
        '${replyCount == 1 ? 'message' : 'messages'}?';
  } else if (runCount > 0) {
    title =
        'Permanently delete $runCount ${runCount == 1 ? 'run' : 'runs'}?';
  } else {
    title = 'Delete permanently?';
  }
  return (
    title: title,
    body:
        '${parts.join(' ')}\n\n'
        'This cannot be undone. Tasks that are still running are protected '
        'and will stay.',
    button: 'Delete permanently',
  );
}

/// Whether the bulk-delete confirmation is still required. A user who ticked
/// "Never show again" only suppresses it for selections that actually contain
/// messages or runs (real, permanent GitHub deletions). An empty selection
/// keeps confirming.
bool shouldConfirmBulkDelete({
  required bool skipConfirmed,
  required int runCount,
  int replyCount = 0,
}) => !(skipConfirmed && (runCount > 0 || replyCount > 0));

/// Serializes a run so a bookmark survives restarts (and still shows its
/// details even if the run later drops out of the recent-runs list).
Map<String, dynamic> workflowRunToBookmarkJson(WorkflowRunInfo run) => {
  'id': run.id,
  'repoSlug': run.repoSlug,
  'name': run.name,
  'title': run.title,
  'status': run.status,
  'conclusion': run.conclusion,
  'branch': run.branch,
  'createdAt': run.createdAt?.toIso8601String(),
  'url': run.url,
};

/// Inverse of [workflowRunToBookmarkJson]; null for unusable input.
WorkflowRunInfo? workflowRunFromBookmarkJson(dynamic item) {
  if (item is! Map) return null;
  final id = int.tryParse((item['id'] ?? '').toString());
  final repoSlug = (item['repoSlug'] ?? '').toString().trim();
  if (id == null || repoSlug.isEmpty) return null;
  final conclusion = (item['conclusion'] ?? '').toString().trim();
  return WorkflowRunInfo(
    id: id,
    repoSlug: repoSlug,
    name: (item['name'] ?? '').toString().trim().isEmpty
        ? 'Workflow run'
        : (item['name'] ?? '').toString().trim(),
    title: (item['title'] ?? '').toString().trim(),
    status: (item['status'] ?? '').toString().trim().toLowerCase(),
    conclusion: conclusion.isEmpty ? null : conclusion.toLowerCase(),
    branch: (item['branch'] ?? '').toString().trim(),
    createdAt: DateTime.tryParse((item['createdAt'] ?? '').toString()),
    url: (item['url'] ?? '').toString().trim(),
  );
}

/// Human label for a run/job/step state, e.g. "Failed" or "Running".
/// Pure helper (unit-testable): takes plain status/conclusion strings.
String workflowStateLabel(String status, String? conclusion) {
  if (status.isEmpty) return 'Unknown';
  if (status != 'completed') return 'Running';
  if (conclusion == 'skipped') return 'Skipped';
  return conclusion == 'success' ? 'Success' : 'Failed';
}

/// Parses one entry of `workflow_runs` from the Actions API.
/// Returns null for anything that is not a usable run object.
WorkflowRunInfo? parseWorkflowRun(dynamic item, String repoSlug) {
  if (item is! Map) return null;
  final id = int.tryParse((item['id'] ?? '').toString());
  if (id == null) return null;
  final name = (item['name'] ?? '').toString().trim();
  final displayTitle = (item['display_title'] ?? '').toString().trim();
  final conclusion = (item['conclusion'] ?? '').toString().trim();
  return WorkflowRunInfo(
    id: id,
    repoSlug: repoSlug,
    name: name.isEmpty ? 'Workflow run' : name,
    title: displayTitle.isNotEmpty
        ? displayTitle
        : (name.isEmpty ? 'Workflow run' : name),
    status: (item['status'] ?? '').toString().trim().toLowerCase(),
    conclusion: conclusion.isEmpty ? null : conclusion.toLowerCase(),
    branch: (item['head_branch'] ?? '').toString().trim(),
    createdAt: DateTime.tryParse((item['created_at'] ?? '').toString())
        ?.toLocal(),
    url: (item['html_url'] ?? '').toString(),
  );
}

/// Repo slug mapped to an Inbox CHATS chip number (null = no fixed mapping).
///
/// The Actions API payload has no chat/issue link, so runs are attributed by
/// the repo they were fetched from. This is the single source of truth used
/// by both [workflowRunMatchesChat] and `_refreshRuns` — keeping one mapping
/// avoids the two drifting apart and reintroducing mixed runs.
String? chatRepoSlug(int number, String consoleSlug) => switch (number) {
  1 => consoleSlug,
  2 => 'ddertmo/sonora',
  3 => 'ddertmo/oc-console-android',
  _ => null,
};

/// Repo slug inferred from chat-title keywords, for chats outside 1/2/3.
/// "android" is checked before the generic "console".
String? chatRepoSlugFromTitle(String title, String consoleSlug) {
  final lower = title.toLowerCase();
  if (lower.contains('android')) return 'ddertmo/oc-console-android';
  if (lower.contains('sonora')) return 'ddertmo/sonora';
  if (lower.contains('console')) return consoleSlug;
  return null;
}

/// Whether a workflow run belongs to an Inbox CHATS chip.
///
/// Numbers 1/2/3 are primary: a renamed chat must not silently jump to a
/// different repo just because its title happens to mention "android" or
/// "sonora". Other chat numbers fall back to a title keyword.
bool workflowRunMatchesChat(
  WorkflowRunInfo run,
  int chatNumber,
  String chatTitle,
  String consoleSlug,
) {
  final slug =
      chatRepoSlug(chatNumber, consoleSlug) ??
      chatRepoSlugFromTitle(chatTitle, consoleSlug);
  if (slug == null) return false;
  return run.repoSlug.toLowerCase() == slug.toLowerCase();
}

/// Pure run filter combining the CHATS chip and the top status filter.
/// Unit-testable without widget/pump scaffolding.
bool workflowRunMatchesFilter(
  WorkflowRunInfo run, {
  required int? chatNumber,
  required String chatTitle,
  required String consoleSlug,
  required String statusFilter,
}) {
  if (chatNumber != null &&
      !workflowRunMatchesChat(run, chatNumber, chatTitle, consoleSlug)) {
    return false;
  }
  if (statusFilter == 'failed') return run.isFailure;
  return true;
}

/// Whether an Inbox item arrived after the user's last visit and should show
/// a "New" badge. A null watermark (first ever launch) means nothing is new,
/// so a fresh install never shows bogus badges on old items.
bool isInboxItemNew(DateTime? created, DateTime? seenAt) {
  if (created == null || seenAt == null) return false;
  return created.isAfter(seenAt);
}

/// Sorts workflow runs for the Inbox without mutating [runs].
///
/// In 'New' mode the current chat's runs are pinned first, then unread runs,
/// then everything else newest-first. In 'All' mode it is plain newest-first.
/// Null dates always sink to the bottom; equal dates break by id descending so
/// the order is stable across refreshes (list, Select-All and range-select all
/// share this one order).
List<WorkflowRunInfo> sortWorkflowRunsForInbox(
  Iterable<WorkflowRunInfo> runs, {
  required bool newFirst,
  DateTime? seenAt,
  int? currentChatNumber,
  String currentChatTitle = '',
  String consoleSlug = '',
}) {
  final sorted = runs.toList();
  int priority(WorkflowRunInfo run) {
    if (!newFirst) return 0;
    if (currentChatNumber != null &&
        workflowRunMatchesChat(
          run,
          currentChatNumber,
          currentChatTitle,
          consoleSlug,
        )) {
      return 2;
    }
    if (isInboxItemNew(run.createdAt, seenAt)) return 1;
    return 0;
  }

  sorted.sort((a, b) {
    final pa = priority(a);
    final pb = priority(b);
    if (pa != pb) return pb.compareTo(pa);
    final ca = a.createdAt;
    final cb = b.createdAt;
    if (ca == null && cb == null) return b.id.compareTo(a.id);
    if (ca == null) return 1;
    if (cb == null) return -1;
    final byDate = cb.compareTo(ca);
    return byDate != 0 ? byDate : b.id.compareTo(a.id);
  });
  return sorted;
}

/// Why a run cannot be deleted from this app, or null when it can. Shared by
/// the per-row trash and the detail-sheet delete so both explain refusals
/// instead of silently doing nothing.
String? runDeleteBlockReason(
  WorkflowRunInfo run,
  Iterable<String> bookmarkedKeys,
) {
  if (bookmarkedKeys.contains(run.key)) {
    return 'This run is bookmarked, so it cannot be deleted. '
        'Remove the bookmark first if you really want it gone.';
  }
  if (!run.isCompleted) {
    return 'This run is still running. Wait for it to finish before deleting it.';
  }
  return null;
}

/// `https://github.com/owner/repo/actions/runs/123` -> (slug, 123).
/// Lets reply cards open run details in-app instead of the browser.
({String slug, int id})? parseWorkflowRunUrl(String url) {
  final match = RegExp(
    r'https://github\.com/([^/\s]+/[^/\s]+)/actions/runs/(\d+)',
  ).firstMatch(url);
  if (match == null) return null;
  final id = int.tryParse(match.group(2) ?? '');
  if (id == null) return null;
  return (slug: match.group(1) ?? '', id: id);
}

final RegExp _mergeTaskTitlePattern = RegExp(
  r'^Merge\s+opencode/task-\d+',
  caseSensitive: false,
);

/// Readable title for an Inbox workflow run. A GitHub merge-task title (e.g.
/// "Merge opencode/task-4974… (auto-merge …)") is replaced by the first
/// sentence of the `Summary:` in the newest bot result comment that links this
/// exact run. Every other title is returned unchanged. Pure helper.
String friendlyRunTitle(
  WorkflowRunInfo run,
  Iterable<({String body, bool isMine})> replies,
) {
  final title = run.title.isNotEmpty ? run.title : run.name;
  if (!_mergeTaskTitlePattern.hasMatch(title)) return title;

  final links = RegExp(r'https://github\.com/[^\s)>\]]+/actions/runs/\d+');
  final summaryLabel = RegExp(r'Summary\s*:', caseSensitive: false);
  final sectionStop = RegExp(
    r'^(changed\s+files|p(ull\s+)?r\b|run\s*:|#{1,6}\s)',
    caseSensitive: false,
  );

  for (final reply in replies) {
    if (reply.isMine) continue;
    final body = reply.body;

    // The comment must link this exact run (slug compared case-insensitively).
    var linked = false;
    for (final match in links.allMatches(body)) {
      final parsed = parseWorkflowRunUrl(match.group(0) ?? '');
      if (parsed == null) continue;
      if (parsed.id == run.id &&
          parsed.slug.toLowerCase() == run.repoSlug.toLowerCase()) {
        linked = true;
        break;
      }
    }
    if (!linked) continue;

    // An ack links the run too, but only a result carries a Summary label.
    final label = summaryLabel.firstMatch(body);
    if (label == null) continue;

    final parts = <String>[];
    for (final rawLine in body.substring(label.end).trimLeft().split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || sectionStop.hasMatch(line)) break;
      parts.add(line);
    }
    if (parts.isEmpty) continue;

    var headline = parts
        .join(' ')
        .replaceAllMapped(
          RegExp(r'\[([^\]]+)\]\([^)]+\)'),
          (m) => m.group(1) ?? '',
        )
        .replaceAll(RegExp(r'https?://\S+'), '')
        .replaceAll('**', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Strip heading/bullet decoration after whitespace has collapsed, so a
    // stray "**" line before the bullet cannot leave the "- " in place.
    headline = headline.replaceAll(RegExp(r'^#{1,6}\s*|^[-*]\s+'), '').trim();
    final sentenceEnd = RegExp(r'[.!?](?=\s|$)').firstMatch(headline);
    if (sentenceEnd != null) {
      headline = headline.substring(0, sentenceEnd.end);
    }
    headline = headline.replaceAll(RegExp(r'[.!?,;:\s]+$'), '').trim();
    if (headline.isNotEmpty) return headline;
  }
  return title;
}

class RunStepInfo {
  const RunStepInfo({required this.name, this.status = '', this.conclusion});

  final String name;
  final String status;
  final String? conclusion;
}

class RunJobInfo {
  const RunJobInfo({
    required this.name,
    this.id,
    this.status = '',
    this.conclusion,
    this.steps = const [],
  });

  final String name;
  final int? id;
  final String status;
  final String? conclusion;
  final List<RunStepInfo> steps;

  bool get isFailure => status == 'completed' && conclusion != 'success';
}

/// Pulls the meaningful error lines out of a job log so the Inbox can show
/// *why* a run failed instead of just "Failed". Keeps the last few lines
/// that look like errors, ANSI-stripped and capped. Pure helper.
List<String> extractErrorLines(String logs) {
  final ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');
  final timestamp = RegExp(r'^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s*');

  bool isStrong(String lower) =>
      lower.contains('error:') ||
      lower.contains('remote rejected') ||
      lower.contains('without `workflow` scope') ||
      lower.contains('refusing to allow') ||
      lower.contains('build failed') ||
      lower.contains('exit code 1') ||
      lower.contains('operation was canceled') ||
      lower.contains('operation was cancelled');

  bool isWeak(String lower) =>
      lower.contains('failed') ||
      lower.contains('unavailable') ||
      lower.contains('usage limit') ||
      lower.contains('rate limit') ||
      lower.contains('permission denied') ||
      lower.contains('access denied') ||
      lower.contains('fatal');

  final strong = <String>[];
  final weak = <String>[];
  for (final raw in logs.split('\n')) {
    var line = raw.replaceAll(ansi, '').trim();
    if (line.isEmpty) continue;
    // GitHub's own runner annotations are noise for the user.
    if (line.startsWith('##[')) continue;
    line = line.replaceFirst(timestamp, '');
    // Test-runner pass lines (checkmarks, .dart paths) mention words like
    // "logError" / "access_denied" but are successes, not failures.
    if (line.contains('✅') ||
        line.contains('All tests passed') ||
        line.contains('.dart:')) {
      continue;
    }
    final lower = line.toLowerCase();
    final shown = line.length > 220 ? '${line.substring(0, 220)}…' : line;
    if (isStrong(lower)) {
      if (strong.isEmpty || strong.last != shown) strong.add(shown);
    } else if (isWeak(lower)) {
      if (weak.isEmpty || weak.last != shown) weak.add(shown);
    }
  }
  final picked = strong.isNotEmpty ? strong : weak;
  const maxLines = 5;
  return picked.length <= maxLines
      ? picked
      : picked.sublist(picked.length - maxLines);
}

/// Cleans a reply / PR body for display in the app. The ready-to-send task
/// block, `<sub>`/`<details>`/HTML noise and bot status lines are stripped.
/// Fenced code blocks are kept line-for-line — indentation, `#`, `**` and
/// backticks inside a fence are left alone so code stays copyable. Set
/// [forCopy] to keep the fence markers and skip the 700-character display cap
/// (the Copy button uses this so a pasted reply is complete and un-mangled).
/// Pure top-level helper (unit-testable).
String cleanReplyBody(String value, {bool forCopy = false}) {
  // Strip the ready-to-send task block and hidden HTML before walking lines.
  // It is shown as a button, not raw text, and must never leak into a copy.
  var text = value.replaceAll(
    RegExp(r'---TASK---[\s\S]*?---END TASK---'),
    '',
  );
  text = text.replaceAll(RegExp(r'<sub>[\s\S]*?</sub>'), '');
  text = text.replaceAll(
    RegExp(r'<details[\s\S]*?</details>', caseSensitive: false),
    '',
  );
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  const skipExact = {
    '✅ Done',
    '❌ Failed',
    '⏳ Working on it...',
    '⏳ Working on it…',
    '💬 Assistant',
  };
  final fence = RegExp(r'^\s*(```|~~~)');
  final lines = <String>[];
  var inFence = false;
  for (final raw in text.split('\n')) {
    if (fence.hasMatch(raw)) {
      // Keep the fence markers only for a verbatim paste; display drops them
      // so a code block reads as plain text.
      if (forCopy) lines.add(raw.trimRight());
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      // Inside a fence keep every character: indentation, '#', '**',
      // backticks and repeated spaces are all meaningful in code.
      lines.add(raw);
      continue;
    }
    var line = raw.trim();
    line = line.replaceAll(RegExp(r'^/(oc|opencode)[[:space:]]+'), '');
    if (line.startsWith('[CHAT]')) line = line.substring(6).trim();
    if (line == '_Sent from OC Console on Android._') continue;
    if (line.isEmpty) continue;
    if (RegExp(r'^[-*]\s*(Run|Eyes|Planner|Reviewer|Builder|Vision)\b')
        .hasMatch(line)) {
      continue;
    }
    if (RegExp(r'^https://github\.com/\S+/actions/runs/\d+\s*$')
        .hasMatch(line)) {
      continue;
    }
    if (RegExp(r'^https://github\.com/\S+/pull/\d+\s*$').hasMatch(line)) {
      continue;
    }
    if (line.contains('/releases/download/')) continue;
    line = line.replaceAll(
      RegExp(r'https://github\.com/\S+/actions/runs/\d+'),
      '',
    );
    line = line.replaceAll(RegExp(r'https://github\.com/\S+/pull/\d+'), '');
    line = line.replaceAll(RegExp(r'^#{1,6}\s*'), '');
    line = line.replaceAll('**', '').replaceAll('`', '');
    line = line.replaceAll(RegExp(r'\s+'), ' ').trim();
    line = line.replaceAll(RegExp(r'[:\s]+$'), '');
    if (line.isEmpty || skipExact.contains(line)) continue;
    lines.add(line);
  }
  if (lines.isEmpty) return '';
  // Strip the command that started the message ("/oc …" -> "…").
  if (lines.first.startsWith('/')) {
    final space = lines.first.indexOf(' ');
    if (space > 0) {
      lines[0] = lines.first.substring(space + 1).trim();
    } else {
      lines.removeAt(0);
    }
    lines.removeWhere((l) => l.isEmpty);
    if (lines.isEmpty) return '';
  }
  var out = lines.join('\n');
  // The display preview is capped; a copy must include the full text.
  if (!forCopy && out.length > 700) out = '${out.substring(0, 700)}…';
  return out;
}

/// How many steps (across all jobs) are completed vs total, for the
/// run-details progress bar. Pure helper (unit-testable).
({int done, int total}) runStepCounts(List<RunJobInfo> jobs) {
  var done = 0;
  var total = 0;
  for (final job in jobs) {
    for (final step in job.steps) {
      total++;
      if (step.status == 'completed') done++;
    }
  }
  return (done: done, total: total);
}

/// Whether a run's steps should keep refreshing while its detail sheet is
/// open. Runs opened from a bare URL carry an empty status; treating those as
/// "unknown" (no poll) keeps their existing amber progress-bar look intact.
bool runStepsShouldPoll(String status) =>
    status.isNotEmpty && status != 'completed';

/// Cache merge rule for freshly fetched steps: a non-empty result wins, but
/// an empty result never erases a previously good (non-empty) list — GitHub's
/// jobs endpoint is eventually consistent for queued runs. Pure helper.
List<RunJobInfo> mergeRunJobsCache(
  List<RunJobInfo>? cached,
  List<RunJobInfo> fresh,
) => fresh.isNotEmpty || cached == null || cached.isEmpty ? fresh : cached;

/// Hourglass that slowly rotates while a run/job/step is running, so
/// progress in the Inbox and run details is visibly alive.
class _AnimatedHourglass extends StatefulWidget {
  const _AnimatedHourglass({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  State<_AnimatedHourglass> createState() => _AnimatedHourglassState();
}

class _AnimatedHourglassState extends State<_AnimatedHourglass>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _controller,
    child: Icon(Icons.hourglass_top, size: widget.size, color: widget.color),
  );
}

/// Parses the `jobs` array from `GET .../actions/runs/{id}/jobs`.
List<RunJobInfo> parseRunJobs(dynamic decoded) {
  if (decoded is! Map) return const [];
  final jobsRaw = decoded['jobs'];
  final jobs = jobsRaw is List ? jobsRaw : const [];
  final parsed = <RunJobInfo>[];
  for (final item in jobs) {
    if (item is! Map) continue;
    final conclusion = (item['conclusion'] ?? '').toString().trim();
    final steps = <RunStepInfo>[];
    final stepsRaw = item['steps'];
    for (final step in (stepsRaw is List ? stepsRaw : const [])) {
      if (step is! Map) continue;
      final stepConclusion = (step['conclusion'] ?? '').toString().trim();
      steps.add(
        RunStepInfo(
          name: (step['name'] ?? '').toString().trim(),
          status: (step['status'] ?? '').toString().trim().toLowerCase(),
          conclusion: stepConclusion.isEmpty
              ? null
              : stepConclusion.toLowerCase(),
        ),
      );
    }
    parsed.add(
      RunJobInfo(
        name: (item['name'] ?? '').toString().trim(),
        id: int.tryParse((item['id'] ?? '').toString()),
        status: (item['status'] ?? '').toString().trim().toLowerCase(),
        conclusion: conclusion.isEmpty ? null : conclusion.toLowerCase(),
        steps: steps,
      ),
    );
  }
  return parsed;
}

/// A reply is a chat reply only when a chat marker *leads* the body. A task or
/// failure reply that merely quotes `[CHAT]` mid-body must not be mislabelled
/// as an assistant/chat reply (the "error chat" on the Task screen).
bool replyBodyIsChat(String body) {
  final b = body.trimLeft();
  return b.startsWith('💬') ||
      b.startsWith('/oc [CHAT]') ||
      b.startsWith('/opencode [CHAT]') ||
      b.startsWith('[CHAT]');
}

/// A strong completion marker or a leading "Done" — a success reply that says
/// "done" mid-body is not a completion result.
bool replyBodyIsDone(String body) =>
    body.contains('✅') || body.trimLeft().startsWith('Done');

/// A strong failure marker or a leading "Failed" — a reply saying "failed
/// tests fixed" mid-body must not be painted red or filed under Failed.
bool replyBodyIsFailed(String body) =>
    body.contains('❌') || body.trimLeft().startsWith('Failed');

/// A task run times out after 350 minutes (~5h50m). An ack older than this
/// with no result after it is certainly dead (the run died or was deleted
/// before posting). Use a real Duration comparison — not `inHours`, which
/// truncates and would treat a 5h59m ack as fresh past the 6h mark.
const Duration workingAckTimeout = Duration(hours: 6);

/// True when an ack created at [created] is older than [workingAckTimeout] as
/// of [now]. Null clock values are treated as not expired (back-compat for
/// callers without timestamps; GitHub normally supplies created_at).
bool ackHasExpired(DateTime? created, DateTime? now) =>
    created != null &&
    now != null &&
    now.difference(created) > workingAckTimeout;

/// True only when the reply at [index] is the newest bot reply, is an
/// unfinished "Working on it" ack (not a chat/done/failed result), and is
/// older than [workingAckTimeout] — a run that died with no result ever
/// posted. An ack with a newer result completed normally and is NOT stale.
/// Newest-first list; pure helper (unit-testable).
bool replyIsStaleAckAt(
  List<({String body, bool isMine, DateTime? created})> repliesNewestFirst,
  int index, {
  DateTime? now,
}) {
  if (index < 0 || index >= repliesNewestFirst.length) return false;
  final r = repliesNewestFirst[index];
  if (r.isMine) return false;
  final body = r.body;
  if (replyBodyIsChat(body) ||
      replyBodyIsDone(body) ||
      replyBodyIsFailed(body)) {
    return false;
  }
  if (!body.contains('Working on it')) return false;
  // Must be the newest bot reply: a newer chat/done/failed result means the
  // task finished and this ack is just completed history, not a stale run.
  for (var i = 0; i < index; i++) {
    if (!repliesNewestFirst[i].isMine) return false;
  }
  return ackHasExpired(r.created, now);
}

/// Whether the newest bot reply is still an in-progress ack (not a finished
/// chat/done/failed result or an ack older than [workingAckTimeout] with no
/// result). Replies are newest-first. This stops a stale "Working on it"
/// quote from leaving a permanent live banner on screen.
bool isLatestReplyWorking(
  Iterable<({String body, bool isMine, DateTime? created})> replies, {
  DateTime? now,
}) {
  for (final r in replies) {
    if (r.isMine) continue;
    final body = r.body;
    if (replyBodyIsChat(body) ||
        replyBodyIsDone(body) ||
        replyBodyIsFailed(body)) {
      return false;
    }
    if (ackHasExpired(r.created, now)) return false;
    return body.contains('Working on it');
  }
  return false;
}

/// Whether the reply at [index] in a newest-first list belongs to a task
/// that is still running: the newest bot reply is an unfinished "Working on
/// it" ack, and the target is either that ack itself or the user's task
/// message that started it (the first own message older than the ack). A
/// stale ack with a done/failed reply after it is finished history and is
/// NOT protected. Running tasks cannot be deleted — on GitHub or here —
/// until they finish. Pure helper (unit-testable).
bool replyIsRunningAt(
  List<({String body, bool isMine, DateTime? created})> repliesNewestFirst,
  int index, {
  DateTime? now,
}) {
  if (index < 0 || index >= repliesNewestFirst.length) return false;
  if (!isLatestReplyWorking(repliesNewestFirst, now: now)) return false;
  var botIndex = -1;
  for (var i = 0; i < repliesNewestFirst.length; i++) {
    if (!repliesNewestFirst[i].isMine) {
      botIndex = i;
      break;
    }
  }
  if (botIndex < 0) return false;
  if (index == botIndex) return true;
  if (!repliesNewestFirst[index].isMine) return false;
  // The task that started the running ack: first own message after it.
  for (var i = botIndex + 1; i < repliesNewestFirst.length; i++) {
    if (repliesNewestFirst[i].isMine) return index == i;
  }
  return false;
}

/// Index of the reply to show in the chat live preview, or -1 for none.
/// Prefers the newest chat reply, then the newest ack. Failed/done results and
/// stale replies (older than an hour with nothing pending) are skipped so a
/// task error never appears as "Latest assistant reply".
int chatPreviewReplyIndex(
  List<({String body, bool isMine, DateTime? created})> replies, {
  required bool awaiting,
  required DateTime now,
}) {
  for (var i = 0; i < replies.length; i++) {
    final r = replies[i];
    if (r.isMine) continue;
    final body = r.body;
    if (replyBodyIsFailed(body) || replyBodyIsDone(body)) continue;
    final isChat = replyBodyIsChat(body);
    final isAck = body.contains('Working on it');
    if (!isChat && !isAck) continue;
    if (!awaiting &&
        (r.created == null || now.difference(r.created!).inHours >= 1)) {
      continue;
    }
    return i;
  }
  return -1;
}

class _Reply {
  const _Reply({
    required this.body,
    required this.url,
    required this.created,
    required this.id,
    required this.author,
    required this.isMine,
  });

  final String body;
  final String url;
  final DateTime? created;
  final int id;
  final String author;
  final bool isMine;

  bool get isAck => body.contains('Working on it');
  bool get isChat => replyBodyIsChat(body);
  // Chat replies keep their Assistant label; they never double as a done or
  // failed result, even if they happen to quote a status word or emoji.
  bool get isDone => !isChat && replyBodyIsDone(body);
  bool get isFailed => !isChat && replyBodyIsFailed(body);

  /// Ready-to-send task prepared by the chat assistant, if any.
  String? get taskPrompt => extractTaskPrompt(body);

  String? get prUrl =>
      RegExp(r'https://github\.com/[^\s)>\]]+/pull/\d+')
          .firstMatch(body)
          ?.group(0);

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

/// Live chat with a paired remote OpenCode server (the user's rented
/// VM, paired from Profile via a one-time `opencode pair` link).
/// Sessions run on the VM (`/api/session`), so the conversation keeps
/// its memory in that session until the VM/server wipes it; prompts
/// and models never leave the VM. GitHub task/chat flows are untouched.
class RemoteChatPage extends StatefulWidget {
  const RemoteChatPage({
    super.key,
    required this.url,
    required this.token,
    this.onStopWipe,
  });

  final String url;
  final String token;

  /// Called on Stop so the owner can also end the GitHub chat session
  /// (/stop), which wipes the tunnel + session on the workflow VM.
  final VoidCallback? onStopWipe;

  @override
  State<RemoteChatPage> createState() => _RemoteChatPageState();
}

class _RemoteChatPageState extends State<RemoteChatPage> {
  final _input = TextEditingController();
  List<({String id, String title, int updatedMs, String directory})>
      _sessions = [];
  String _sessionId = '';
  List<({bool mine, String text})> _messages = [];
  bool _loading = false;
  bool _sending = false;
  String _lastCompletedId = '';
  String _note = '';
  int _sendGen = 0;

  Map<String, String> get _headers => {
        'Authorization': remoteBasicAuthHeader(widget.token),
        'Content-Type': 'application/json',
      };

  Uri _uri(String path) => Uri.parse('${widget.url}$path');

  @override
  void initState() {
    super.initState();
    _loadSessions();
  }

  @override
  void dispose() {
    _sendGen++;
    _input.dispose();
    super.dispose();
  }

  void _say(String text) {
    if (!mounted) return;
    setState(() => _note = text);
  }

  Future<void> _loadSessions() async {
    setState(() => _loading = true);
    try {
      final res = await http
          .get(_uri('/api/session'), headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw Exception('session list failed (${res.statusCode})');
      }
      final sessions = parseRemoteSessions(jsonDecode(res.body));
      if (!mounted) return;
      setState(() => _sessions = sessions);
      if (_sessionId.isEmpty && sessions.isNotEmpty) {
        await _selectSession(sessions.first.id, quiet: true);
      } else if (_sessionId.isNotEmpty) {
        await _loadMessages();
      }
    } catch (e) {
      _say('Could not reach your VM: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectSession(String id, {bool quiet = false}) async {
    if (!mounted) return;
    setState(() {
      _sessionId = id;
      _messages = [];
      _lastCompletedId = '';
      _sendGen++;
      _sending = false;
    });
    await _loadMessages();
    if (!quiet) _say('');
  }

  Future<bool> _loadMessages({String? completedAfter}) async {
    if (_sessionId.isEmpty) return false;
    final res = await http
        .get(_uri('/api/session/$_sessionId/message'), headers: _headers)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('messages failed (${res.statusCode})');
    }
    final decoded = jsonDecode(res.body);
    final completedId = remoteCompletedAssistantId(decoded);
    if (!mounted) return false;
    setState(() {
      _messages = parseRemoteMessages(decoded);
      _lastCompletedId = completedId;
    });
    return completedAfter != null &&
        completedId.isNotEmpty &&
        completedId != completedAfter;
  }

  Future<void> _newSession() async {
    setState(() => _loading = true);
    try {
      final res = await http
          .post(
            _uri('/api/session'),
            headers: _headers,
            body: jsonEncode({'title': 'OC Console chat'}),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('new session failed (${res.statusCode})');
      }
      final decoded = jsonDecode(res.body);
      final data = decoded is Map ? decoded['data'] : null;
      final id = data is Map ? (data['id'] ?? '').toString() : '';
      if (id.isEmpty) throw Exception('VM did not return a session id');
      await _loadSessions();
      await _selectSession(id, quiet: true);
      _say('New remote session started on your VM.');
    } catch (e) {
      _say('Could not start a session: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    if (_sessionId.isEmpty) {
      _say('Start or pick a session first (＋ button).');
      return;
    }
    final gen = ++_sendGen;
    final before = _lastCompletedId;
    setState(() {
      _sending = true;
      _messages = [..._messages, (mine: true, text: text)];
      _note = 'Working on your VM…';
    });
    _input.clear();
    try {
      final res = await http
          .post(
            _uri('/api/session/$_sessionId/prompt'),
            headers: _headers,
            body: jsonEncode({'text': text}),
          )
          .timeout(const Duration(seconds: 30));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('send failed (${res.statusCode})');
      }
      // Poll until a NEW assistant reply completes (max ~3 minutes).
      var done = false;
      for (var i = 0; i < 90 && mounted && gen == _sendGen && _sending; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        try {
          done = await _loadMessages(completedAfter: before);
        } catch (_) {
          // Keep polling through transient errors.
        }
        if (done) break;
      }
      if (mounted && gen == _sendGen) {
        _say(
          done
              ? ''
              : 'Still working on your VM — it may take longer. '
                  'Reopen this session in a bit to see the reply.',
        );
      }
    } catch (e) {
      _say('Send failed: $e');
    } finally {
      if (mounted && gen == _sendGen) setState(() => _sending = false);
    }
  }

  Future<void> _stop() async {
    _sendGen++;
    if (mounted) setState(() => _sending = false);
    if (_sessionId.isEmpty) return;
    try {
      await http
          .post(_uri('/api/session/$_sessionId/interrupt'), headers: _headers)
          .timeout(const Duration(seconds: 15));
      widget.onStopWipe?.call();
      _say('Stopped — session wiped.');
      await _loadMessages();
    } catch (e) {
      _say('Stop failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(widget.url)?.host ?? widget.url;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        title: Text(
          'Remote VM chat',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'New session',
            onPressed: _loading ? null : _newSession,
            icon: const Icon(Icons.add),
          ),
          IconButton(
            tooltip: 'Refresh sessions',
            onPressed: _loading ? null : _loadSessions,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Row(
              children: [
                const Icon(Icons.dns_outlined, size: 16, color: _accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$host · live sessions on your VM',
                    style:
                        const TextStyle(color: _muted, fontSize: 12.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Session',
                hintText: 'No sessions yet — tap + to start one',
              ),
              child: DropdownButton<String>(
                value: _sessions.any((s) => s.id == _sessionId)
                    ? _sessionId
                    : null,
                isExpanded: true,
                underline: const SizedBox.shrink(),
                hint: const Text('No sessions yet — tap + to start one'),
                items: [
                  for (final s in _sessions)
                    DropdownMenuItem(
                      value: s.id,
                      child: Text(s.title, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _loading
                    ? null
                    : (value) {
                        if (value != null) _selectSession(value);
                      },
              ),
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          Expanded(
            child: _messages.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No messages yet. Start a session (+), then '
                        'type below — this chats live with OpenCode on '
                        'your VM.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: _muted, height: 1.5),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    itemCount: _messages.length,
                    itemBuilder: (context, i) {
                      final m = _messages[i];
                      return Align(
                        alignment:
                            m.mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 560),
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: m.mine ? _accent : _card,
                            borderRadius: BorderRadius.circular(14),
                            border: m.mine
                                ? null
                                : Border.all(color: _border),
                          ),
                          child: SelectableText(
                            m.text,
                            style: TextStyle(
                              color: m.mine
                                  ? const Color(0xFF03170A)
                                  : _text,
                              fontSize: 13.5,
                              height: 1.45,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _note,
                  style: const TextStyle(color: _muted, fontSize: 12.5),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      hintText: 'Message your VM session…',
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                if (_sending)
                  IconButton(
                    tooltip: 'Stop',
                    onPressed: _stop,
                    icon: const Icon(Icons.stop_circle_outlined, color: _red),
                  ),
                FilledButton.icon(
                  onPressed: _sending ? null : _send,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF12994A),
                    foregroundColor: Colors.white,
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  icon: _sending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF03170A),
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 16),
                  label: Text(_sending ? 'Working…' : 'Send'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _ConsolePageState extends State<ConsolePage> {
  // Advanced/manual fallback only. The normal flow never shows a token field;
  // the access token lives in secure storage (Android Keystore), never in the UI.
  final _manualToken = TextEditingController();
  String _remoteUrl = ''; // paired VM base URL (Profile > Remote OpenCode)
  String _remoteToken = ''; // token redeemed from a one-time pair link
  String _remoteInfo = '';
  bool _remoteBusy = false;
  final _owner = TextEditingController(text: 'ddertmo');
  final _repo = TextEditingController(text: 'opencode-console');
  final _issue = TextEditingController(text: '1');
  final _task = TextEditingController();
  final _inboxReply = TextEditingController();
  final _commandController = TextEditingController(text: '/oc');
  final _workflowController = TextEditingController(text: 'build-apk.yml');
  final _tagController = TextEditingController(text: 'apk-latest');
  final _assetController = TextEditingController(text: 'Sonora-latest.apk');
  // Build repository (where code/PRs/builds/releases live) — separate from
  // the target/console repository above where tasks are sent.
  final _buildOwner = TextEditingController(text: 'ddertmo');
  final _buildRepo = TextEditingController(text: 'sonora');

  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  final List<XFile> _images = [];
  final List<_Reply> _replies = [];

  // Inbox: latest workflow runs from the console + build repos.
  final List<WorkflowRunInfo> _runs = [];
  bool _refreshingRuns = false;

  // Bookmarked runs (snapshot per run key): protected from deletion and
  // shown pinned at the top of WORKFLOW RUNS. Deleted run keys are the
  // tombstone for runs permanently deleted on GitHub (single trash button or
  // bulk delete); they stay hidden even if a stale list still contains them.
  final Map<String, WorkflowRunInfo> _bookmarkedRuns = {};
  final Set<String> _deletedRunKeys = {};

  Timer? _timer;
  bool _busy = false;
  bool _refreshing = false;
  bool _showManualToken = false;
  bool _connecting = false;
  bool _deviceConnecting = false;
  bool _deviceCancelled = false;
  String? _deviceUserCode;
  String? _deviceVerificationUri;
  bool _statusIsError = false;
  String? _status;

  // Bottom-navigation tabs: 0 Task, 1 Inbox, 2 Profile, 3 Menu.
  int _tab = 0;

  // Universal settings (Menu tab).
  bool _autoMerge = true;
  String _commandPrefix = '/oc';
  String _buildWorkflow = 'build-apk.yml';
  String _releaseTag = 'apk-latest';
  String _apkAsset = 'Sonora-latest.apk';

  /// Centralized per-app build profiles, keyed by build-repo slug. Every
  /// [_save] stores the current workflow/tag/APK under the current build
  /// repo, and switching repos reapplies that repo's own profile (or its
  /// defaults) instead of leaking another app's tag/file into it.
  final Map<String, BuildTrackingProfile> _buildProfiles = {};
  final List<String> _repoOptions = [
    'ddertmo/opencode-console',
    'ddertmo/sonora',
    'ddertmo/oc-console-android',
  ];
  bool _reposLoading = false;
  String? _repoError;

  // History deletion is local-only: hidden IDs never show again on this phone.
  final Set<int> _hiddenIds = {};

  // Chat channels removed on this phone only. The GitHub issue is never
  // closed or deleted; the channel just disappears from this app's lists and
  // stays gone after a refresh or restart.
  final Set<int> _hiddenIssueNumbers = {};

  // Bulk select/delete of CHAT/TASKS activity cards. Deleting a message
  // permanently deletes its GitHub comment too (except running tasks).
  bool _selectionMode = false;
  // Opt-in: skip the confirmation for run bulk-deletes once the user has
  // ticked "Never show again" on the permanent-delete dialog.
  bool _skipBulkDeleteConfirm = false;
  final Set<String> _selectedReplyKeys = {};
  // One stable GlobalKey per card, used to hit-test which card the finger
  // crossed while holding+dragging after a long-press.
  final Map<String, GlobalKey> _replyItemKeys = {};

  // Bulk select/delete of WORKFLOW RUN cards shares the same selection mode
  // as chat/tasks, but keeps its own keys and hit-test map. Runs removed this
  // way are permanently deleted from GitHub; only failed runs keep their
  // selection so they stay visible and can be retried.
  final Set<String> _selectedRunKeys = {};
  final Map<String, GlobalKey> _runItemKeys = {};
  // Cached jobs/steps per run so tapping a run shows its working flow at once
  // (stale-while-revalidate). Timestamps throttle background prefetch.
  final Map<String, List<RunJobInfo>> _runJobsCache = {};
  final Map<String, DateTime> _runJobsFetchedAt = {};

  // Bot chat replies start collapsed to a short preview (session only).
  final Set<String> _expandedReplyKeys = {};

  // Auto-merge / build tracking, keyed by pull-request URL.
  final Set<String> _mergedPrs = {};
  final Map<String, String> _mergeTimes = {};
  final Map<String, String> _mergeErrors = {};
  final Set<String> _mergingPrs = {};
  final Map<String, _BuildInfo> _buildByPr = {};
  bool _pollingBuilds = false;

  // In-app updater.
  Map<String, dynamic>? _updateInfo;
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  bool _updateDismissed = false;
  double _updateProgress = 0;
  String? _updateError;
  // Verified APK kept on disk so a second Download tap reuses it instead of
  // fetching again.
  String? _downloadedApkPath;
  int? _downloadedApkVersionCode;

  // Full-screen update page (no dialogs/popups).
  bool _updateAvailable = false;
  String _installedVersionName = '';
  int _installedVersionCode = 0;
  int? _lastAutoShownUpdateCode;
  bool _updateReadyToInstall = false;
  bool _updatePageOpen = false;
  StateSetter? _updatePageSetState;

  // Project-type presets + fetched dropdown options (Menu tab).
  String _projectType = 'android';
  final List<String> _workflowOptions = [
    'build-apk.yml',
    'build-web.yml',
    'build-desktop.yml',
    'ci.yml',
  ];
  final List<String> _tagOptions = [
    'apk-latest',
    'desktop-latest',
    'web-latest',
    'release-latest',
  ];
  List<String> _assetOptions = [''];
  final List<({int number, String title})> _issueOptions = [
    (number: 1, title: 'Console'),
  ];
  bool _buildOptionsLoading = false;
  bool _installingWorkflow = false;
  DateTime? _lastSync;
  String _taskMode = 'task'; // 'task' (execute) or 'chat' (assistant Q&A)
  String _statusFilter = 'all'; // all | chat | task | runs | failed
  // CHATS chip filtering of WORKFLOW RUNS. null = all chats. Kept separate
  // from _issueNumber so filtering never disturbs the reply thread.
  int? _runChatFilter;

  // Inbox sorting. 'new' pins the current chat + unread items to the top;
  // 'all' is plain newest-first. The seen watermark is snapshotted on each
  // Inbox visit so "New" badges stay stable while you look and clear on
  // re-entry. Background polling never touches either value.
  String _inboxSort = 'new';
  DateTime? _persistedSeenAt;
  DateTime? _sessionSeenAt;
  final ScrollController _inboxScrollController = ScrollController();

  String _accessToken = '';
  String? _refreshToken;
  DateTime? _accessExpiresAt;
  String? _login;
  String? _avatarUrl;
  Future<bool>? _refreshInFlight;

  bool get _connected => _accessToken.isNotEmpty;

  String get _slug => '${_owner.text.trim()}/${_repo.text.trim()}';
  String get _buildSlug =>
      '${_buildOwner.text.trim()}/${_buildRepo.text.trim()}';
  int get _issueNumber => int.tryParse(_issue.text.trim()) ?? 1;

  /// Channels offered everywhere in the UI. A hidden current channel is never
  /// re-inserted by the fallback, so a removed channel cannot come back.
  List<({int number, String title})> get _chatChannelOptions {
    final visible = visibleChatChannels(_issueOptions, _hiddenIssueNumbers);
    if (visible.any((o) => o.number == _issueNumber) ||
        _hiddenIssueNumbers.contains(_issueNumber)) {
      return visible;
    }
    return [(number: _issueNumber, title: 'Console'), ...visible];
  }

  /// True while the assistant owes us a reply (fast polling window). A stale
  /// ack with no result past [workingAckTimeout] no longer keeps this alive.
  bool get _awaitingReply =>
      _busy ||
      isLatestReplyWorking(
        _replies.map(
          (r) => (body: r.body, isMine: r.isMine, created: r.created),
        ),
        now: DateTime.now(),
      );

  Future<void> _persistHiddenIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        'hidden_comment_ids',
        _hiddenIds.map((e) => e.toString()).toList(),
      );
    } catch (_) {
      // Hidden state stays in memory for this session if disk fails.
    }
  }

  Future<void> _persistHiddenIssueNumbers() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        'hidden_issue_numbers',
        _hiddenIssueNumbers.map((e) => e.toString()).toList(),
      );
    } catch (_) {}
  }

  Future<void> _persistDownloadedUpdate(String path, int code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('update_apk_path', path);
      await prefs.setInt('update_apk_version_code', code);
    } catch (_) {
      // Reuse is an optimisation; losing it only means a fresh download.
    }
  }

  /// Remembers the version whose update page was already auto-opened so a
  /// silent launch check never interrupts the user with the same version again.
  Future<void> _persistLastAutoShownUpdateCode(int code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('update_last_auto_shown_code', code);
    } catch (_) {}
  }

  Future<void> _clearDownloadedUpdate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('update_apk_path');
      await prefs.remove('update_apk_version_code');
    } catch (_) {}
    _downloadedApkPath = null;
    _downloadedApkVersionCode = null;
  }

  /// Persisted only when the user confirms the run-delete dialog with the
  /// "Never show again" box ticked; cancel/dismiss never writes this flag.
  Future<void> _persistSkipBulkDeleteConfirm() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('skip_bulk_delete_confirm', true);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _manualToken.dispose();
    _owner.dispose();
    _repo.dispose();
    _issue.dispose();
    _task.dispose();
    _inboxReply.dispose();
    _commandController.dispose();
    _workflowController.dispose();
    _tagController.dispose();
    _assetController.dispose();
    _buildOwner.dispose();
    _buildRepo.dispose();
    _inboxScrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _owner.text = prefs.getString('owner') ?? 'ddertmo';
    _repo.text = prefs.getString('repo') ?? 'opencode-console';
    _issue.text = prefs.getString('issue') ?? '1';
    _commandController.text = prefs.getString('command_prefix') ?? '/oc';
    _commandPrefix = _commandController.text.trim().isEmpty
        ? '/oc'
        : _commandController.text.trim();
    _workflowController.text =
        prefs.getString('build_workflow') ?? 'build-apk.yml';
    _buildWorkflow = _workflowController.text.trim();
    _tagController.text = prefs.getString('release_tag') ?? 'apk-latest';
    _releaseTag = _tagController.text.trim();
    _assetController.text = prefs.getString('apk_asset') ?? 'Sonora-latest.apk';
    _apkAsset = _assetController.text.trim();
    try {
      final profilesRaw = prefs.getString('build_profiles_v1');
      if (profilesRaw != null) {
        _buildProfiles.addAll(parseBuildProfiles(jsonDecode(profilesRaw)));
      }
    } catch (_) {
      // Corrupt profile storage: defaults + GitHub auto-correct rebuild it.
    }
    _buildOwner.text = prefs.getString('build_owner') ?? 'ddertmo';
    _buildRepo.text = prefs.getString('build_repo') ?? 'sonora';
    _autoMerge = prefs.getBool('auto_merge') ?? true;
    _skipBulkDeleteConfirm = prefs.getBool('skip_bulk_delete_confirm') ?? false;
    _inboxSort = prefs.getString('inbox_sort') ?? 'new';
    final inboxSeenText = prefs.getString('inbox_seen_at');
    _persistedSeenAt = inboxSeenText == null
        ? null
        : DateTime.tryParse(inboxSeenText);
    _projectType = prefs.getString('project_type') ?? 'android';
    _taskMode = prefs.getString('task_mode') ?? 'task';
    _remoteUrl = prefs.getString('remote_url') ?? '';
    _remoteToken = prefs.getString('remote_token') ?? '';
    if (_taskMode != 'task' && _taskMode != 'chat') _taskMode = 'task';
    _downloadedApkPath = prefs.getString('update_apk_path');
    _downloadedApkVersionCode = prefs.getInt('update_apk_version_code');
    _lastAutoShownUpdateCode = prefs.getInt('update_last_auto_shown_code');
    _hiddenIds.addAll(
      (prefs.getStringList('hidden_comment_ids') ?? [])
          .map(int.tryParse)
          .whereType<int>(),
    );
    _hiddenIssueNumbers.addAll(
      (prefs.getStringList('hidden_issue_numbers') ?? [])
          .map(int.tryParse)
          .whereType<int>(),
    );
    _mergedPrs.addAll(prefs.getStringList('merged_prs') ?? []);
    _deletedRunKeys.addAll(prefs.getStringList('deleted_run_keys') ?? const []);
    for (final raw in prefs.getStringList('bookmarked_runs') ?? const []) {
      try {
        final run = workflowRunFromBookmarkJson(jsonDecode(raw));
        if (run != null) _bookmarkedRuns[run.key] = run;
      } catch (_) {}
    }
    final mergeTimesText = prefs.getString('merge_times');
    if (mergeTimesText != null) {
      try {
        final decoded = jsonDecode(mergeTimesText) as Map;
        _mergeTimes.addAll(
          decoded.map((k, v) => MapEntry(k.toString(), v.toString())),
        );
      } catch (_) {}
    }
    final slug = '${_owner.text.trim()}/${_repo.text.trim()}';
    if (!_repoOptions.contains(slug)) _repoOptions.insert(0, slug);
    if (!_repoOptions.contains(_buildSlug)) {
      _repoOptions.insert(0, _buildSlug);
    }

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
    _accessExpiresAt = expiryText == null
        ? null
        : DateTime.tryParse(expiryText);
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
      _loadRepoOptions();
    }
    unawaited(_checkForUpdate());
    if ((prefs.getBool('tutorial_seen') ?? false) == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showTutorial());
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('owner', _owner.text.trim());
    await prefs.setString('repo', _repo.text.trim());
    await prefs.setString('issue', _issue.text.trim());

    var prefix = _commandController.text.trim().split(RegExp(r'\s+')).first;
    if (prefix.isEmpty) prefix = '/oc';
    if (!prefix.startsWith('/')) prefix = '/$prefix';
    _commandController.text = prefix;
    _commandPrefix = prefix;
    await prefs.setString('command_prefix', prefix);

    _buildWorkflow = _workflowController.text.trim();
    await prefs.setString('build_workflow', _buildWorkflow);
    _releaseTag = _tagController.text.trim();
    await prefs.setString('release_tag', _releaseTag);
    _apkAsset = _assetController.text.trim();
    await prefs.setString('apk_asset', _apkAsset);
    // Centralized per-app profile: remember these exact settings under
    // the current build repo so switching apps restores them verbatim.
    if (_buildSlug.isNotEmpty && _buildSlug != '/') {
      _buildProfiles[_buildSlug] = BuildTrackingProfile(
        workflowFile: _buildWorkflow,
        releaseTag: _releaseTag,
        apkFile: _apkAsset,
      );
      await prefs.setString(
        'build_profiles_v1',
        jsonEncode({
          for (final entry in _buildProfiles.entries)
            entry.key: entry.value.toJson(),
        }),
      );
    }
    await prefs.setString('build_owner', _buildOwner.text.trim());
    await prefs.setString('build_repo', _buildRepo.text.trim());
    await prefs.setBool('auto_merge', _autoMerge);
    await prefs.setString('project_type', _projectType);
    await prefs.setString('task_mode', _taskMode);
    await prefs.setString('remote_url', _remoteUrl);
    await prefs.setString('remote_token', _remoteToken);
  }

  /// Applies [profile] to the build-tracking controllers and cached values.
  void _applyBuildProfile(BuildTrackingProfile profile) {
    _workflowController.text = profile.workflowFile;
    _buildWorkflow = profile.workflowFile;
    _tagController.text = profile.releaseTag;
    _releaseTag = profile.releaseTag;
    _assetController.text = profile.apkFile;
    _apkAsset = profile.apkFile;
  }

  /// Switches the build repository to [slug] as one centralized step:
  /// remember the outgoing app's profile, apply the incoming app's own
  /// saved profile (or its defaults), persist, then let [_loadBuildOptions]
  /// verify workflow/tag/APK against that repo's real GitHub data and
  /// auto-correct anything stale. Used by every build-repo picker (Menu,
  /// Task "Builds in", and task-text auto-detection) so they cannot drift.
  Future<void> _switchBuildRepo(String slug) async {
    final parts = slug.split('/');
    if (parts.length != 2 || slug == _buildSlug) return;
    // Outgoing profile first, while the controllers still describe it.
    if (_buildSlug.isNotEmpty && _buildSlug != '/') {
      _buildProfiles[_buildSlug] = BuildTrackingProfile(
        workflowFile: _workflowController.text.trim(),
        releaseTag: _tagController.text.trim(),
        apkFile: _assetController.text.trim(),
      );
    }
    _buildOwner.text = parts[0];
    _buildRepo.text = parts[1];
    _applyBuildProfile(
      _buildProfiles[_buildSlug] ?? defaultBuildProfileForRepo(_buildSlug),
    );
    await _save();
    if (!mounted) return;
    setState(() {});
    unawaited(_loadBuildOptions());
  }

  /// Self-rescheduling poll: 5s while a reply is pending (live preview feels
  /// current), 20s otherwise. Workflow runs are refreshed every 4th tick to
  /// avoid hammering several repos. [_refreshReplies]/[_refreshRuns] already
  /// have in-flight guards, so a slow poll can never stack requests.
  void _startPolling() {
    _timer?.cancel();
    _timer = Timer(_pollDelay, _onPollTick);
  }

  Duration get _pollDelay => Duration(seconds: _awaitingReply ? 5 : 20);

  int _pollTick = 0;

  void _onPollTick() {
    if (!mounted) return;
    unawaited(_refreshReplies());
    _pollTick++;
    if (_pollTick % 4 == 0) unawaited(_refreshRuns());
    _timer = Timer(_pollDelay, _onPollTick);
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
      _accessExpiresAt = DateTime.now().add(Duration(seconds: expiresIn));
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
      _runs.clear();
    });
  }

  /// Refreshes an expiring GitHub App token before it expires.
  /// Returns false only when a needed refresh was attempted and failed.
  Future<bool> _ensureFreshToken({bool force = false}) async {
    if (!_connected) return false;
    final refresh = _refreshToken;
    if (refresh == null || refresh.isEmpty || _githubClientId.trim().isEmpty) {
      // Token sign-in (and legacy tokens without a client ID): the token
      // is used as-is; only legacy expiring tokens need a refresh attempt.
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
        clientId: _githubClientId,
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
          'GitHub rejected this connection. Please paste your token again.',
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
          'Your GitHub session expired. Please paste your token again.',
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
      res = await http.post(uri, headers: _headers(json: true), body: body);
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

  Future<http.Response> _authedPatch(Uri uri, String body) async {
    await _ensureFreshToken();
    var res = await http.patch(uri, headers: _headers(json: true), body: body);
    if (res.statusCode == 401 &&
        (_refreshToken?.isNotEmpty ?? false) &&
        await _ensureFreshToken(force: true)) {
      res = await http.patch(uri, headers: _headers(json: true), body: body);
    }
    return res;
  }

  /// DELETE with the same token-refresh-on-401 pattern as the other verbs.
  Future<http.Response> _authedDelete(Uri uri) async {
    await _ensureFreshToken();
    var res = await http.delete(uri, headers: _headers());
    if (res.statusCode == 401 &&
        (_refreshToken?.isNotEmpty ?? false) &&
        await _ensureFreshToken(force: true)) {
      res = await http.delete(uri, headers: _headers());
    }
    return res;
  }

  Future<void> _disconnect() async {
    _timer?.cancel();
    await _clearConnection();
    _manualToken.clear();
    if (!mounted) return;
    setState(() {});
    _setStatus('Disconnected. Your GitHub token was removed from this phone.');
  }

  /// Token-only sign-in: paste a token, the app validates it, loads your
  /// username/avatar, saves it securely, and starts watching for replies.
  Future<void> _useManualToken() async {
    final token = _manualToken.text.trim();
    if (token.isEmpty) {
      _setStatus('Paste your token first.', error: true);
      return;
    }
    if (_connecting) return;
    setState(() => _connecting = true);
    _setStatus('Connecting...');
    try {
      await _storeAccessToken(token, resetRefresh: true);
      if (mounted) setState(() {});
      final ok = await _fetchAndStoreUser();
      if (!mounted || !_connected) return;
      _manualToken.clear();
      _setStatus(
        _login != null
            ? 'Connected as @$_login. You can send tasks now.'
            : 'Connected. You can send tasks now.',
      );
      if (ok) {
        _startPolling();
        await _refreshReplies();
        _loadRepoOptions();
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  /// Approve-by-code sign-in (GitHub device flow): shows a one-time code,
  /// opens GitHub's device page, polls until the user taps Authorize, then
  /// saves the resulting token (+ refresh token) exactly like token paste.
  Future<void> _connectWithGithubDevice() async {
    if (_deviceConnecting || _connecting) return;
    if (_githubClientId.trim().isEmpty) {
      _setStatus('Use token sign-in below.', error: true);
      return;
    }
    setState(() {
      _deviceConnecting = true;
      _deviceCancelled = false;
      _deviceUserCode = null;
      _deviceVerificationUri = null;
    });
    _setStatus('Opening GitHub approval…');
    try {
      // No `scope` param: this is a GitHub App client ID, so the token's
      // permissions come from the app's configured permissions.
      final auth = await requestDeviceAuthorization(clientId: _githubClientId);
      if (!mounted) return;
      setState(() {
        _deviceUserCode = auth.userCode;
        _deviceVerificationUri = auth.verificationUri;
      });
      await _open(auth.verificationUri);
      if (!mounted) return;
      _setStatus(
        'Enter code ${auth.userCode} on the GitHub page, then tap Authorize.',
      );
      final result = await pollDeviceToken(
        clientId: _githubClientId,
        authorization: auth,
        isCancelled: () => _deviceCancelled || !mounted,
      );
      await _storeAccessToken(
        result.accessToken,
        refreshToken: result.refreshToken,
        expiresIn: result.expiresIn,
      );
      if (mounted) setState(() {});
      final ok = await _fetchAndStoreUser();
      if (!mounted || !_connected) return;
      _setStatus(
        _login != null
            ? 'Connected as @$_login. You can send tasks now.'
            : 'Connected. You can send tasks now.',
      );
      if (ok) {
        _startPolling();
        await _refreshReplies();
        _loadRepoOptions();
      }
    } on DeviceFlowCancelled {
      _setStatus('GitHub approval cancelled.');
    } on DeviceFlowException catch (e) {
      _setStatus(e.message, error: true);
    } catch (e) {
      if (mounted) _setStatus('GitHub approval failed: $e', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _deviceConnecting = false;
          _deviceUserCode = null;
          _deviceVerificationUri = null;
        });
      }
    }
  }

  Future<void> _loadInstalledVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _installedVersionName = info.version;
      _installedVersionCode = int.tryParse(info.buildNumber) ?? 0;
    } catch (_) {
      _installedVersionName = '';
      _installedVersionCode = 0;
    }
  }

  Future<void> _checkForUpdate({bool manual = false}) async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final res = await http
          .get(Uri.parse(_updateCheckUrl))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        AppLog.add('checkForUpdate failed: HTTP ${res.statusCode}');
        if (manual) {
          _setStatus(
            'Could not check for updates (${res.statusCode}).',
            error: true,
          );
          _showMessage(
            'Could not check for updates (${res.statusCode}).',
            error: true,
          );
        }
        return;
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final remoteCode = int.tryParse('${data['version_code'] ?? ''}') ?? 0;
      await _loadInstalledVersion();
      if (!mounted) return;
      final available = remoteCode > 0 && remoteCode > _installedVersionCode;
      setState(() {
        _updateInfo = data;
        _updateAvailable = available;
        // A fresh check always re-shows the banner (e.g. on the Inbox), even
        // if it was dismissed earlier in this session.
        if (available) _updateDismissed = false;
      });
      if (!available) {
        if (manual) unawaited(_openUpdatePage());
        return;
      }
      final autoShow = shouldAutoShowUpdatePage(
        remoteCode: remoteCode,
        currentCode: _installedVersionCode,
        lastAutoShownCode: _lastAutoShownUpdateCode,
      );
      if (manual || autoShow) {
        unawaited(_openUpdatePage());
      }
    } catch (e, stack) {
      AppLog.logError('checkForUpdate', e, stack);
      if (manual) {
        _setStatus('Could not check for updates: $e', error: true);
        _showMessage('Could not check for updates: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// Returns the saved APK only when it still verifies for this exact remote
  /// version. A stale/corrupt file is deleted so the download path is clean.
  Future<File?> _verifiedDownloadedUpdateFile(Map<String, dynamic> info) async {
    final remoteCode = int.tryParse('${info['version_code'] ?? ''}') ?? 0;
    final path = _downloadedApkPath ??
        '${(await getTemporaryDirectory()).path}/OC-Console-update.apk';
    final file = File(path);
    var exists = false;
    try {
      exists = await file.exists();
    } catch (_) {}
    if (!exists) return null;

    var actualSize = 0;
    try {
      actualSize = file.lengthSync();
    } catch (_) {}
    final expectedSize = int.tryParse('${info['size'] ?? ''}') ?? 0;
    final expectedSha = (info['sha256'] ?? '').toString().toLowerCase();
    var shaMatches = false;
    if (expectedSha.isNotEmpty) {
      try {
        final digest = await crypto.sha256.bind(file.openRead()).first;
        shaMatches = digest.toString() == expectedSha;
      } catch (_) {}
    }

    if (shouldReuseDownloadedApk(
      savedVersionCode: _downloadedApkVersionCode,
      remoteVersionCode: remoteCode,
      fileExists: exists,
      actualSize: actualSize,
      expectedSize: expectedSize,
      shaMatches: shaMatches,
    )) {
      return file;
    }

    // Persisted for this version but no longer valid: clear it so a fresh
    // download runs instead of leaving the user stuck on a broken file.
    if (_downloadedApkVersionCode == remoteCode && remoteCode > 0) {
      try {
        await file.delete();
      } catch (_) {}
      await _clearDownloadedUpdate();
    }
    return null;
  }

  /// Downloads+verifies the update, then marks it ready to install on the
  /// update page. Opening the system installer is a separate, explicit tap
  /// (see [_tryOpenInstaller]).
  Future<void> _downloadAndInstallUpdate() async {
    final info = _updateInfo;
    if (_downloadingUpdate || info == null) return;

    // A verified file for this version already exists — skip the network.
    final reused = await _verifiedDownloadedUpdateFile(info);
    if (reused != null) {
      _setUpdateState(() {
        _updateReadyToInstall = true;
        _updateError = null;
      });
      return;
    }

    _setUpdateState(() {
      _downloadingUpdate = true;
      _updateProgress = 0;
      _updateError = null;
    });
    http.Client? client;
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/OC-Console-update.apk');
      client = http.Client();
      final request = http.Request('GET', Uri.parse(_updateApkUrl));
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw Exception('download failed (${response.statusCode})');
      }
      final total =
          response.contentLength != null && response.contentLength! > 0
          ? response.contentLength!
          : 1;
      var received = 0;
      var lastPercent = -1;
      final sink = file.openWrite();
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        final percent = (received * 100 ~/ total).clamp(0, 100);
        if (percent != lastPercent && mounted) {
          lastPercent = percent;
          _setUpdateState(() => _updateProgress = percent / 100);
        }
      }
      await sink.close();

      final expectedSize = int.tryParse('${info['size'] ?? ''}') ?? 0;
      if (expectedSize > 0 && file.lengthSync() != expectedSize) {
        await file.delete();
        throw Exception('downloaded file failed size verification');
      }
      final expected = (info['sha256'] ?? '').toString().toLowerCase();
      if (expected.isNotEmpty) {
        final digest = await crypto.sha256.bind(file.openRead()).first;
        if (digest.toString() != expected) {
          await file.delete();
          throw Exception('downloaded file failed verification');
        }
      }

      final code = int.tryParse('${info['version_code'] ?? ''}') ?? 0;
      await _persistDownloadedUpdate(file.path, code);
      _downloadedApkPath = file.path;
      _downloadedApkVersionCode = code;
      if (mounted) {
        _setUpdateState(() {
          _updateReadyToInstall = true;
          _updateError = null;
        });
      }
    } catch (e, stack) {
      AppLog.logError('updateDownload', e, stack);
      if (mounted) {
        _setUpdateState(() => _updateError = 'Update failed: $e');
      }
      _showMessage('Update failed: $e', error: true);
    } finally {
      client?.close();
      if (mounted) _setUpdateState(() => _downloadingUpdate = false);
    }
  }

  /// Opens the native installer for the saved APK. Returns null on success,
  /// otherwise a visible error message; the file is never deleted here so
  /// Install again keeps working without re-downloading.
  Future<String?> _tryOpenInstaller() async {
    final path = _downloadedApkPath;
    if (path == null || path.isEmpty) {
      const msg = 'No downloaded update found. Tap Download to try again.';
      _setUpdateState(() => _updateError = msg);
      return msg;
    }
    try {
      final ok = await _installerChannel.invokeMethod<bool>('installApk', {
        'path': path,
      });
      if (ok == true) {
        _setStatus('Installer opened. Tap Install to finish updating.');
        _setUpdateState(() => _updateError = null);
        return null;
      }
      throw Exception('installer did not open');
    } catch (e) {
      final msg = 'Could not open the installer: $e\n'
          'Your download is saved — tap Install again.';
      _setUpdateState(() => _updateError = msg);
      return msg;
    }
  }

  /// Rebuilds the update page (when open) as well as this page's own state so
  /// download progress and errors show up live on the dedicated screen.
  void _setUpdateState(void Function() fn) {
    if (mounted) setState(fn);
    if (!_updatePageOpen) return;
    final setter = _updatePageSetState;
    if (setter == null) return;
    // The page may have closed mid-download; a stale setter would throw.
    try {
      setter(() {});
    } catch (_) {}
  }

  /// Opens the dedicated full-screen update page. A saved APK is verified
  /// (size + SHA-256) before it is offered as "Install" — never re-downloaded.
  Future<void> _openUpdatePage() async {
    final info = _updateInfo;
    if (info == null || _updatePageOpen || !mounted) return;
    _updatePageOpen = true;
    if (_updateAvailable) {
      // Persist at open time: even if the app dies mid-page, this code is
      // never auto-shown again.
      final remoteCode = int.tryParse('${info['version_code'] ?? ''}') ?? 0;
      _lastAutoShownUpdateCode = remoteCode;
      unawaited(_persistLastAutoShownUpdateCode(remoteCode));
      final reused = await _verifiedDownloadedUpdateFile(info);
      if (!mounted) {
        _updatePageOpen = false;
        return;
      }
      _updateReadyToInstall = reused != null;
      _updateError = null;
    } else {
      _updateReadyToInstall = false;
    }
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => StatefulBuilder(
            builder: (ctx, setPageState) {
              _updatePageSetState = setPageState;
              return _buildUpdatePage(ctx);
            },
          ),
        ),
      );
    } finally {
      _updatePageOpen = false;
      _updatePageSetState = null;
    }
  }

  Widget _buildUpdatePage(BuildContext ctx) {
    final info = _updateInfo;
    final version = (info?['version_name'] ?? '').toString();
    final released = info == null ? null : formatUpdatePublishedAt(info);
    final changes = info == null ? const <String>[] : updateChangesFromInfo(info);
    final available = _updateAvailable && info != null;
    final latestCode = int.tryParse('${info?['version_code'] ?? ''}') ?? 0;
    final sizeLabel = info == null
        ? ''
        : formatUpdateSizeLabel(int.tryParse('${info['size'] ?? ''}') ?? 0);
    final latestBase = version.isEmpty ? 'build $latestCode' : '$version ($latestCode)';
    final latest = sizeLabel.isEmpty ? latestBase : '$latestBase · $sizeLabel';
    final installed = _installedVersionName.isEmpty
        ? 'build $_installedVersionCode'
        : '$_installedVersionName ($_installedVersionCode)';

    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _card,
        foregroundColor: _text,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(ctx).pop(),
        ),
        title: const Text('Update'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: _card,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: _border),
                      ),
                      child: Center(child: _githubMarkImage(size: 48)),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'OC Console',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'OpenCode on your phone',
                      style: TextStyle(color: _muted, fontSize: 14),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      available ? 'Update available' : "You're up to date",
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  children: [
                    _updateInfoRow('Installed version', installed),
                    const SizedBox(height: 12),
                    _updateInfoRow('Latest version', latest),
                    const SizedBox(height: 12),
                    _updateInfoRow('Release date', released ?? 'Not available'),
                  ],
                ),
              ),
              if (available) ...[
                const SizedBox(height: 20),
                const Text(
                  "What's changed",
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                if (changes.isEmpty)
                  const Text(
                    '• Bug fixes and improvements.',
                    style: TextStyle(
                      color: _text,
                      fontSize: 13.5,
                      height: 1.5,
                    ),
                  )
                else
                  for (final change in changes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '• $change',
                        style: const TextStyle(
                          color: _text,
                          fontSize: 13.5,
                          height: 1.5,
                        ),
                      ),
                    ),
                if (_updateError != null) ...[
                  const SizedBox(height: 14),
                  SelectableText(
                    _updateError!,
                    style: const TextStyle(color: _red, fontSize: 12.5),
                  ),
                ],
                if (_downloadingUpdate) ...[
                  const SizedBox(height: 20),
                  LinearProgressIndicator(
                    minHeight: 4,
                    value: _updateProgress <= 0 ? null : _updateProgress,
                    color: _accent,
                    backgroundColor: _border,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Downloading update... ${(_updateProgress * 100).round()}%',
                    style: const TextStyle(color: _muted, fontSize: 12.5),
                  ),
                ],
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _downloadingUpdate
                        ? null
                        : () async {
                            if (_updateReadyToInstall) {
                              await _tryOpenInstaller();
                            } else {
                              unawaited(_downloadAndInstallUpdate());
                            }
                          },
                    icon: Icon(
                      _updateReadyToInstall
                          ? Icons.install_mobile
                          : Icons.download,
                      size: 18,
                    ),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    label: Text(
                      _downloadingUpdate
                          ? 'Downloading…'
                          : _updateReadyToInstall
                          ? (_updateError == null ? 'Install' : 'Install again')
                          : 'Download',
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _updateInfoRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 132,
          child: Text(
            label,
            style: const TextStyle(color: _muted, fontSize: 13),
          ),
        ),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 13))),
      ],
    );
  }

  Widget _buildUpdateBanner() {
    final info = _updateInfo;
    if (info == null || !_updateAvailable || _updateDismissed) {
      return const SizedBox.shrink();
    }
    final name = (info['version_name'] ?? '').toString();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _accent.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _accent.withValues(alpha: 0.4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.system_update_alt, color: _accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name.isEmpty
                        ? 'Update available'
                        : 'Update available — v$name',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Later',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _updateDismissed = true),
                  icon: const Icon(Icons.close, size: 18, color: _muted),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'See what changed and install right here. '
              'Your token and history stay.',
              style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () => unawaited(_openUpdatePage()),
              icon: const Icon(Icons.system_update_alt, size: 18),
              label: const Text('View update'),
            ),
          ],
        ),
      ),
    );
  }

  void _setStatus(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusIsError = error;
    });
  }

  /// A floating message that is visible no matter which tab is showing
  /// (the status text itself only renders on some tabs).
  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? _red : null,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  /// Switching context must not carry a red error from another tab/mode into
  /// the new one. Success messages (Sent…, update progress) are kept. Call
  /// from inside the switch's setState.
  void _clearStaleErrorStatus() {
    if (_statusIsError) {
      _status = null;
      _statusIsError = false;
    }
  }

  /// Enters the Inbox. The watermark from the *previous* visit becomes this
  /// visit's snapshot (so badges/order stay put while the user is looking),
  /// then "now" is persisted for the next visit. Background polling while on
  /// another tab never calls this, so it cannot mark items seen prematurely.
  void _snapshotInboxVisit() {
    _sessionSeenAt = _persistedSeenAt;
    _persistedSeenAt = DateTime.now();
    unawaited(_persistInboxSeen());
  }

  void _goToInbox() {
    if (_tab == 1) {
      // Re-tapping the Inbox tab just jumps to the top; don't re-snapshot the
      // watermark, which would clear unread badges mid-visit.
      if (_inboxScrollController.hasClients) {
        _inboxScrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
      return;
    }
    _snapshotInboxVisit();
    setState(() {
      _tab = 1;
      _clearStaleErrorStatus();
    });
  }

  Future<void> _persistInboxSeen() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_persistedSeenAt != null) {
        await prefs.setString(
          'inbox_seen_at',
          _persistedSeenAt!.toIso8601String(),
        );
      }
    } catch (_) {}
  }

  Future<void> _persistInboxSort() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('inbox_sort', _inboxSort);
    } catch (_) {}
  }

  /// Changes the Inbox sort. Tapping "New" also jumps the list back to the
  /// top so the freshly-pinned items are immediately visible; "All" does not.
  void _setInboxSort(String value) {
    setState(() => _inboxSort = value);
    unawaited(_persistInboxSort());
    if (value == 'new' && _inboxScrollController.hasClients) {
      _inboxScrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  /// Small badge shown on items that arrived since the last Inbox visit.
  Widget _newBadge() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: _accent.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(999),
    ),
    child: const Text(
      'New',
      style: TextStyle(
        color: _accent,
        fontSize: 10,
        fontWeight: FontWeight.w800,
      ),
    ),
  );

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) _setStatus('Could not open the link.', error: true);
  }

  String _errorMessage(http.Response res) {
    var message = '';
    try {
      final data = jsonDecode(res.body);
      if (data is Map && data['message'] != null) {
        message = data['message'].toString();
      }
    } catch (_) {}
    if (message.isEmpty) {
      message = res.body.length > 240 ? res.body.substring(0, 240) : res.body;
    }
    return friendlyGitHubMessage(message);
  }

  Future<void> _ensureConsoleRepoAccess({bool quiet = false}) async {
    // The console workflow needs a PAT to push to repos other than Sonora.
    // We store the user's own connected token as an Actions secret in the
    // private console repo (same token, private repo, owner-only).
    if (!_connected) return;
    final keyRes = await _authedGet(
      Uri.parse(
        'https://api.github.com/repos/$_slug/actions/secrets/public-key',
      ),
    );
    if (keyRes.statusCode != 200) {
      throw Exception(
        'Could not read console repo secrets key (${keyRes.statusCode}): ${_errorMessage(keyRes)}',
      );
    }
    final keyData = jsonDecode(keyRes.body) as Map<String, dynamic>;
    final keyId = (keyData['key_id'] ?? '').toString();
    final publicKey = (keyData['key'] ?? '').toString();
    if (keyId.isEmpty || publicKey.isEmpty) {
      throw Exception('Console repo secrets key was missing.');
    }
    final sealed = SealedBox(PublicKey(base64Decode(publicKey)));
    final encrypted = sealed.encrypt(
      Uint8List.fromList(utf8.encode(_accessToken)),
    );
    final putRes = await _authedPut(
      Uri.parse(
        'https://api.github.com/repos/$_slug/actions/secrets/OC_TARGET_REPO_TOKEN',
      ),
      jsonEncode({'encrypted_value': base64Encode(encrypted), 'key_id': keyId}),
    );
    if (putRes.statusCode != 201 && putRes.statusCode != 204) {
      throw Exception(
        'Could not save console secret (${putRes.statusCode}): ${_errorMessage(putRes)}',
      );
    }
    if (!quiet) _setStatus('Bot access saved for $_buildSlug.');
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
    final uri = Uri.parse('https://api.github.com/repos/$_slug/contents/$path');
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

  Future<void> _renameCurrentIssue() async {
    final current = _chatChannelOptions
        .firstWhere(
          (o) => o.number == _issueNumber,
          orElse: () => (number: _issueNumber, title: ''),
        )
        .title;
    final controller = TextEditingController(text: current);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Rename chat channel'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Channel name',
            hintText: 'e.g. Sonora chat',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Save name'),
          ),
        ],
      ),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (confirmed != true || name.isEmpty || !mounted || !_connected) return;
    try {
      final res = await _authedPatch(
        Uri.parse('https://api.github.com/repos/$_slug/issues/$_issueNumber'),
        jsonEncode({'title': name}),
      );
      if (res.statusCode != 200) {
        _setStatus(
          'Could not rename chat (${res.statusCode}): ${_errorMessage(res)}',
          error: true,
        );
        return;
      }
      // Update the dropdown label locally so it shows immediately.
      setState(() {
        for (var i = 0; i < _issueOptions.length; i++) {
          if (_issueOptions[i].number == _issueNumber) {
            _issueOptions[i] = (number: _issueNumber, title: name);
          }
        }
      });
      _setStatus('Chat renamed to "$name".');
    } catch (e) {
      _setStatus('Could not rename chat: $e', error: true);
    }
  }

  /// Hides a chat channel on this phone only after confirmation. The GitHub
  /// issue is never closed or deleted. The list updates immediately and the
  /// choice is persisted so a refresh/restart cannot bring it back.
  Future<void> _deleteChatChannel(int number) async {
    final visible = visibleChatChannels(_issueOptions, _hiddenIssueNumbers);
    if (visible.length <= 1) {
      _setStatus(
        'This is your last chat channel. Start a new chat before removing it.',
        error: true,
      );
      return;
    }
    final option = visible.firstWhere(
      (o) => o.number == number,
      orElse: () => (number: number, title: ''),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: Text('Remove chat #${option.number}?'),
        content: const Text(
          'This only hides the channel in this app on this phone.\n\n'
          'The issue, its tasks, replies and builds on GitHub are NOT deleted '
          'or changed. You can restore hidden channels in Menu.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove here'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final wasCurrent = _issueNumber == number;
    final next = nextChatChannelAfterRemoval(visible, number);
    // Optimistic: hide it right away (and switch away if it was selected),
    // then persist in the background.
    setState(() {
      _hiddenIssueNumbers.add(number);
      _issueOptions.removeWhere((o) => o.number == number);
      if (_runChatFilter == number) _runChatFilter = null;
      if (wasCurrent && next != null) {
        _issue.text = '${next.number}';
        _replies.clear();
      }
      _selectionMode = false;
      _selectedReplyKeys.clear();
      _selectedRunKeys.clear();
    });
    await _persistHiddenIssueNumbers();
    if (wasCurrent) {
      await _save();
      if (mounted) unawaited(_refreshReplies(manual: true));
    }
    if (mounted) {
      _setStatus(
        next == null
            ? 'Chat #$number removed on this phone.'
            : 'Removed. Switched to chat #${next.number}. '
                  'GitHub history is untouched.',
      );
    }
  }

  /// Undo the local hides: hidden activity, channels and hidden chats/tasks.
  /// Runs deleted permanently on GitHub cannot be brought back here.
  Future<void> _restoreHidden() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Restore removed chats & activity?'),
        content: const Text(
          'Shows chats/tasks and channels you removed on this phone again. '
          'Nothing on GitHub is changed by this. Runs deleted permanently '
          'from GitHub cannot be restored — a refresh brings back only runs '
          'that still exist there.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _hiddenIds.clear();
      _hiddenIssueNumbers.clear();
      // Permanently deleted runs are gone on GitHub, so clearing the
      // tombstone cannot resurrect them — the next refresh filters them out.
      _deletedRunKeys.clear();
    });
    await _persistHiddenIds();
    await _persistHiddenIssueNumbers();
    await _saveRunActions();
    if (!mounted) return;
    unawaited(_refreshReplies(manual: true));
    unawaited(_loadBuildOptions());
    _setStatus('Restored. Reloading…');
  }

  Future<void> _startNewChat() async {
    // Pick a channel name first (defaults to the build repo project).
    final defaultName = switch (_buildSlug) {
      'ddertmo/sonora' => 'Sonora chat',
      'ddertmo/oc-console-android' => 'OC Console Android chat',
      _ => 'Chat',
    };
    final nameController = TextEditingController(text: defaultName);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Start a new chat channel?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Pick a name — this becomes the chat title, like a channel. '
              'You can rename it later in Menu → Console issue.',
              style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'Chat name',
                hintText: 'e.g. Sonora chat',
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Old chats stay saved on GitHub. This app will show only the new one.',
              style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('New chat'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !_connected) {
      nameController.dispose();
      return;
    }
    final chatName = nameController.text.trim().isEmpty
        ? defaultName
        : nameController.text.trim();
    nameController.dispose();
    try {
      final res = await _authedPost(
        Uri.parse('https://api.github.com/repos/$_slug/issues'),
        jsonEncode({
          'title': chatName,
          'body':
              'Chat channel started from the OC Console app. '
              'Build repo: $_buildSlug',
        }),
      );
      if (res.statusCode != 201) {
        _setStatus(
          'Could not start a new chat (${res.statusCode}): ${_errorMessage(res)}',
          error: true,
        );
        return;
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final number = (data['number'] as num?)?.toInt();
      if (number == null) {
        _setStatus(
          'Could not start a new chat. Please try again.',
          error: true,
        );
        return;
      }
      _issue.text = '$number';
      await _save();
      if (!mounted) return;
      setState(() {
        // Show the new channel immediately (also if it was hidden before).
        _hiddenIssueNumbers.remove(number);
        if (!_issueOptions.any((o) => o.number == number)) {
          _issueOptions.insert(0, (number: number, title: chatName));
        }
        _replies.clear();
        _snapshotInboxVisit();
        _tab = 1;
      });
      await _persistHiddenIssueNumbers();
      _setStatus('New chat started. Write in the reply box in the Inbox.');
      await _refreshReplies(manual: true);
    } catch (e) {
      _setStatus('Could not start a new chat: $e', error: true);
    }
  }

  /// Picks the Build repo from the task text itself: an explicit
  /// `Build repo: owner/name` wins; otherwise a single known repo slug
  /// mentioned in the text (ambiguous mentions never auto-switch).
  String? _detectBuildRepoFromText(String text) {
    final explicit = detectExplicitBuildRepo(text);
    if (explicit != null) return explicit;
    final lower = text.toLowerCase();
    final found = <String>{};
    for (final option in _repoOptions) {
      if (option.isNotEmpty && lower.contains(option.toLowerCase())) {
        found.add(option);
      }
    }
    return found.length == 1 ? found.first : null;
  }

  /// Sends an assistant-prepared task (from a chat reply's TASK block)
  /// as a real task, reusing the normal send flow (including repo
  /// auto-detection, bot-access setup, and Status refresh).
  Future<void> _sendTaskPrompt(String prompt) async {
    if (!mounted || _busy) return;
    setState(() {
      _task.text = prompt;
      _taskMode = 'task';
    });
    await _save();
    if (!mounted) return;
    await _send();
  }

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    final task = _task.text.trim();

    if (!_connected) {
      _setStatus('Paste your token above to connect.', error: true);
      return;
    }
    if (task.isEmpty) {
      _setStatus('Describe the bug or feature first.', error: true);
      return;
    }

    setState(() {
      _busy = true;
      _status = null;
    });

    try {
      await _save();

      // Auto-switch the Build repo when the task text names one, so the
      // user doesn't have to repeat themselves via the Menu dropdown.
      String? autoBuildRepo;
      if (_taskMode != 'chat') {
        final detected = _detectBuildRepoFromText(task);
        if (detected != null && detected != _buildSlug) {
          await _switchBuildRepo(detected);
          autoBuildRepo = detected;
        }
      }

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

      // For non-Sonora repos the console workflow needs a push token.
      // Automatically save this app's connected token as the console
      // repo secret (one-time, idempotent) so the user doesn't have to.
      String? botAccessWarning;
      if (_taskMode != 'chat' && _buildSlug != 'ddertmo/sonora') {
        _setStatus('Setting up bot access for $_buildSlug...');
        try {
          await _ensureConsoleRepoAccess(quiet: true);
        } catch (e) {
          // Don't block the task: Sonora uses deploy key, and the secret may
          // already be set. The workflow will show a clear error if needed.
          botAccessWarning = 'Bot access not auto-set ($e).';
        }
      }

      _setStatus('Sending task to OpenCode...');
      // Same helper as the preview: what you see is exactly what is sent.
      final body = buildOutgoingComment(
        text: task,
        isChat: _taskMode == 'chat',
        commandPrefix: _commandPrefix,
        buildSlug: _buildSlug,
        projectType: _projectType,
        buildWorkflow: _workflowController.text.trim(),
        releaseTag: _releaseTag,
        apkAsset: _apkAsset,
        imageUrls: imageUrls,
      );

      final res = await _authedPost(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues/$_issueNumber/comments',
        ),
        jsonEncode({'body': body}),
      );

      if (res.statusCode != 201) {
        _setStatus(
          'GitHub rejected the task (${res.statusCode}): ${_errorMessage(res)}',
          error: true,
        );
        return;
      }

      setState(() {
        _task.clear();
        _images.clear();
        _snapshotInboxVisit();
        _tab = 1; // jump to Inbox to watch it progress
      });

      final warnings = <String>[
        if (autoBuildRepo != null)
          'Build repo auto-set to $autoBuildRepo from your message.',
        if (botAccessWarning != null) botAccessWarning,
        if (uploadErrors.isNotEmpty)
          'Screenshots could not be uploaded: ${uploadErrors.first}',
      ];
      _setStatus(
        warnings.isEmpty
            ? 'Sent. The bot will reply “Working on it…” first, then post the result.'
            : 'Sent. The bot will reply “Working on it…” first, then post the result. (${warnings.join(' ')})',
        error: warnings.isNotEmpty,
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
        final isMine = _login != null && user == _login;
        final isBot =
            user.contains('github-actions') || user.contains('opencode');
        if (!isMine && !isBot) continue;
        final commentId = (item['id'] as num?)?.toInt() ?? 0;
        if (_hiddenIds.contains(commentId)) continue;
        final created = DateTime.tryParse((item['created_at'] ?? '').toString())
            ?.toLocal();
        parsed.add(
          _Reply(
            body: (item['body'] ?? '').toString(),
            url: (item['html_url'] ?? '').toString(),
            created: created,
            id: commentId,
            author: user,
            isMine: isMine,
          ),
        );
      }
      parsed.sort(
        (a, b) => (b.created ?? DateTime(2000)).compareTo(
          a.created ?? DateTime(2000),
        ),
      );

      if (!mounted) return;
      setState(() {
        _replies
          ..clear()
          ..addAll(parsed.take(30));
        // Drop selections and card keys for replies that no longer exist.
        final aliveKeys = _replies
            .map((r) => replySelectionKey(r.id, r.url))
            .toSet();
        _selectedReplyKeys.retainWhere(aliveKeys.contains);
        _replyItemKeys.removeWhere((key, _) => !aliveKeys.contains(key));
        _lastSync = DateTime.now();
      });

      // Auto-merge finished pull requests (Menu toggle, on by default),
      // then refresh build progress for anything already merged.
      if (_autoMerge && _connected) {
        for (final reply in parsed) {
          final pr = reply.prUrl;
          if (!reply.isMine &&
              reply.isDone &&
              pr != null &&
              !_mergedPrs.contains(pr) &&
              !_mergingPrs.contains(pr) &&
              !_mergeErrors.containsKey(pr)) {
            _mergePr(pr, automatic: true);
          }
        }
      }
      await _pollBuilds();
      unawaited(_refreshRuns());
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

  /// Manual Inbox refresh: comments + workflow runs together.
  Future<void> _refreshInbox({bool manual = false}) async {
    await _refreshReplies(manual: manual);
    await _refreshRuns();
  }

  Future<List<WorkflowRunInfo>> _fetchRunsFrom(Uri uri, String slug) async {
    try {
      final res = await _authedGet(uri);
      if (res.statusCode != 200) return const [];
      final data = jsonDecode(res.body);
      if (data is! Map) return const [];
      final runs = (data['workflow_runs'] as List?) ?? const [];
      return [
        for (final item in runs)
          if (parseWorkflowRun(item, slug) != null)
            parseWorkflowRun(item, slug)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Loads recent runs for the Inbox: all workflows in the console repo
  /// (OC Chat / OpenCode Console) plus all-workflow runs from the repos mapped
  /// to each CHATS chip, so every chip has runs even when another one is
  /// selected. The currently selected build repo is included too, in case it
  /// is outside those chips. Best-effort: a failed/empty repo is skipped.
  Future<void> _refreshRuns() async {
    if (_refreshingRuns || !_connected) return;
    _refreshingRuns = true;
    try {
      final byKey = <String, WorkflowRunInfo>{};
      final consoleRuns = await _fetchRunsFrom(
        Uri.parse(
          'https://api.github.com/repos/$_slug/actions/runs?per_page=20',
        ),
        _slug,
      );
      for (final run in consoleRuns) {
        byKey['${run.repoSlug}#${run.id}'] = run;
      }
      // Only fetch the few repos a chip can actually filter to (plus the
      // selected build repo). Iterating all of _repoOptions (up to 100 repos)
      // is slow, rate-limit-prone, and delays _runs until every one returns.
      final chatRepos = [
        chatRepoSlug(1, _slug),
        chatRepoSlug(2, _slug),
        chatRepoSlug(3, _slug),
      ].whereType<String>();
      final otherRepos = <String>{_buildSlug, ...chatRepos}..remove(_slug);
      for (final slug in otherRepos) {
        if (slug.isEmpty) continue;
        final runs = await _fetchRunsFrom(
          Uri.parse(
            'https://api.github.com/repos/$slug/actions/runs?per_page=10',
          ),
          slug,
        );
        for (final run in runs) {
          byKey['${run.repoSlug}#${run.id}'] = run;
        }
      }
      final merged = byKey.values.toList()
        ..sort(
          (a, b) => (b.createdAt ?? DateTime(2000)).compareTo(
            a.createdAt ?? DateTime(2000),
          ),
        );
      if (!mounted) return;
      setState(() {
        // Deleted runs never come back, and live data refreshes the
        // bookmark snapshots (status/conclusion can change over time).
        _runs
          ..clear()
          ..addAll(merged.where((r) => !_deletedRunKeys.contains(r.key)));
        // Drop selections and card keys for runs that no longer exist.
        final aliveRunKeys = _runs.map((r) => r.key).toSet();
        _selectedRunKeys.retainWhere(aliveRunKeys.contains);
        _runItemKeys.removeWhere((key, _) => !aliveRunKeys.contains(key));
        _runJobsCache.removeWhere((key, _) => !aliveRunKeys.contains(key));
        _runJobsFetchedAt.removeWhere((key, _) => !aliveRunKeys.contains(key));
        for (final run in merged) {
          if (_bookmarkedRuns.containsKey(run.key)) {
            _bookmarkedRuns[run.key] = run;
          }
        }
      });
      // Prefetch steps for a few running runs: tapping one then shows its
      // steps immediately instead of a blank "Loading steps…" wait. Completed
      // runs are skipped and each run is throttled to one fetch per 15s.
      var prefetched = 0;
      for (final run in _runs) {
        if (prefetched >= 3) break;
        if (!runStepsShouldPoll(run.status)) continue;
        final last = _runJobsFetchedAt[run.key];
        if (last != null &&
            DateTime.now().difference(last) < const Duration(seconds: 15)) {
          continue;
        }
        prefetched++;
        unawaited(
          _fetchRunJobs(run).catchError((Object _) => const <RunJobInfo>[]),
        );
      }
    } catch (e) {
      // Best-effort: the chat/task list above still works without runs.
      AppLog.add('refreshRuns failed: $e');
    } finally {
      _refreshingRuns = false;
    }
  }

  /// Switches the Inbox thread to another chat channel (issue) in-app.
  Future<void> _selectChatIssue(int number) async {
    if (number == _issueNumber) return;
    _issue.text = '$number';
    await _save();
    if (!mounted) return;
    setState(() => _replies.clear());
    await _refreshReplies(manual: true);
  }

  /// Sends the Inbox reply box text through the normal send flow, which
  /// posts the comment to the current chat issue (chat mode = plain
  /// comment, task mode = `/oc …`) and jumps back to the Inbox.
  Future<void> _sendInboxReply() async {
    if (_busy) return;
    if (!_connected) {
      _setStatus('Connect in the Profile tab first.', error: true);
      return;
    }
    final text = _inboxReply.text.trim();
    if (text.isEmpty) {
      _setStatus('Write a reply first.', error: true);
      return;
    }
    _task.text = text;
    _inboxReply.clear();
    await _save();
    if (!mounted) return;
    await _send();
  }

  Future<List<RunJobInfo>> _fetchRunJobs(WorkflowRunInfo run) async {
    _runJobsFetchedAt[run.key] = DateTime.now();
    final res = await _authedGet(
      Uri.parse(
        'https://api.github.com/repos/${run.repoSlug}'
        '/actions/runs/${run.id}/jobs?per_page=100',
      ),
    ).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception(_errorMessage(res));
    }
    final fresh = parseRunJobs(jsonDecode(res.body));
    // Only a successful fetch may touch the cache: a timeout/error or an
    // empty response never erases a previously good list.
    final jobs = mergeRunJobsCache(_runJobsCache[run.key], fresh);
    _runJobsCache[run.key] = jobs;
    return jobs;
  }

  /// Fetches a failed job's plain-text log and extracts the error lines, so
  /// the details sheet can show *why* the run failed (not just "Failed").
  Future<String?> _fetchJobErrorText(
    WorkflowRunInfo run,
    RunJobInfo job,
  ) async {
    final jobId = job.id;
    if (jobId == null) return null;
    try {
      final res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/${run.repoSlug}'
          '/actions/jobs/$jobId/logs',
        ),
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final lines = extractErrorLines(res.body);
      return lines.isEmpty ? null : lines.join('\n');
    } catch (_) {
      return null;
    }
  }

  Widget _buildFailureReason(WorkflowRunInfo run, RunJobInfo job) {
    return FutureBuilder<String?>(
      future: _fetchJobErrorText(run, job),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.only(bottom: 14),
            child: Text(
              'Reading the error from the log…',
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          );
        }
        final text = snapshot.data;
        if (text == null || text.isEmpty) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _red.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _red.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.error_outline, size: 16, color: _red),
                  SizedBox(width: 6),
                  Text(
                    'Why it failed',
                    style: TextStyle(
                      color: _red,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SelectableText(
                text,
                style: const TextStyle(fontSize: 12.5, height: 1.5),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      _fixFailedRun(run, job, text);
                    },
                    icon: const Icon(Icons.handyman_outlined, size: 16),
                    label: const Text('Fix this'),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Copy error',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: text));
                      if (mounted) _showMessage('Error copied.');
                    },
                    icon: const Icon(Icons.copy, size: 18, color: _muted),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// "Fix this" on a failure reason: sends the run context + exact error
  /// lines to the agent as a real task in the current chat, so it can
  /// investigate and fix the cause (auto-merge/PR flow as usual).
  Future<void> _fixFailedRun(
    WorkflowRunInfo run,
    RunJobInfo job,
    String errorText,
  ) async {
    if (!mounted || _busy) return;
    final capped = errorText.length > 1500
        ? errorText.substring(0, 1500)
        : errorText;
    final prompt = StringBuffer()
      ..writeln('Fix this failed workflow run:')
      ..writeln('Repo: ${run.repoSlug}')
      ..writeln(
        'Run: ${run.title.isEmpty ? run.name : run.title} '
        '#${run.id} (${run.url})',
      )
      ..writeln('Failed job: ${job.name}')
      ..writeln('Error:')
      ..writeln(capped)
      ..writeln()
      ..writeln('Find the cause and fix it with the smallest safe change.');
    if (run.repoSlug == _slug) {
      // A console workflow run may just be the messenger for a task on
      // another repo (the real target is in the error/push URL above).
      // Don't blindly target the console repo in that case.
      prompt.writeln(
        'Note: this was a console workflow run. Find the real target repo '
        'from the error above (push URL or the original task\'s Build repo) '
        'and fix that repo — unless the console workflow itself is the bug.',
      );
    } else {
      prompt.writeln('Build repo: ${run.repoSlug}');
    }
    setState(() {
      _task.text = prompt.toString();
      _taskMode = 'task';
    });
    await _save();
    if (!mounted) return;
    await _send();
  }

  Color _statusColor(String status, String? conclusion) {
    if (status != 'completed') return _amber;
    if (conclusion == 'skipped') return _muted;
    return conclusion == 'success' ? _accent : _red;
  }

  IconData _statusIcon(String status, String? conclusion) {
    if (status != 'completed') return Icons.hourglass_top;
    if (conclusion == 'skipped') return Icons.skip_next_outlined;
    return conclusion == 'success'
        ? Icons.check_circle_outline
        : Icons.error_outline;
  }

  /// Status icon that animates (spinning hourglass) while running and is a
  /// plain check/error icon once completed.
  Widget _statusIconWidget(String status, String? conclusion, double size) {
    final color = _statusColor(status, conclusion);
    if (status != 'completed') {
      return _AnimatedHourglass(size: size, color: color);
    }
    return Icon(_statusIcon(status, conclusion), color: color, size: size);
  }

  Future<void> _saveRunActions() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'bookmarked_runs',
      _bookmarkedRuns.values
          .map((r) => jsonEncode(workflowRunToBookmarkJson(r)))
          .toList(),
    );
    await prefs.setStringList('deleted_run_keys', _deletedRunKeys.toList());
  }

  /// Bookmarks (pins) or unbookmarks a run. Bookmarked runs are protected:
  /// they cannot be deleted from the app until unbookmarked.
  Future<void> _toggleRunBookmark(WorkflowRunInfo run) async {
    setState(() {
      if (_bookmarkedRuns.containsKey(run.key)) {
        _bookmarkedRuns.remove(run.key);
      } else {
        // A bookmarked run becomes non-selectable, so forget its selection.
        _bookmarkedRuns[run.key] = run;
        _selectedRunKeys.remove(run.key);
        _runItemKeys.remove(run.key);
      }
    });
    await _saveRunActions();
    _setStatus(
      _bookmarkedRuns.containsKey(run.key)
          ? 'Bookmarked. It stays at the top and cannot be deleted.'
          : 'Bookmark removed.',
    );
  }

  /// Shared network core for permanent run deletion: only the DELETE call,
  /// with no dialog, bookmark guard or local bookkeeping. Both the single
  /// trash button and bulk delete go through this exact same GitHub request.
  Future<http.Response> _deleteRunFromGitHub(WorkflowRunInfo run) =>
      _authedDelete(
        Uri.parse(
          'https://api.github.com/repos/${run.repoSlug}'
          '/actions/runs/${run.id}',
        ),
      );

  /// Permanently deletes one issue comment (a chat/task message) from the
  /// console repo on GitHub itself. 204 = deleted, 404 = already gone.
  Future<http.Response> _deleteCommentFromGitHub(int commentId) =>
      _authedDelete(
        Uri.parse(
          'https://api.github.com/repos/$_slug'
          '/issues/comments/$commentId',
        ),
      );

  /// Whether [reply] belongs to a task that is still running (see
  /// [replyIsRunningAt]) and therefore cannot be deleted anywhere yet.
  bool _replyIsRunning(_Reply reply) {
    final index = _replies.indexOf(reply);
    if (index < 0) return false;
    return replyIsRunningAt(
      _replies
          .map((r) => (body: r.body, isMine: r.isMine, created: r.created))
          .toList(),
      index,
      now: DateTime.now(),
    );
  }

  /// Deletes a workflow run from GitHub itself (not just this phone).
  /// Bookmarked runs are refused. On success (or if GitHub says the run is
  /// already gone) the card is removed here too and stays removed.
  Future<void> _deleteRun(WorkflowRunInfo run) async {
    final blocked = runDeleteBlockReason(run, _bookmarkedRuns.keys);
    if (blocked != null) {
      _setStatus(blocked, error: true);
      _showMessage(blocked, error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Delete this run from GitHub?'),
        content: Text(
          'This permanently deletes run #${run.id} from GitHub '
          '(${run.repoSlug}) — not just from this phone. It cannot be '
          'undone.\n\n'
          'Bookmarked runs are protected and cannot be deleted.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete from GitHub'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await _deleteRunFromGitHub(run);
      if (isRunDeleteSuccess(res.statusCode)) {
        _deletedRunKeys.add(run.key);
        await _saveRunActions();
        if (!mounted) return;
        _runJobsCache.remove(run.key);
        _runJobsFetchedAt.remove(run.key);
        setState(() {
          _runs.removeWhere((r) => r.key == run.key);
          _bookmarkedRuns.remove(run.key);
        });
        final message = res.statusCode == 204
            ? 'Run deleted from GitHub.'
            : 'Run was already gone on GitHub — removed here.';
        _setStatus(message);
        _showMessage(message);
      } else {
        final message =
            'Could not delete the run (${res.statusCode}): '
            '${_errorMessage(res)}';
        _setStatus(message, error: true);
        _showMessage(message, error: true);
      }
    } catch (e) {
      final message = 'Could not delete the run: $e';
      _setStatus(message, error: true);
      _showMessage(message, error: true);
    }
  }

  /// Builds the jobs/steps list shown in a run's detail sheet. Kept separate
  /// so the live-refresh builder in [_showRunDetail] stays small.
  Widget _runStepsContent(WorkflowRunInfo run, List<RunJobInfo> jobs) {
    final counts = runStepCounts(jobs);
    RunJobInfo? failedJob;
    for (final j in jobs) {
      if (j.isFailure) {
        failedJob = j;
        break;
      }
    }
    final failing = failedJob;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (failing != null) _buildFailureReason(run, failing),
        if (counts.total > 0) ...[
          LinearProgressIndicator(
            value: counts.done / counts.total,
            color: _accent,
            backgroundColor: _border,
          ),
          const SizedBox(height: 4),
          Text(
            '${counts.done} of ${counts.total} steps done',
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
          const SizedBox(height: 14),
        ],
        for (final job in jobs) ...[
          Row(
            children: [
              _statusIconWidget(job.status, job.conclusion, 17),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  job.name,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                workflowStateLabel(job.status, job.conclusion),
                style: TextStyle(
                  color: _statusColor(job.status, job.conclusion),
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          for (final step in job.steps)
            Padding(
              padding: const EdgeInsets.only(left: 25, top: 6),
              child: Row(
                children: [
                  _statusIconWidget(step.status, step.conclusion, 14),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      step.name,
                      style: const TextStyle(
                        color: Color(0xFFC9D1D9),
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }

  /// Opens a run's jobs/steps inside the app (replaces the old external
  /// "View run" / "View build" browser links).
  ///
  /// Steps show stale-while-revalidate: anything cached appears on the first
  /// frame, then refreshes while the sheet is open for a running run. A
  /// stalled request can no longer leave the user staring at a spinner.
  Future<void> _showRunDetail(WorkflowRunInfo run) async {
    if (!mounted) return;
    final title = friendlyRunTitle(
      run,
      _replies.map((r) => (body: r.body, isMine: r.isMine)),
    );
    List<RunJobInfo>? lastGoodJobs = _runJobsCache[run.key];
    Future<List<RunJobInfo>> jobsFuture = _fetchRunJobs(run);
    final color = _statusColor(run.status, run.conclusion);
    final shouldPoll = runStepsShouldPoll(run.status);

    Timer? pollTimer;
    bool sheetOpen = true;
    StateSetter? setStepsState;
    BuildContext? sheetCtx;

    void refreshSteps() {
      if (!sheetOpen || !(sheetCtx?.mounted ?? false)) return;
      jobsFuture = _fetchRunJobs(run);
      setStepsState?.call(() {});
    }

    final sheetFuture = showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    _statusIconWidget(run.status, run.conclusion, 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${run.repoSlug} · ${run.branch.isEmpty ? 'run #${run.id}' : 'run #${run.id} · ${run.branch}'} · ${_ago(run.createdAt)}',
                  style: const TextStyle(color: _muted, fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                Text(
                  workflowStateLabel(run.status, run.conclusion),
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (!run.isCompleted) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                    color: _amber,
                    backgroundColor: _border,
                  ),
                ],
                const SizedBox(height: 10),
                StatefulBuilder(
                  builder: (context, setRowState) {
                    final isBookmarked = _bookmarkedRuns.containsKey(run.key);
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (run.url.isNotEmpty)
                          FilledButton.tonalIcon(
                            onPressed: () => _open(run.url),
                            icon: const Icon(Icons.open_in_new, size: 16),
                            label: const Text('Jump to GitHub'),
                          ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await _toggleRunBookmark(run);
                            setRowState(() {});
                          },
                          icon: Icon(
                            isBookmarked
                                ? Icons.bookmark
                                : Icons.bookmark_border,
                            size: 16,
                          ),
                          label: Text(isBookmarked ? 'Bookmarked' : 'Bookmark'),
                        ),
                        if (!isBookmarked)
                          TextButton.icon(
                            onPressed: () {
                              Navigator.of(sheetContext).pop();
                              _deleteRun(run);
                            },
                            style: TextButton.styleFrom(foregroundColor: _red),
                            icon: const Icon(Icons.delete_outline, size: 16),
                            label: const Text('Delete from GitHub'),
                          )
                        else
                          const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.lock_outline, size: 14, color: _muted),
                              SizedBox(width: 4),
                              Text(
                                'Bookmarked — protected from deletion',
                                style: TextStyle(color: _muted, fontSize: 12),
                              ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
                const Divider(height: 24),
                StatefulBuilder(
                  builder: (context, setSteps) {
                    sheetCtx = context;
                    setStepsState = setSteps;
                    return FutureBuilder<List<RunJobInfo>>(
                      future: jobsFuture,
                      initialData: lastGoodJobs,
                      builder: (context, snapshot) {
                        if (snapshot.hasData && snapshot.data!.isNotEmpty) {
                          lastGoodJobs = snapshot.data;
                        }
                        // Data first: cached/stale steps appear immediately,
                        // spinner only when there is nothing to show at all.
                        final jobs = lastGoodJobs ?? const <RunJobInfo>[];
                        if (jobs.isNotEmpty) {
                          return _runStepsContent(run, jobs);
                        }
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _orange,
                                  ),
                                ),
                                SizedBox(width: 10),
                                Text(
                                  'Loading steps…',
                                  style: TextStyle(color: _muted, fontSize: 13),
                                ),
                              ],
                            ),
                          );
                        }
                        if (snapshot.hasError) {
                          final timedOut = snapshot.error is TimeoutException;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                timedOut
                                    ? 'Loading the steps timed out. Check your '
                                          'connection and try again.'
                                    : 'Could not load the steps for this run '
                                          'here.',
                                style: const TextStyle(
                                  color: _red,
                                  fontSize: 13,
                                  height: 1.5,
                                ),
                              ),
                              const SizedBox(height: 8),
                              TextButton.icon(
                                onPressed: refreshSteps,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text('Retry'),
                              ),
                            ],
                          );
                        }
                        return Text(
                          run.isCompleted
                              ? 'No steps are available for this run yet.'
                              : 'Steps will appear here as the run works…',
                          style: const TextStyle(color: _muted, fontSize: 13),
                        );
                      },
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Keep the working flow live while the sheet is open for a running run.
    if (shouldPoll) {
      pollTimer = Timer.periodic(
        const Duration(seconds: 12),
        (_) => refreshSteps(),
      );
    }
    await sheetFuture;
    sheetOpen = false;
    pollTimer?.cancel();
  }

  Future<void> _showRunDetailForUrl(String url) async {
    final parsed = parseWorkflowRunUrl(url);
    if (parsed == null) {
      _setStatus('Could not read that run link.', error: true);
      return;
    }
    await _showRunDetail(
      WorkflowRunInfo(
        id: parsed.id,
        repoSlug: parsed.slug,
        name: 'Workflow run',
        title: 'Workflow run',
        url: url,
      ),
    );
  }

  /// Opens a pull request's details inside the app (replaces the old
  /// external "View PR" browser link). Merging still works from here.
  Future<void> _showPrDetail(String prUrl) async {
    if (!mounted) return;
    final match = RegExp(r'https://github\.com/([^/]+)/([^/]+)/pull/(\d+)')
        .firstMatch(prUrl);
    if (match == null) {
      _setStatus('Could not read that pull request link.', error: true);
      return;
    }
    final slug = '${match.group(1)}/${match.group(2)}';
    final number = match.group(3);
    Future<Map<String, dynamic>> fetchPr() async {
      final res = await _authedGet(
        Uri.parse('https://api.github.com/repos/$slug/pulls/$number'),
      );
      if (res.statusCode != 200) {
        throw Exception(_errorMessage(res));
      }
      return jsonDecode(res.body) as Map<String, dynamic>;
    }

    final prFuture = fetchPr();
    final alreadyMerged = _mergedPrs.contains(prUrl);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: FutureBuilder<Map<String, dynamic>>(
              future: prFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 10),
                        Text(
                          'Loading pull request…',
                          style: TextStyle(color: _muted, fontSize: 13),
                        ),
                      ],
                    ),
                  );
                }
                if (snapshot.hasError || !snapshot.hasData) {
                  return const Text(
                    'Could not load this pull request here. '
                    'Pull down in the Inbox to try again.',
                    style: TextStyle(color: _red, fontSize: 13, height: 1.5),
                  );
                }
                final pr = snapshot.data!;
                final title = (pr['title'] ?? '').toString();
                final state = (pr['state'] ?? '').toString();
                final merged = alreadyMerged || pr['merged'] == true;
                final body = _cleanBody((pr['body'] ?? '').toString());
                final headRef = ((pr['head'] as Map?)?['ref'] ?? '').toString();
                final baseRef = ((pr['base'] as Map?)?['ref'] ?? '').toString();
                final branchLine = headRef.isEmpty || baseRef.isEmpty
                    ? '$slug #$number'
                    : '$slug #$number · $headRef → $baseRef';
                final canMerge =
                    state == 'open' && !merged && !_mergedPrs.contains(prUrl);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          merged
                              ? Icons.check_circle
                              : (state == 'open'
                                    ? Icons.merge_type
                                    : Icons.info_outline),
                          color: merged ? _accent : _amber,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SelectableText(
                            title.isEmpty ? 'Pull request #$number' : title,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              height: 1.35,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          icon: const Icon(Icons.close, size: 20),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      branchLine,
                      style: const TextStyle(color: _muted, fontSize: 12.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      merged ? 'Merged' : state,
                      style: TextStyle(
                        color: merged ? _accent : _amber,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (body.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      SelectableText(
                        body,
                        style: const TextStyle(
                          color: Color(0xFFC9D1D9),
                          fontSize: 13,
                          height: 1.55,
                        ),
                      ),
                    ],
                    if (canMerge) ...[
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _mergingPrs.contains(prUrl)
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                _mergePr(prUrl);
                              },
                        icon: const Icon(Icons.merge_type, size: 18),
                        label: Text(
                          _mergingPrs.contains(prUrl) ? 'Merging…' : 'Merge PR',
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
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
    final hasWorking =
        isLatestReplyWorking(
          _replies.map(
            (r) => (body: r.body, isMine: r.isMine, created: r.created),
          ),
          now: DateTime.now(),
        ) ||
        _runs.any((r) => r.isRunning || r.isFailure);
    return Scaffold(
      body: SafeArea(
        child: IndexedStack(
          index: _tab,
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
              children: [
                _buildHeader(),
                const SizedBox(height: 18),
                _buildComposer(),
                _buildChatLivePreview(),
                _buildWorkingBanner(),
                _buildUpdateBanner(),
              ],
            ),
            _buildInboxTab(),
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
              children: [
                const Text(
                  'Profile',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 14),
                _buildConnection(),
                const SizedBox(height: 14),
                _buildRemoteCard(),
                const SizedBox(height: 14),
                _buildAppLogCard(),
              ],
            ),
            _buildMenuTab(),
          ],
        ),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Sticky bulk bar: living outside the scrollable Inbox ListView
          // means it is always on screen the moment a row is long-pressed,
          // even mid-list, so "ticked but no Delete" can't happen again.
          if (_tab == 1 && _selectionMode)
            Builder(
              builder: (context) {
                final candidates = _selectionCandidates();
                return _buildSelectionBar(
                  candidates.replyKeys,
                  candidates.runKeys,
                );
              },
            ),
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (index) {
              if (index == 1) {
                _goToInbox();
              } else {
                setState(() {
                  _tab = index;
                  _clearStaleErrorStatus();
                });
              }
            },
            destinations: [
              const NavigationDestination(
                icon: Icon(Icons.edit_note),
                label: 'Task',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: hasWorking,
                  child: const Icon(Icons.inbox_outlined),
                ),
                label: 'Inbox',
              ),
              const NavigationDestination(
                icon: Icon(Icons.person_outline),
                label: 'Profile',
              ),
              const NavigationDestination(
                icon: Icon(Icons.menu),
                label: 'Menu',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWorkingBanner() {
    final working = isLatestReplyWorking(
      _replies.map((r) => (body: r.body, isMine: r.isMine, created: r.created)),
      now: DateTime.now(),
    );
    if (!working) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _goToInbox,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _amber.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _amber.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  color: _amber,
                  strokeWidth: 2.2,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Working on a task — tap to watch progress',
                  style: TextStyle(
                    color: _amber,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(Icons.chevron_right, color: _amber, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  /// Chat-only: shows the exact comment that [buildOutgoingComment] will send,
  /// as the text is typed, so there are no surprises after tapping Send.
  Widget _buildOutgoingPreview({required bool isChat, required String text}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();
    final preview = buildOutgoingComment(
      text: trimmed,
      isChat: isChat,
      commandPrefix: _commandPrefix,
      buildSlug: _buildSlug,
      projectType: _projectType,
      buildWorkflow: _workflowController.text.trim(),
      releaseTag: _releaseTag,
      apkAsset: _apkAsset,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _blue.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _blue.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.visibility_outlined, size: 15, color: _blue),
                SizedBox(width: 6),
                Text(
                  'Preview — exactly what will be sent',
                  style: TextStyle(
                    color: _blue,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 170),
              child: SingleChildScrollView(
                child: SelectableText(
                  preview,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: Color(0xFFC9D1D9),
                  ),
                ),
              ),
            ),
            if (_images.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '+ ${_images.length} screenshot(s) will be uploaded and appended.',
                style: const TextStyle(color: _muted, fontSize: 11.5),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Chat-only live preview of the assistant's response. GitHub posts whole
  /// comments, so this is honest "live": it shows the newest reply, refreshes
  /// every 5s while a reply is pending, and flags the live state. A prepared
  /// task can be previewed here before it is ever sent.
  Widget _buildChatLivePreview() {
    if (_taskMode != 'chat') return const SizedBox.shrink();
    // Replies are sorted newest-first. Pick a real chat reply (or a pending
    // ack) — never the newest bot reply, which may be a failed task result.
    final index = chatPreviewReplyIndex(
      _replies
          .map((r) => (body: r.body, isMine: r.isMine, created: r.created))
          .toList(growable: false),
      awaiting: _awaitingReply,
      now: DateTime.now(),
    );
    if (index < 0) return const SizedBox.shrink();
    final latest = _replies[index];
    final live = _awaitingReply;
    final text = _cleanBody(latest.body);
    final task = latest.taskPrompt;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _blue.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _blue.withValues(alpha: 0.32)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (live)
                  const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _blue,
                    ),
                  )
                else
                  const Icon(Icons.smart_toy_outlined, size: 16, color: _blue),
                const SizedBox(width: 8),
                Text(
                  live
                      ? 'Live — assistant is responding'
                      : 'Latest assistant reply',
                  style: const TextStyle(
                    color: _blue,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  _ago(latest.created),
                  style: const TextStyle(color: _muted, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 170),
              child: SingleChildScrollView(
                child: SelectableText(
                  text.isEmpty
                      ? (live
                            ? 'Waiting for the assistant…'
                            : '(no reply text)')
                      : text,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.55,
                    color: Color(0xFFC9D1D9),
                  ),
                ),
              ),
            ),
            if (task != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => _previewTaskPrompt(task),
                icon: const Icon(Icons.description_outlined, size: 16),
                label: const Text('Preview prepared task'),
              ),
            ],
            if (!latest.isMine && parseRemotePairLink(latest.body) != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _remoteBusy
                        ? null
                        : () => _connectLiveSession(latest.body),
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('Connect live session'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _copyPairLink(latest.body),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy pair link'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Shows exactly what the assistant prepared before sending it. Cancel does
  /// nothing, Edit loads it into the Task box (no send), Send uses the normal
  /// send flow unchanged.
  Future<void> _previewTaskPrompt(String prompt) async {
    if (!mounted) return;
    final repo = detectExplicitBuildRepo(prompt);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0E1319),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.description_outlined, size: 20, color: _accent),
                  const SizedBox(width: 8),
                  const Text(
                    'Prepared task',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'This is the exact task the assistant prepared for your '
                'request. Review it before sending.',
                style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
              ),
              if (repo != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.build_outlined, size: 14, color: _accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Build repo: $repo',
                        style: const TextStyle(
                          color: _accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetContext).size.height * 0.45,
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    prompt,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      color: Color(0xFFC9D1D9),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(sheetContext).pop('cancel'),
                    child: const Text('Cancel'),
                  ),
                  TextButton.icon(
                    onPressed: () => Navigator.of(sheetContext).pop('edit'),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Edit'),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => Navigator.of(sheetContext).pop('send'),
                    icon: const Icon(Icons.send_rounded, size: 16),
                    label: const Text('Send as Task'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'edit') {
      setState(() {
        _task.text = prompt;
        _taskMode = 'task';
        _tab = 0;
      });
      await _save();
      if (mounted) {
        _setStatus('Loaded into the Task box. Review it, then tap Send.');
      }
    } else if (action == 'send') {
      await _sendTaskPrompt(prompt);
    }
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
    final isChat = _taskMode == 'chat';
    final channelOpts = _chatChannelOptions;
    final channelValue = channelOpts.any((o) => o.number == _issueNumber)
        ? _issueNumber
        : (channelOpts.isEmpty ? _issueNumber : channelOpts.first.number);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isChat ? Icons.chat_bubble_outline : Icons.edit_note,
                  size: 20,
                  color: _accent,
                ),
                const SizedBox(width: 8),
                Text(
                  isChat ? 'Chat with assistant' : 'New task',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'task',
                  label: Text('Task'),
                  icon: Icon(Icons.edit_note, size: 16),
                ),
                ButtonSegment(
                  value: 'chat',
                  label: Text('Chat'),
                  icon: Icon(Icons.chat_bubble_outline, size: 16),
                ),
              ],
              selected: {_taskMode},
              showSelectedIcon: false,
              onSelectionChanged: (selection) async {
                setState(() {
                  _taskMode = selection.first;
                  _clearStaleErrorStatus();
                });
                await _save();
                if (mounted) setState(() {});
              },
              style: SegmentedButton.styleFrom(
                textStyle: const TextStyle(fontSize: 12),
              ),
            ),
            const SizedBox(height: 12),
            _menuDropdown(
              label: 'Sends to',
              icon: Icons.send_outlined,
              value: _slug,
              options: _repoOptions,
              enabled: !_busy,
              onChanged: (value) async {
                final parts = value.split('/');
                if (parts.length == 2) {
                  _owner.text = parts[0];
                  _repo.text = parts[1];
                }
                await _save();
                if (!mounted) return;
                setState(() {});
                _setStatus('Repository set to $value');
                await _refreshReplies(manual: true);
                unawaited(_loadBuildOptions());
              },
            ),
            const SizedBox(height: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Chat channel',
                  style: TextStyle(color: _muted, fontSize: 12),
                ),
                DropdownButton<int>(
                  value: channelValue,
                  isExpanded: true,
                  underline: Container(height: 1, color: _border),
                  items: [
                    for (final option in channelOpts)
                      DropdownMenuItem(
                        value: option.number,
                        child: Text(
                          '#${option.number} ${option.title}'.trim(),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (channelOpts.isEmpty)
                      DropdownMenuItem(
                        value: _issueNumber,
                        child: Text('#$_issueNumber'),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) async {
                          if (value == null) return;
                          _issue.text = '$value';
                          await _save();
                          if (!mounted) return;
                          setState(() {});
                          await _refreshReplies(manual: true);
                        },
                ),
              ],
            ),
            if (!isChat) ...[
              const SizedBox(height: 8),
              _menuDropdown(
                label: 'Builds in',
                icon: Icons.build_outlined,
                value: _buildSlug,
                options: _repoOptions,
                enabled: !_busy,
                onChanged: (value) async {
                  await _switchBuildRepo(value);
                  if (!mounted) return;
                  _setStatus('Build repository set to $value');
                },
              ),
            ],
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Icon(Icons.smart_toy_outlined, size: 14, color: _accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      isChat
                          ? 'By: OpenCode assistant (auto-rotates models on limits)'
                          : 'By: OpenCode agent — auto-rotates models if one hits its limit',
                      style: const TextStyle(
                        color: _muted,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _task,
              minLines: 4,
              maxLines: 12,
              textCapitalization: TextCapitalization.sentences,
              // Keep the live "what will be sent" preview in sync per keystroke.
              onChanged: isChat ? (_) => setState(() {}) : null,
              decoration: InputDecoration(
                hintText: isChat
                    ? 'Ask anything… e.g. help me fix the lyrics screen, or explain this screenshot'
                    : 'Describe the bug or feature. Example: the lyrics screen looks broken when there are no lyrics. Show “No lyrics found” instead.',
              ),
            ),
            if (isChat) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final prompt in const [
                    'Help me fix a bug I found',
                    'Explain this screenshot to me',
                    'Help me plan a new feature',
                    'What did my last task do?',
                  ])
                    ActionChip(
                      label: Text(prompt),
                      onPressed: _busy
                          ? null
                          : () => setState(() => _task.text = prompt),
                    ),
                ],
              ),
            ],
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
                  icon: const Icon(
                    Icons.add_photo_alternate_outlined,
                    size: 18,
                  ),
                  label: const Text('Screenshot'),
                ),
                const SizedBox(width: 10),
                Text(
                  '${_images.length}/3 images',
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy ? null : () => _pairVm(fromInbox: false),
                  icon: const Icon(Icons.cloud_outlined, size: 18),
                  label: const Text('Pair VM'),
                ),
                if (isChat) ...[
                  const SizedBox(width: 4),
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            // Sends the /stop chat command: the live
                            // session (60-min idle) ends right away
                            // instead of waiting for the idle wipe.
                            setState(() => _task.text = '/stop');
                            await _send();
                          },
                    icon: const Icon(Icons.stop_circle_outlined, size: 18),
                    label: const Text('Stop session'),
                    style: TextButton.styleFrom(foregroundColor: _red),
                  ),
                ],
              ],
            ),
            if (isChat) _buildOutgoingPreview(isChat: true, text: _task.text),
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
              label: Text(
                _busy
                    ? 'Working...'
                    : (isChat ? 'Send message' : 'Send to OpenCode'),
              ),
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
            child: SelectableText(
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
    textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  );

  /// Redeems a one-time pair link (minted by the chat workflow and
  /// posted in a bot reply, or `opencode pair --remote --yes` on the
  /// VM): GET /auth/connect/<code> returns a session token used as the
  /// API password. Verifies via /api/info and saves URL+token
  /// on-device. Returns true when paired.
  Future<bool> _redeemRemoteLink(String linkText) async {
    final parsed = parseRemotePairLink(linkText);
    if (parsed == null) {
      _showMessage(
        'No pair link found there. Type /pair in chat to get a fresh one.',
        error: true,
      );
      return false;
    }
    setState(() => _remoteBusy = true);
    try {
      final res = await http
          .get(
            Uri.parse('${parsed.baseUrl}/auth/connect/${parsed.code}'),
            headers: {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw Exception(
          'pair link rejected (${res.statusCode}) — it may have expired; '
          'type /pair in chat for a fresh one',
        );
      }
      final body = jsonDecode(res.body);
      final token = body is Map ? (body['token'] ?? '').toString() : '';
      if (token.isEmpty) {
        throw Exception('the VM did not return a pairing token');
      }
      final infoRes = await http
          .get(
            Uri.parse('${parsed.baseUrl}/api/info'),
            headers: {'Authorization': remoteBasicAuthHeader(token)},
          )
          .timeout(const Duration(seconds: 20));
      if (infoRes.statusCode != 200) {
        throw Exception(
          'paired token does not work yet (/api/info ${infoRes.statusCode})',
        );
      }
      final info = jsonDecode(infoRes.body);
      final version = info is Map ? (info['version'] ?? '').toString() : '';
      setState(() {
        _remoteUrl = parsed.baseUrl;
        _remoteToken = token;
        _remoteInfo = version.isEmpty ? '' : 'OpenCode $version';
      });
      await _save();
      _showMessage('Paired with your VM.');
      return true;
    } catch (e) {
      _showMessage('Remote pair failed: $e', error: true);
      return false;
    } finally {
      if (mounted) setState(() => _remoteBusy = false);
    }
  }

  /// Connects to the live workflow session whose one-time pair link was
  /// posted in a chat reply, then opens remote chat. Stopping there
  /// also sends /stop so the workflow wipes tunnel + session.
  Future<void> _connectLiveSession(String sourceText) async {
    if (!await _redeemRemoteLink(sourceText) || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RemoteChatPage(
          url: _remoteUrl,
          token: _remoteToken,
          onStopWipe: _wipeLiveSession,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// Ends the GitHub live chat session (/stop via the normal chat send
  /// path) so the workflow wipes the tunnel and session memory.
  /// Pair VM button (Task + Chat composer and inbox reply box): asks
  /// the workflow for a FRESH GitHub VM session + pair link by sending
  /// /pairvm as a chat message to the current chat. The bot reply
  /// carries the one-time link; Connect live session opens it.
  Future<void> _pairVm({required bool fromInbox}) async {
    if (!mounted || _busy) return;
    if (!_connected) {
      _showMessage('Connect GitHub in Profile first.', error: true);
      return;
    }
    // Remember which pair-link replies already exist so the progress
    // sheet waits for the NEW one from this tap (fresh VM, fresh link).
    final beforeKeys = <String>{
      for (final r in _replies)
        if (!r.isMine && parseRemotePairLink(r.body) != null)
          replySelectionKey(r.id, r.url),
    };
    if (fromInbox) {
      setState(() {
        _taskMode = 'chat';
        _inboxReply.text = '/pairvm';
      });
      await _sendInboxReply();
    } else {
      setState(() {
        _taskMode = 'chat';
        _task.text = '/pairvm';
      });
      await _send();
    }
    if (!mounted) return;
    await _showPairVmProgress(beforeKeys);
  }

  /// Progress sheet for Pair VM: shows the fresh VM starting, polls
  /// the chat for the bot's new pair-link reply, then offers Connect /
  /// Copy right here. Times out after ~3 minutes.
  Future<void> _showPairVmProgress(Set<String> beforeKeys) async {
    if (!mounted) return;
    var foundBody = '';
    var closed = false;
    StateSetter? sheetSet;
    final sheet = showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0E1319),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          sheetSet = setSheet;
          final hasLink = foundBody.isNotEmpty;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.cloud_outlined, size: 20, color: _accent),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Pair VM — fresh GitHub VM',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (hasLink) ...[
                    const Text(
                      'Your fresh VM session is ready. Connect now '
                      '(link works for 5 minutes, one use).',
                      style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _remoteBusy
                          ? null
                          : () {
                              Navigator.of(ctx).pop();
                              _connectLiveSession(foundBody);
                            },
                      style: _greenPillStyle(),
                      icon: const Icon(Icons.link, size: 16),
                      label: const Text('Connect live session'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await _copyPairLink(foundBody);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                      style: _outlinePillStyle(),
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('Copy pair link (for OpenCode app)'),
                    ),
                  ] else ...[
                    const Row(
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: _accent,
                          ),
                        ),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Starting your fresh VM on GitHub…\n'
                            'Waiting for the bot’s pair link (usually 1–2 minutes).',
                            style: TextStyle(color: _muted, fontSize: 13, height: 1.45),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    sheet.then((_) => closed = true);
    for (var i = 0; i < 36 && !closed && foundBody.isEmpty; i++) {
      await Future<void>.delayed(const Duration(seconds: 5));
      if (closed || !mounted) return;
      await _refreshReplies();
      if (closed || !mounted) return;
      final body = newPairLinkReplyBody(
        _replies.map(
          (r) => (
            isMine: r.isMine,
            body: r.body,
            key: replySelectionKey(r.id, r.url),
          ),
        ),
        beforeKeys,
      );
      if (body != null) {
        foundBody = body;
        sheetSet?.call(() {});
      }
    }
    if (!closed && foundBody.isEmpty && mounted) {
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      _showMessage('No pair link yet — tap Pair VM again in a minute.', error: true);
    }
    await sheet;
  }

  /// Copies just the pair link from a bot reply so it can be pasted
  /// into the official OpenCode app's server field (instead of this
  /// app's own remote chat or a browser). One-time, 5-minute link.
  Future<void> _copyPairLink(String sourceText) async {
    final parsed = parseRemotePairLink(sourceText);
    if (parsed == null) return;
    await Clipboard.setData(
      ClipboardData(text: '${parsed.baseUrl}/auth/connect/${parsed.code}'),
    );
    _showMessage('Pair link copied — paste it in your OpenCode app.');
  }

  void _wipeLiveSession() {
    if (!mounted || !_connected || _busy) return;
    setState(() {
      _taskMode = 'chat';
      _task.text = '/stop';
    });
    unawaited(_send());
  }

  Future<void> _unpairRemote() async {
    setState(() {
      _remoteUrl = '';
      _remoteToken = '';
      _remoteInfo = '';
    });
    await _save();
    _showMessage('Unpaired from your VM.');
  }

  /// Profile card for pairing with a remote OpenCode server on the
  /// user's rented VM (`opencode pair --remote --yes` there, paste the
  /// one-time link here). Chat/fix then runs in live sessions on that
  /// VM; prompts and models stay on the VM, never in this app.
  Widget _buildRemoteCard() {
    final paired = _remoteUrl.isNotEmpty && _remoteToken.isNotEmpty;
    final host = paired ? (Uri.tryParse(_remoteUrl)?.host ?? _remoteUrl) : '';
    return Card(
      color: const Color(0xFF090B0E),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.dns_outlined, size: 18, color: _accent),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Remote OpenCode (your VM)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
                _statusPill(paired),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Start a chat in Chat mode — the bot reply includes a '
              'one-time pair link. Tap Connect live session in that '
              'reply to talk live to the agents on the VM session. '
              'Stop, or 60 min idle, wipes the session.',
              style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
            ),
            const SizedBox(height: 12),
            if (paired) ...[
              Text(
                'Paired: $host${_remoteInfo.isEmpty ? '' : ' · $_remoteInfo'}',
                style: const TextStyle(fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => RemoteChatPage(
                              url: _remoteUrl,
                              token: _remoteToken,
                              onStopWipe: _wipeLiveSession,
                            ),
                          ),
                        );
                      },
                      style: _greenPillStyle(),
                      icon: const Icon(Icons.cloud_outlined, size: 16),
                      label: const Text('Open remote chat'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _remoteBusy ? null : _unpairRemote,
                      style: _outlinePillStyle(),
                      icon: const Icon(Icons.link_off, size: 16),
                      label: const Text('Unpair'),
                    ),
                  ),
                ],
              ),
            ] else ...[
              const Text(
                'Not paired yet. Send any Chat message — the bot '
                'reply will carry a 🔗 pair link (valid 5 minutes). '
                'Or tap Pair VM in Task/Chat to get a fresh VM '
                'link directly. Expired? Type /pair in chat.',
                style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
              ),
            ],
          ],
        ),
      ),
    );
  }


  /// In-app log viewer (Profile, under the GitHub connection): shows the
  /// errors captured by AppLog so crashes/failures can be copied and sent
  /// to the agent instead of being lost.
  Widget _buildAppLogCard() {
    final dump = AppLog.dump();
    return Card(
      color: const Color(0xFF090B0E),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.article_outlined, size: 18, color: _accent),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'App log',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Errors saved on this phone. If the app crashes or acts '
              'weird, tap Copy and send this to the agent.',
              style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
            ),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(maxHeight: 240),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _field,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _border),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  dump.isEmpty ? 'No errors logged yet.' : dump,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 11,
                    height: 1.45,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: dump.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(ClipboardData(text: dump));
                            _showMessage('Log copied.');
                          },
                    style: _greenPillStyle(),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy log'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: dump.isEmpty
                        ? null
                        : () async {
                            await AppLog.clear();
                            if (mounted) setState(() {});
                            _showMessage('Log cleared.');
                          },
                    style: _outlinePillStyle(),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Clear'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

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
                            : 'Approve below or paste a token to connect.',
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
              if (_githubClientId.trim().isNotEmpty) ...[
                FilledButton.icon(
                  onPressed: _deviceConnecting || _connecting
                      ? null
                      : _connectWithGithubDevice,
                  style: _greenPillStyle(),
                  icon: _deviceConnecting
                      ? const SizedBox(
                          width: 19,
                          height: 19,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.verified_user_outlined, size: 19),
                  label: Text(
                    _deviceConnecting
                        ? 'Waiting for GitHub approval…'
                        : 'Connect with GitHub (approve code)',
                  ),
                ),
                if (_deviceUserCode != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Enter this code on the GitHub page:',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _muted, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _deviceUserCode!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: _deviceVerificationUri == null
                            ? null
                            : () => _open(_deviceVerificationUri!),
                        icon: const Icon(Icons.open_in_new, size: 16),
                        label: const Text('Reopen GitHub page'),
                      ),
                      TextButton(
                        onPressed: () =>
                            setState(() => _deviceCancelled = true),
                        child: const Text('Cancel'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                const Text(
                  '…or paste a token below.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _muted, fontSize: 12.5),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _manualToken,
                obscureText: !_showManualToken,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onSubmitted: _connecting ? null : (_) => _useManualToken(),
                decoration: InputDecoration(
                  labelText: 'GitHub token',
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
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _connecting ? null : _useManualToken,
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
                    : const Icon(Icons.key_rounded, size: 19),
                label: Text(
                  _connecting ? 'Connecting...' : 'Connect with token',
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => _open(_makeTokenUrl),
                style: _outlinePillStyle(),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Make new token'),
              ),
              const SizedBox(height: 12),
              const Text(
                'Tap “Make new token”, tap “Generate token”, copy it, '
                'paste it above, tap “Connect with token”. Done.',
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
          ],
        ),
      ),
    );
  }

  Future<void> _loadRepoOptions({bool showStatus = false}) async {
    if (!_connected || _reposLoading) return;
    setState(() {
      _reposLoading = true;
      _repoError = null;
    });
    try {
      final res = await _authedGet(
        Uri.parse(
          'https://api.github.com/user/repos?per_page=100&type=owner&sort=updated',
        ),
      );
      if (res.statusCode != 200) {
        if (mounted) {
          setState(
            () => _repoError =
                'Could not load your repositories (${res.statusCode}).',
          );
        }
        if (showStatus) {
          _setStatus(
            'Could not load repositories (${res.statusCode}).',
            error: true,
          );
        }
        return;
      }
      final list = (jsonDecode(res.body) as List).cast<dynamic>();
      final names = <String>[];
      for (final item in list) {
        if (item is! Map) continue;
        final full = (item['full_name'] ?? '').toString();
        if (full.contains('/')) names.add(full);
      }
      if (names.isNotEmpty) {
        if (!names.contains(_slug)) names.insert(0, _slug);
        _repoOptions
          ..clear()
          ..addAll(names);
      }
      if (mounted) setState(() {});
      unawaited(_loadBuildOptions());
    } catch (e) {
      if (mounted) {
        setState(() => _repoError = 'Could not load your repositories.');
      }
      if (showStatus) {
        _setStatus('Could not load repositories: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _reposLoading = false);
    }
  }

  void _applyProjectType(String type) {
    setState(() => _projectType = type);
    switch (type) {
      case 'web':
        _workflowController.text = 'build-web.yml';
        _tagController.text = '';
        _assetController.text = '';
        break;
      case 'desktop':
        _workflowController.text = 'build-desktop.yml';
        _tagController.text = 'desktop-latest';
        _assetController.text = '';
        break;
      case 'other':
        _workflowController.text = 'ci.yml';
        _tagController.text = '';
        _assetController.text = '';
        break;
      default:
        // This app's own centralized defaults (known repos get their real
        // tag/APK name; unknown repos get corrected from GitHub on load).
        final profile = defaultBuildProfileForRepo(_buildSlug);
        _workflowController.text = profile.workflowFile;
        _tagController.text = profile.releaseTag;
        _assetController.text = profile.apkFile;
    }
    _save();
    final template = workflowTemplates[type] ?? androidWorkflowTemplate;
    _setStatus('${template.label} preset applied (${template.fileName}).');
  }

  Future<void> _loadBuildOptions() async {
    if (!_connected || _buildOptionsLoading) return;
    setState(() => _buildOptionsLoading = true);
    try {
      // Installed workflows in the build repo. Track THIS repo's list
      // separately from the cumulative dropdown options: another app's
      // workflow/tag being in the union must not make a wrong value look
      // valid for the current repo.
      final fetchedWorkflows = <String>[];
      var res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/$_buildSlug/actions/workflows?per_page=100',
        ),
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final workflows = (data['workflows'] as List?) ?? const [];
        for (final workflow in workflows) {
          if (workflow is! Map) continue;
          final path = (workflow['path'] ?? '').toString();
          final name = path.split('/').last;
          if (name.isNotEmpty && !fetchedWorkflows.contains(name)) {
            fetchedWorkflows.add(name);
          }
          if (name.isNotEmpty && !_workflowOptions.contains(name)) {
            _workflowOptions.add(name);
          }
        }
      }

      // Release tags in the build repo.
      final fetchedTags = <String>[];
      res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/$_buildSlug/releases?per_page=20',
        ),
      );
      if (res.statusCode == 200) {
        final releases = (jsonDecode(res.body) as List).cast<dynamic>();
        for (final release in releases) {
          if (release is! Map) continue;
          final tag = (release['tag_name'] ?? '').toString();
          if (tag.isNotEmpty && !fetchedTags.contains(tag)) {
            fetchedTags.add(tag);
          }
          if (tag.isNotEmpty && !_tagOptions.contains(tag)) {
            _tagOptions.add(tag);
          }
        }
      }

      // Centralized per-app correction: if the current profile's workflow
      // or tag does not exist in THIS repo (e.g. Sonora still carrying
      // CivilWatch's release-latest), replace it with this repo's real
      // default. The APK file is corrected the same way for the chosen
      // tag in _loadAssetOptions. Saved back into this repo's profile.
      var corrected = false;
      final workflowNow = _workflowController.text.trim();
      if (fetchedWorkflows.isNotEmpty &&
          !fetchedWorkflows.contains(workflowNow)) {
        final pick = pickWorkflowFile(fetchedWorkflows);
        if (pick != null) {
          _workflowController.text = pick;
          _buildWorkflow = pick;
          corrected = true;
        }
      }
      final tagNow = _tagController.text.trim();
      if (fetchedTags.isNotEmpty && !fetchedTags.contains(tagNow)) {
        final pick = pickReleaseTag(fetchedTags);
        if (pick != null) {
          _tagController.text = pick;
          _releaseTag = pick;
          corrected = true;
        }
      }
      if (corrected) await _save();

      // Open issues in the target repo (console issue picker).
      res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/$_slug/issues?state=open&per_page=20',
        ),
      );
      if (res.statusCode == 200) {
        final issues = (jsonDecode(res.body) as List).cast<dynamic>();
        final options = <({int number, String title})>[];
        for (final issue in issues) {
          if (issue is! Map || issue['pull_request'] != null) continue;
          final number = (issue['number'] as num?)?.toInt();
          // Hidden channels must never reappear on a refill.
          if (number == null || _hiddenIssueNumbers.contains(number)) continue;
          options.add((
            number: number,
            title: (issue['title'] ?? '').toString(),
          ));
        }
        // The fallback must not resurrect a hidden current channel either.
        if (!_hiddenIssueNumbers.contains(_issueNumber) &&
            !options.any((o) => o.number == _issueNumber)) {
          options.insert(0, (number: _issueNumber, title: 'Console'));
        }
        if (options.isNotEmpty) {
          _issueOptions
            ..clear()
            ..addAll(options);
        }
        // Startup repair: the saved channel may be one we hid earlier.
        if (_hiddenIssueNumbers.contains(_issueNumber) && options.isNotEmpty) {
          final next = options.first;
          _issue.text = '${next.number}';
          await _save();
          if (mounted) unawaited(_refreshReplies(manual: true));
        }
      }
      if (mounted) setState(() {});
    } catch (_) {
      // Dropdowns keep their preset fallbacks.
    } finally {
      if (mounted) setState(() => _buildOptionsLoading = false);
    }
    unawaited(_loadAssetOptions());
  }

  Future<void> _loadAssetOptions() async {
    final tag = _tagController.text.trim();
    if (!_connected || tag.isEmpty) {
      if (mounted) setState(() => _assetOptions = ['']);
      return;
    }
    try {
      final res = await _authedGet(
        Uri.parse(
          'https://api.github.com/repos/$_buildSlug/releases/tags/${Uri.encodeComponent(tag)}',
        ),
      );
      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final assets = (data['assets'] as List?) ?? const [];
      final names = <String>[''];
      for (final asset in assets) {
        if (asset is! Map) continue;
        final name = (asset['name'] ?? '').toString();
        // Only installable APK files are choices here.
        if (name.toLowerCase().endsWith('.apk') && !names.contains(name)) {
          names.add(name);
        }
      }
      var current = _assetController.text.trim();
      if (names.length > 1 && !names.contains(current)) {
        // Auto-correct to this repo/tag's real APK: covers both the old
        // stuck-on-"(none)" case and a stale file from another app (e.g.
        // OC-Console.apk still selected while Sonora is the build repo).
        // The pick prefers an asset matching this repo's name.
        final pick = pickApkAsset(names, _buildSlug);
        if (pick != null) {
          current = pick;
          _assetController.text = current;
          _apkAsset = current;
          _save();
        }
      }
      if (current.isNotEmpty && !names.contains(current)) {
        names.insert(1, current);
      }
      if (mounted) setState(() => _assetOptions = names);
    } catch (_) {}
  }

  Future<void> _installWorkflowTemplate() async {
    if (_installingWorkflow) return;
    final template = workflowTemplates[_projectType] ?? androidWorkflowTemplate;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: Text('Install ${template.fileName}?'),
        content: Text(
          'This ${template.label} workflow will be created or updated in '
          '$_buildSlug at .github/workflows/${template.fileName}. '
          'It runs on pushes to main after a merge.',
          style: const TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Install workflow'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _installingWorkflow = true);
    try {
      final uri = Uri.parse(
        'https://api.github.com/repos/$_buildSlug/contents/.github/workflows/${template.fileName}',
      );
      String? sha;
      final existing = await _authedGet(uri);
      if (existing.statusCode == 200) {
        try {
          sha = (jsonDecode(existing.body) as Map<String, dynamic>)['sha']
              ?.toString();
        } catch (_) {}
      }
      final res = await _authedPut(
        uri,
        jsonEncode({
          'message':
              'ci: add ${template.fileName} (${template.label} template)',
          'content': base64Encode(utf8.encode(template.content)),
          if (sha != null) 'sha': sha,
        }),
      );
      if (res.statusCode == 200 || res.statusCode == 201) {
        _workflowController.text = template.fileName;
        await _save();
        if (mounted) setState(() {});
        _setStatus('${template.fileName} installed in $_buildSlug.');
      } else {
        _setStatus(
          'Could not install workflow (${res.statusCode}): ${_errorMessage(res)}',
          error: true,
        );
      }
    } catch (e) {
      _setStatus('Could not install workflow: $e', error: true);
    } finally {
      if (mounted) setState(() => _installingWorkflow = false);
    }
  }

  Widget _menuDropdown({
    required String label,
    required String value,
    required List<String> options,
    required void Function(String) onChanged,
    String emptyLabel = '(none)',
    bool enabled = true,
    IconData? icon,
  }) {
    final opts = options.contains(value) ? options : [value, ...options];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: _accent),
              const SizedBox(width: 6),
            ],
            Text(label, style: const TextStyle(color: _muted, fontSize: 12)),
          ],
        ),
        DropdownButton<String>(
          value: opts.contains(value) ? value : opts.first,
          isExpanded: true,
          underline: Container(height: 1, color: _border),
          items: [
            for (final option in opts)
              DropdownMenuItem(
                value: option,
                child: Text(
                  option.isEmpty ? emptyLabel : option,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: enabled
              ? (next) {
                  if (next != null) onChanged(next);
                }
              : null,
        ),
      ],
    );
  }

  Future<void> _showTutorial() async {
    if (!mounted) return;
    const pages = <(IconData, String, String)>[
      (
        Icons.waving_hand_outlined,
        'Welcome to OC Console',
        'Give OpenCode tasks from your phone — bugs, features, screenshots — '
            'and watch the work happen.\n\n'
            'Two repositories matter:\n'
            '• Target = where tasks are sent (your console)\n'
            '• Build = where code, pull requests and builds live (e.g. sonora)',
      ),
      (
        Icons.edit_note,
        '1. Task — send a job',
        'Type ONE bug or feature, attach 1–3 screenshots of that exact '
            'problem, then tap Send.\n\n'
            'The bot reads your words + screenshots, plans, reuses existing '
            'code/open-source patterns, then codes.',
      ),
      (
        Icons.inbox_outlined,
        '2. Inbox — chat, tasks & runs',
        'Your messages, the bot’s replies and workflow runs stay here like '
            'a chat inbox — no GitHub visit needed. Tap a run to see its '
            'steps right here.\n\n'
            'The bot keeps working while this app is closed. Reopen the app '
            'and pull down to refresh — everything is still here.\n\n'
            'Tip: use the reply box at the bottom of the Inbox to keep the '
            'conversation going in Chat mode, or switch it to Task mode to '
            'run a code change.\n\n'
            'Deleting a message or run deletes it on GitHub too. '
            'Tasks that are still running are protected.',
      ),
      (
        Icons.merge_type,
        '3. Merge & build — right here',
        'When the bot is Done with a pull request, tap Merge PR in the '
            'Inbox (or turn on Auto-merge in Menu).\n\n'
            'You’ll see Building… then a Download button here — no need to '
            'visit GitHub links.',
      ),
      (
        Icons.person_outline,
        '4. Profile — token login',
        'Tap “Make new token”, tap Generate on GitHub, copy the token, '
            'paste it in Profile, tap Connect.\n\n'
            'The app loads your name/avatar and keeps the token only on '
            'this phone, in secure storage.',
      ),
      (
        Icons.menu,
        '5. Menu — projects & builds',
        'Pick Project type (Android / Web / Desktop / Other), then choose '
            'repositories and build files from dropdowns — no typing.\n\n'
            '“Install workflow” adds that project’s .yml build file to the '
            'build repo. The command prefix (/oc) can be changed here too.',
      ),
    ];

    var current = 0;
    final pageController = PageController();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final isLast = current == pages.length - 1;
            return AlertDialog(
              backgroundColor: const Color(0xFF0E1319),
              contentPadding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              content: SizedBox(
                width: double.maxFinite,
                height: 340,
                child: Column(
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        child: const Text('Skip'),
                      ),
                    ),
                    Expanded(
                      child: PageView(
                        controller: pageController,
                        onPageChanged: (index) =>
                            setDialogState(() => current = index),
                        children: [
                          for (final (icon, title, body) in pages)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(icon, size: 44, color: _accent),
                                  const SizedBox(height: 14),
                                  Text(
                                    title,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    body,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: _muted,
                                      fontSize: 13.5,
                                      height: 1.55,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    Text(
                      '${current + 1} / ${pages.length}',
                      style: const TextStyle(color: _muted, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
              actions: [
                if (current > 0)
                  TextButton(
                    onPressed: () => pageController.previousPage(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.ease,
                    ),
                    child: const Text('Back'),
                  ),
                FilledButton(
                  onPressed: () {
                    if (isLast) {
                      Navigator.of(dialogContext).pop();
                    } else {
                      pageController.nextPage(
                        duration: const Duration(milliseconds: 250),
                        curve: Curves.ease,
                      );
                    }
                  },
                  child: Text(isLast ? 'Done' : 'Next'),
                ),
              ],
            );
          },
        );
      },
    );
    pageController.dispose();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('tutorial_seen', true);
    } catch (_) {}
  }

  Widget _buildMenuTab() {
    final slug = _slug;
    final options = _repoOptions.contains(slug)
        ? _repoOptions
        : [slug, ..._repoOptions];
    final buildOptions = _repoOptions.contains(_buildSlug)
        ? _repoOptions
        : [_buildSlug, ..._repoOptions];
    final template = workflowTemplates[_projectType] ?? androidWorkflowTemplate;
    final issueOpts = _chatChannelOptions;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
      children: [
        Row(
          children: [
            const Text(
              'Menu',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _checkingUpdate
                  ? null
                  : () => _checkForUpdate(manual: true),
              icon: _checkingUpdate
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.system_update_alt, size: 18),
              label: const Text('Check updates'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _buildUpdateBanner(),
        if (_status != null) ...[const SizedBox(height: 12), _buildStatus()],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Project type',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'android',
                      label: Text('Android'),
                      icon: Icon(Icons.android, size: 16),
                    ),
                    ButtonSegment(
                      value: 'web',
                      label: Text('Web'),
                      icon: Icon(Icons.language, size: 16),
                    ),
                    ButtonSegment(
                      value: 'desktop',
                      label: Text('Desktop'),
                      icon: Icon(Icons.desktop_windows_outlined, size: 16),
                    ),
                    ButtonSegment(
                      value: 'other',
                      label: Text('Other'),
                      icon: Icon(Icons.more_horiz, size: 16),
                    ),
                  ],
                  selected: {_projectType},
                  showSelectedIcon: false,
                  onSelectionChanged: (selection) =>
                      _applyProjectType(selection.first),
                  style: SegmentedButton.styleFrom(
                    textStyle: const TextStyle(fontSize: 11),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  template.description,
                  style: const TextStyle(
                    color: _muted,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _installingWorkflow
                      ? null
                      : _installWorkflowTemplate,
                  icon: _installingWorkflow
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_circle_outline, size: 18),
                  label: Text('Install ${template.fileName} in this repo'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          try {
                            await _ensureConsoleRepoAccess();
                          } catch (e) {
                            _setStatus(
                              'Could not set up bot access: $e',
                              error: true,
                            );
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                  icon: const Icon(Icons.vpn_key_outlined, size: 18),
                  label: const Text('Set up bot access for this repo'),
                ),
                const Divider(height: 24),
                const Text(
                  'Target repository',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Where your tasks are sent. Pick from the list — no typing mistakes.',
                  style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButton<String>(
                        value: options.contains(slug) ? slug : options.first,
                        isExpanded: true,
                        underline: Container(height: 1, color: _border),
                        items: [
                          for (final name in options)
                            DropdownMenuItem(
                              value: name,
                              child: Text(
                                name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _reposLoading
                            ? null
                            : (value) async {
                                if (value == null) return;
                                final parts = value.split('/');
                                if (parts.length == 2) {
                                  _owner.text = parts[0];
                                  _repo.text = parts[1];
                                }
                                await _save();
                                if (!mounted) return;
                                setState(() {});
                                _setStatus('Repository set to $value');
                                await _refreshReplies(manual: true);
                                unawaited(_loadBuildOptions());
                              },
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh repositories',
                      onPressed: _reposLoading
                          ? null
                          : () => _loadRepoOptions(showStatus: true),
                      icon: _reposLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 20),
                    ),
                  ],
                ),
                if (_repoError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _repoError!,
                    style: const TextStyle(color: _red, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Console issue (chat channel)',
                      style: TextStyle(color: _muted, fontSize: 12),
                    ),
                    DropdownButton<int>(
                      value: issueOpts.any((o) => o.number == _issueNumber)
                          ? _issueNumber
                          : issueOpts.first.number,
                      isExpanded: true,
                      underline: Container(height: 1, color: _border),
                      items: [
                        for (final option in issueOpts)
                          DropdownMenuItem(
                            value: option.number,
                            child: Text(
                              '#${option.number} ${option.title}'.trim(),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        _issue.text = '$value';
                        await _save();
                        if (!mounted) return;
                        setState(() {});
                        await _refreshReplies(manual: true);
                      },
                    ),
                    const SizedBox(height: 6),
                    TextButton.icon(
                      onPressed: _busy ? null : _renameCurrentIssue,
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Rename this chat channel'),
                    ),
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _deleteChatChannel(_issueNumber),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('Remove this chat channel'),
                    ),
                    TextButton.icon(
                      onPressed: _busy ? null : _restoreHidden,
                      icon: const Icon(Icons.restore_outlined, size: 16),
                      label: const Text('Restore removed chats & activity'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _menuDropdown(
                  label: 'Command prefix',
                  value: _commandController.text.trim(),
                  options: const ['/oc', '/opencode', '/task', '/fix'],
                  onChanged: (value) {
                    _commandController.text = value;
                    _save();
                    setState(() {});
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Auto-merge pull requests'),
                  subtitle: const Text(
                    'When the bot finishes with a pull request, merge it '
                    'right here and track the build — no GitHub visit needed.',
                    style: TextStyle(color: _muted, fontSize: 12),
                  ),
                  value: _autoMerge,
                  onChanged: (value) async {
                    setState(() => _autoMerge = value);
                    await _save();
                    if (!mounted) return;
                    setState(() {});
                    if (value) await _refreshReplies();
                  },
                ),
                const Divider(height: 20),
                Row(
                  children: [
                    const Text(
                      'Build tracking',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (_buildOptionsLoading)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Saved separately for each app: switching the build '
                  'repository above applies that app’s own workflow, release '
                  'tag and APK file automatically. For websites/other tasks '
                  'choose “(none)” for the APK file.',
                  style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
                ),
                const SizedBox(height: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Build repository',
                      style: TextStyle(color: _muted, fontSize: 12),
                    ),
                    DropdownButton<String>(
                      value: buildOptions.contains(_buildSlug)
                          ? _buildSlug
                          : buildOptions.first,
                      isExpanded: true,
                      underline: Container(height: 1, color: _border),
                      items: [
                        for (final name in buildOptions)
                          DropdownMenuItem(
                            value: name,
                            child: Text(name, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        await _switchBuildRepo(value);
                        if (!mounted) return;
                        _setStatus('Build repository set to $value');
                      },
                    ),
                    const Text(
                      'Where code, pull requests and builds live — usually '
                      'different from Target repository above.',
                      style: TextStyle(color: _muted, fontSize: 11.5),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _menuDropdown(
                  label: 'Build workflow file',
                  value: _workflowController.text.trim(),
                  options: _workflowOptions,
                  onChanged: (value) {
                    _workflowController.text = value;
                    _save();
                    setState(() {});
                  },
                ),
                const SizedBox(height: 10),
                _menuDropdown(
                  label: 'Release tag',
                  value: _tagController.text.trim(),
                  options: ['', ..._tagOptions],
                  onChanged: (value) {
                    _tagController.text = value;
                    _save();
                    setState(() {});
                    unawaited(_loadAssetOptions());
                  },
                ),
                const SizedBox(height: 10),
                _menuDropdown(
                  label: 'APK file name',
                  value: _assetController.text.trim(),
                  options: _assetOptions,
                  emptyLabel: '(none — Not built yet)',
                  onChanged: (value) {
                    _assetController.text = value;
                    _save();
                    setState(() {});
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () async {
                          await _save();
                          _setStatus('Menu settings saved.');
                          await _refreshReplies(manual: true);
                        },
                        child: const Text('Save settings'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: _goToInbox,
                      icon: const Icon(Icons.inbox_outlined, size: 17),
                      label: const Text('Inbox'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Task history',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Deleting activity permanently deletes those messages '
                  'from GitHub too — except tasks that are still running. '
                  'Pull requests and builds on GitHub are not deleted.',
                  style: TextStyle(color: _muted, fontSize: 12.5, height: 1.5),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _replies.isEmpty ? null : _clearAllActivity,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Delete all activity from GitHub'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _showTutorial,
                  icon: const Icon(Icons.school_outlined, size: 18),
                  label: const Text('Show tutorial again'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        _buildFooter(),
      ],
    );
  }

  // Display cleaning lives in the pure top-level helper so it can be unit
  // tested and shared with the Copy button (which uses forCopy: true).
  String _cleanBody(String value) => cleanReplyBody(value);

  Future<void> _deleteActivity(_Reply reply) async {
    // A task that is still running cannot be deleted anywhere yet — same
    // protection as a running workflow run.
    if (_replyIsRunning(reply)) {
      const message =
          'This task is still running. Wait for it to finish before '
          'deleting it.';
      _setStatus(message, error: true);
      _showMessage(message, error: true);
      return;
    }
    final hasGitHubId = reply.id != 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Delete this message?'),
        content: Text(
          hasGitHubId
              ? 'This permanently deletes the message from GitHub '
                    '($_slug) — not just from this phone. It cannot be '
                    'undone.'
              : 'This message has no GitHub copy to delete, so it will only '
                    'be removed here.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete from GitHub'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (_replyIsRunning(reply)) {
      const message =
          'This task is still running. Wait for it to finish before '
          'deleting it.';
      _setStatus(message, error: true);
      _showMessage(message, error: true);
      return;
    }
    if (hasGitHubId) {
      try {
        final res = await _deleteCommentFromGitHub(reply.id);
        if (!isRunDeleteSuccess(res.statusCode)) {
          // GitHub refused (e.g. no permission): keep the message here so
          // the user sees it is still on GitHub and can retry after fixing
          // sign-in permissions.
          final message =
              'Could not delete the message from GitHub '
              '(${res.statusCode}): ${_errorMessage(res)}';
          _setStatus(message, error: true);
          _showMessage(message, error: true);
          return;
        }
      } catch (e) {
        final message = 'Could not delete the message from GitHub: $e';
        _setStatus(message, error: true);
        _showMessage(message, error: true);
        return;
      }
    }
    if (reply.id != 0) _hiddenIds.add(reply.id);
    final key = replySelectionKey(reply.id, reply.url);
    if (!mounted) return;
    setState(() {
      _replies.removeWhere(
        (r) => reply.id != 0 ? r.id == reply.id : r.url == reply.url,
      );
      _selectedReplyKeys.remove(key);
      _replyItemKeys.remove(key);
      _expandedReplyKeys.remove(key);
    });
    await _persistHiddenIds();
    final message = hasGitHubId
        ? 'Message deleted from GitHub.'
        : 'Removed here.';
    _setStatus(message);
    _showMessage(message);
  }

  /// "Clear" in the Inbox header. Like the trash and bulk Delete actions,
  /// this permanently deletes the visible finished messages from GitHub —
  /// deleted on the app means deleted on GitHub — except anything belonging
  /// to a still-running task, which stays. Pull requests, builds and runs
  /// on GitHub are not touched; only the chat/task messages themselves.
  /// Messages GitHub refuses (e.g. a 403 permission error) stay on screen
  /// with the real reason, selected for a one-tap retry.
  Future<void> _clearAllActivity() async {
    if (_replies.isEmpty) return;
    // Running tasks are protected everywhere. Identified by selection key
    // so a background poll rebuilding the list during the dialog cannot
    // sneak a running task past the protection.
    final protectedKeys = _replies
        .where(_replyIsRunning)
        .map((r) => replySelectionKey(r.id, r.url))
        .toSet();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF0E1319),
        title: const Text('Delete all activity from GitHub?'),
        content: Text(
          'This permanently deletes your finished chats and tasks from '
          'GitHub — not just from this phone. It cannot be undone.'
          '${protectedKeys.isEmpty ? '' : '\n\nTasks that are still '
          'running stay.'}\n\n'
          'Pull requests, builds and workflow runs on GitHub are NOT '
          'deleted — only the messages themselves.',
          style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete permanently'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _setStatus('Deleting…');

    // Re-snapshot after the dialog: a poll can run while it is open. Keep
    // running-task messages protected; drop anything no longer listed.
    final targets = _replies
        .where(
          (r) => !protectedKeys.contains(replySelectionKey(r.id, r.url)),
        )
        .toList(growable: false);
    final localOnly = targets.where((r) => r.id == 0).toList(growable: false);
    final commentIds = targets
        .where((r) => r.id != 0)
        .map((r) => r.id)
        .toList(growable: false);

    var deletedCount = 0;
    final failedKeys = <String>{};
    String? failureMessage;
    if (commentIds.isNotEmpty) {
      final result = await deleteItemsPermanently<int>(commentIds, (id) async {
        final res = await _deleteCommentFromGitHub(id);
        return (
          statusCode: res.statusCode,
          errorMessage: isRunDeleteSuccess(res.statusCode)
              ? ''
              : _errorMessage(res),
        );
      });
      failureMessage = result.firstFailureMessage;
      deletedCount = result.deleted.length;
      final deletedIds = result.deleted.toSet();
      final failedIds = result.failed.toSet();
      for (final reply in targets) {
        if (deletedIds.contains(reply.id)) {
          // Deleted on GitHub: also hide locally so a poll racing the
          // deletion cannot resurrect the card. Persisted below whether
          // or not this screen is still mounted, like bulk delete.
          if (reply.id != 0) _hiddenIds.add(reply.id);
        } else if (failedIds.contains(reply.id)) {
          failedKeys.add(replySelectionKey(reply.id, reply.url));
        }
      }
      if (deletedIds.isNotEmpty) await _persistHiddenIds();
    }

    final removedKeys = <String>{
      for (final reply in targets)
        if (!failedKeys.contains(replySelectionKey(reply.id, reply.url)))
          replySelectionKey(reply.id, reply.url),
    };
    if (!mounted) return;
    final stayKeys = {...protectedKeys, ...failedKeys};
    setState(() {
      _replies.removeWhere(
        (r) => removedKeys.contains(replySelectionKey(r.id, r.url)),
      );
      for (final key in removedKeys) {
        _replyItemKeys.remove(key);
        _expandedReplyKeys.remove(key);
      }
      _selectedReplyKeys
        ..clear()
        ..addAll(stayKeys);
      _selectionMode = stayKeys.isNotEmpty;
    });

    final sentences = <String>[];
    if (deletedCount > 0) {
      sentences.add(
        'Deleted $deletedCount '
        '${deletedCount == 1 ? 'message' : 'messages'} from GitHub.',
      );
    }
    if (localOnly.isNotEmpty) {
      sentences.add('Removed ${localOnly.length} here (no GitHub copy).');
    }
    if (failedKeys.isNotEmpty) {
      final reason = (failureMessage == null || failureMessage!.isEmpty)
          ? ''
          : ' ($failureMessage)';
      sentences.add(
        'Could not delete ${failedKeys.length} '
        '${failedKeys.length == 1 ? 'message' : 'messages'} from '
        'GitHub$reason. They are still here.',
      );
    }
    if (protectedKeys.isNotEmpty) {
      sentences.add('Running task stayed.');
    }
    final message = sentences.isEmpty
        ? 'Nothing deleted.'
        : sentences.join(' ');
    final error = failedKeys.isNotEmpty;
    _setStatus(message, error: error);
    _showMessage(message, error: error);
  }

  /// Leaves bulk-selection mode and forgets every selected card.
  void _exitSelectionMode() {
    if (!_selectionMode &&
        _selectedReplyKeys.isEmpty &&
        _selectedRunKeys.isEmpty) {
      return;
    }
    setState(() {
      _selectionMode = false;
      _selectedReplyKeys.clear();
      _selectedRunKeys.clear();
    });
  }

  /// Bar shown in place of the normal list header while selecting: cancel,
  /// live count (chats/tasks + runs), select-all (visible cards only) and
  /// delete (messages and runs permanently deleted from GitHub).
  Widget _buildSelectionBar(
    List<String> visibleReplyKeys,
    List<String> visibleRunKeys,
  ) {
    final count = _selectedReplyKeys.length + _selectedRunKeys.length;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _accent.withValues(alpha: 0.55)),
      ),
      // Two rows: a wrapping top row (cancel/count/select-all) and a
      // full-width Delete. At 320dp or large text scale the old single Row
      // clipped Delete off the right edge, so bulk delete was unreachable.
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 2,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Cancel selection',
                    visualDensity: VisualDensity.compact,
                    onPressed: _exitSelectionMode,
                    icon: const Icon(Icons.close, size: 19),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '$count selected',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              TextButton(
                onPressed: () {
                  setState(() {
                    _selectedReplyKeys.addAll(visibleReplyKeys);
                    _selectedRunKeys.addAll(visibleRunKeys);
                  });
                },
                child: const Text('Select All'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FilledButton.icon(
            onPressed: count == 0 ? null : _deleteSelected,
            icon: const Icon(Icons.delete_outline, size: 16),
            label: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  /// Same filters as the reply list, shared with the selection bar so
  /// Select All never picks cards that aren't on screen.
  List<_Reply> _filteredReplies() {
    final list = _replies.where((r) {
      if (_statusFilter == 'chat') return r.isChat;
      if (_statusFilter == 'task') return !r.isChat;
      if (_statusFilter == 'failed') return r.isFailed;
      return true;
    }).toList();
    if (_inboxSort == 'new') {
      // Single chat thread, so the "current chat" pin is a no-op here: just
      // float unread replies to the top, then keep them newest-first.
      list.sort((a, b) {
        final an = isInboxItemNew(a.created, _sessionSeenAt) ? 1 : 0;
        final bn = isInboxItemNew(b.created, _sessionSeenAt) ? 1 : 0;
        if (an != bn) return bn.compareTo(an);
        final ca = a.created;
        final cb = b.created;
        if (ca == null && cb == null) return 0;
        if (ca == null) return 1;
        if (cb == null) return -1;
        return cb.compareTo(ca);
      });
    }
    return list;
  }

  /// Keys offered to the selection bar for the current filters. Runs use the
  /// same 15-card cap as the list, and bookmarked/running/deleted runs are
  /// never offered. Messages belonging to a still-running task are likewise
  /// never offered. Chats/tasks disappear from the bar under the Runs filter.
  ({List<String> replyKeys, List<String> runKeys}) _selectionCandidates() {
    final replyKeys = <String>[];
    if (_statusFilter != 'runs') {
      for (final r in _filteredReplies()) {
        if (_replyIsRunning(r)) continue;
        replyKeys.add(replySelectionKey(r.id, r.url));
      }
    }
    final runKeys = <String>[];
    if (_statusFilter == 'all' ||
        _statusFilter == 'runs' ||
        _statusFilter == 'failed') {
      runKeys.addAll(
        selectableRunKeys(
          _visibleRuns().filtered.take(15),
          _bookmarkedRuns.keys,
        ),
      );
    }
    return (replyKeys: replyKeys, runKeys: runKeys);
  }

  /// Visible runs for the current filters, computed once for both the list
  /// and the selection bar so the two can never drift apart.
  ({List<WorkflowRunInfo> bookmarked, List<WorkflowRunInfo> filtered})
  _visibleRuns() {
    final chatFilter = _runChatFilter;
    String chatTitleFor(int? number) {
      if (number == null) return '';
      return _chatChannelOptions
          .firstWhere(
            (o) => o.number == number,
            orElse: () => (number: number, title: ''),
          )
          .title;
    }

    bool matchesFilters(WorkflowRunInfo r) => workflowRunMatchesFilter(
      r,
      chatNumber: chatFilter,
      chatTitle: chatTitleFor(chatFilter),
      consoleSlug: _slug,
      statusFilter: _statusFilter,
    );

    final liveByKey = {for (final r in _runs) r.key: r};
    final bookmarked =
        _bookmarkedRuns.values
            .map((s) => liveByKey[s.key] ?? s)
            .where((r) => matchesFilters(r) && !_deletedRunKeys.contains(r.key))
            .toList()
          ..sort(
            (a, b) => (b.createdAt ?? DateTime(2000)).compareTo(
              a.createdAt ?? DateTime(2000),
            ),
          );
    final filtered = sortWorkflowRunsForInbox(
      _runs
          .where((r) => !_bookmarkedRuns.containsKey(r.key))
          .where((r) => !_deletedRunKeys.contains(r.key))
          // Skipped sibling workflows (chat vs task) are not real attempts:
          // showing them made every message appear twice, once "Failed".
          .where((r) => !r.isSkipped)
          .where(matchesFilters),
      newFirst: _inboxSort == 'new',
      seenAt: _sessionSeenAt,
      currentChatNumber: _issueNumber,
      currentChatTitle: chatTitleFor(_issueNumber),
      consoleSlug: _slug,
    );
    return (bookmarked: bookmarked, filtered: filtered);
  }

  /// Bulk delete from the selection bar. Selected workflow runs and selected
  /// messages (issue comments — success chats and failed tasks alike) are
  /// permanently deleted from GitHub through the same requests as the single
  /// trash buttons — only items that actually succeed are removed here.
  /// Items that fail stay visible and selected for a one-tap retry, and
  /// anything belonging to a still-running task is protected and stays.
  Future<void> _deleteSelected() async {
    final selectedReplies = _selectedReplyKeys.toList(growable: false);
    final selectedRunKeys = _selectedRunKeys.toList(growable: false);
    final copy = bulkDeleteCopy(
      replyCount: selectedReplies.length,
      runCount: selectedRunKeys.length,
    );
    if (selectedReplies.isEmpty && selectedRunKeys.isEmpty) {
      _showMessage('Nothing is selected to delete.', error: true);
      return;
    }
    final hasPermanentDeletes =
        selectedRunKeys.isNotEmpty || selectedReplies.isNotEmpty;
    var confirmed = true;
    if (shouldConfirmBulkDelete(
      skipConfirmed: _skipBulkDeleteConfirm,
      runCount: selectedRunKeys.length,
      replyCount: selectedReplies.length,
    )) {
      var neverShow = false;
      final result = await showDialog<({bool ok, bool neverShow})>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF0E1319),
          title: Text(copy.title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                copy.body,
                style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
              ),
              if (hasPermanentDeletes) ...[
                const SizedBox(height: 12),
                StatefulBuilder(
                  builder: (builderContext, setDialogState) => CheckboxListTile(
                    value: neverShow,
                    onChanged: (value) =>
                        setDialogState(() => neverShow = value ?? false),
                    title: const Text(
                      'Never show again',
                      style: TextStyle(fontSize: 13),
                    ),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: _accent,
                    checkColor: _bg,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop((ok: false, neverShow: false)),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: hasPermanentDeletes
                  ? FilledButton.styleFrom(backgroundColor: _red)
                  : null,
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop((ok: true, neverShow: neverShow)),
              child: Text(copy.button),
            ),
          ],
        ),
      );
      confirmed = result?.ok ?? false;
      // Only an explicit confirm with the box ticked persists the opt-out;
      // Cancel, backdrop dismiss and back never do. Saved before deleting.
      if (confirmed && result?.neverShow == true) {
        _skipBulkDeleteConfirm = true;
        await _persistSkipBulkDeleteConfirm();
      }
    }
    if (!confirmed || !mounted) return;
    _setStatus('Deleting…');

    // Re-snapshot after the dialog: a poll can run while it is open. Keep
    // bookmarked/running/already-deleted runs protected and drop keys with no
    // live run rather than counting them as deleted.
    final runsByKey = {for (final r in _runs) r.key: r};
    final runsToDelete = <WorkflowRunInfo>[];
    for (final key in selectedRunKeys) {
      final run = runsByKey[key];
      if (run == null || !run.isCompleted) continue;
      if (_bookmarkedRuns.containsKey(key) || _deletedRunKeys.contains(key)) {
        continue;
      }
      runsToDelete.add(run);
    }

    // Messages are permanently deleted from GitHub like runs (success chats
    // and failed tasks included) — except any message belonging to a task
    // that is still running, which stays protected and visible.
    final selected = _replies
        .where((r) => selectedReplies.contains(replySelectionKey(r.id, r.url)))
        .toList(growable: false);
    final protectedReplyKeys = <String>{};
    final repliesToDelete = <_Reply>[];
    for (final reply in selected) {
      if (_replyIsRunning(reply)) {
        protectedReplyKeys.add(replySelectionKey(reply.id, reply.url));
      } else {
        repliesToDelete.add(reply);
      }
    }
    // Messages with no GitHub comment id cannot be deleted on GitHub; they
    // are only removed here. Everything else goes through the DELETE call.
    final localOnlyReplies = repliesToDelete
        .where((r) => r.id == 0)
        .toList(growable: false);
    final commentIds = repliesToDelete
        .where((r) => r.id != 0)
        .map((r) => r.id)
        .toList(growable: false);

    var deletedMessageCount = 0;
    final failedMessageKeys = <String>{};
    String? commentFailureMessage;
    if (commentIds.isNotEmpty) {
      final commentResult = await deleteItemsPermanently<int>(
        commentIds,
        (id) async {
          final res = await _deleteCommentFromGitHub(id);
          return (
            statusCode: res.statusCode,
            errorMessage: isRunDeleteSuccess(res.statusCode)
                ? ''
                : _errorMessage(res),
          );
        },
      );
      commentFailureMessage = commentResult.firstFailureMessage;
      deletedMessageCount = commentResult.deleted.length;
      final deletedIds = commentResult.deleted.toSet();
      final failedIds = commentResult.failed.toSet();
      for (final reply in repliesToDelete) {
        if (deletedIds.contains(reply.id)) {
          // Deleted on GitHub: also hide locally so a poll that fetched the
          // list just before deletion cannot resurrect the card.
          if (reply.id != 0) _hiddenIds.add(reply.id);
        } else if (failedIds.contains(reply.id)) {
          failedMessageKeys.add(replySelectionKey(reply.id, reply.url));
        }
      }
    }
    final removedReplyKeys = <String>{
      for (final reply in repliesToDelete)
        if (!failedMessageKeys.contains(
          replySelectionKey(reply.id, reply.url),
        ))
          replySelectionKey(reply.id, reply.url),
    };

    var deletedCount = 0;
    final failedRunKeys = <String>{};
    String? deleteFailureMessage;
    if (runsToDelete.isNotEmpty) {
      final result = await deleteRunsPermanently(runsToDelete, (run) async {
        final res = await _deleteRunFromGitHub(run);
        return (
          statusCode: res.statusCode,
          errorMessage: isRunDeleteSuccess(res.statusCode)
              ? ''
              : _errorMessage(res),
        );
      });
      deleteFailureMessage = result.firstFailureMessage;
      final deletedKeys = result.deleted.map((r) => r.key).toSet();
      failedRunKeys.addAll(result.failed.map((r) => r.key));
      deletedCount = result.deleted.length;

      // Durability first, and never gated on `mounted`: a run deleted on
      // GitHub must stay gone even if this screen closes mid-loop, and a
      // background poll must not resurrect it.
      _deletedRunKeys.addAll(deletedKeys);
      if (deletedKeys.isNotEmpty) await _saveRunActions();
      if (mounted) {
        setState(() {
          _runs.removeWhere((r) => deletedKeys.contains(r.key));
          _runItemKeys.removeWhere((key, _) => deletedKeys.contains(key));
        });
      }
    }

    if (deletedMessageCount > 0) await _persistHiddenIds();

    // Stay in selection mode when anything could not be deleted or is still
    // running, so the surviving cards keep their selection and hit-test keys
    // and can be retried in one tap.
    final hasProblems =
        failedRunKeys.isNotEmpty ||
        failedMessageKeys.isNotEmpty ||
        protectedReplyKeys.isNotEmpty;
    if (mounted) {
      setState(() {
        _replies.removeWhere(
          (r) => removedReplyKeys.contains(replySelectionKey(r.id, r.url)),
        );
        for (final key in removedReplyKeys) {
          _replyItemKeys.remove(key);
          _expandedReplyKeys.remove(key);
        }
        _selectedReplyKeys
          ..clear()
          ..addAll(failedMessageKeys)
          ..addAll(protectedReplyKeys);
        _selectedRunKeys
          ..clear()
          ..addAll(failedRunKeys);
        _selectionMode = hasProblems;
      });
      // One honest sentence per outcome kind, joined. Failures carry the
      // first real GitHub reason (e.g. a 403 permission error) so the user
      // never has to guess why GitHub refused.
      String reasonSuffix(String? failure) =>
          (failure == null || failure.isEmpty) ? '' : ' ($failure)';
      final sentences = <String>[];
      if (deletedMessageCount > 0) {
        sentences.add(
          'Deleted $deletedMessageCount '
          '${deletedMessageCount == 1 ? 'message' : 'messages'} from GitHub.',
        );
      }
      if (deletedCount > 0) {
        sentences.add(
          'Deleted $deletedCount ${deletedCount == 1 ? 'run' : 'runs'} '
          'from GitHub.',
        );
      }
      if (localOnlyReplies.isNotEmpty) {
        sentences.add(
          'Removed ${localOnlyReplies.length} here (no GitHub copy).',
        );
      }
      if (failedMessageKeys.isNotEmpty) {
        sentences.add(
          'Could not delete ${failedMessageKeys.length} '
          '${failedMessageKeys.length == 1 ? 'message' : 'messages'} from '
          'GitHub${reasonSuffix(commentFailureMessage)}. '
          'They are still here.',
        );
      }
      if (failedRunKeys.isNotEmpty) {
        sentences.add(
          'Could not delete ${failedRunKeys.length} '
          '${failedRunKeys.length == 1 ? 'run' : 'runs'} from '
          'GitHub${reasonSuffix(deleteFailureMessage)}. They are still '
          'here.',
        );
      }
      if (protectedReplyKeys.isNotEmpty) {
        sentences.add(
          '${protectedReplyKeys.length} running task '
          '${protectedReplyKeys.length == 1 ? 'message' : 'messages'} '
          'stayed — still running.',
        );
      }
      late final String message;
      var error = false;
      if (sentences.isNotEmpty) {
        error = hasProblems;
        message = sentences.join(' ');
      } else {
        // Everything that was selected turned out to be protected (bookmarked),
        // still running, or already gone — never end in silence.
        error = true;
        message =
            'Nothing deleted — runs are bookmarked, still running, or already '
            'gone.';
      }
      _setStatus(message, error: error);
      // The banner is at the very top of the list; a SnackBar is seen even
      // when the user is scrolled down with rows ticked.
      _showMessage(message, error: error);
    }
  }

  String _releaseDownloadUrl(String prUrl) {
    final match = RegExp(r'https://github\.com/([^/]+)/([^/]+)/pull/\d+')
        .firstMatch(prUrl);
    if (match == null) return prUrl;
    final base = 'https://github.com/${match[1]}/${match[2]}';
    if (_apkAsset.trim().isEmpty) return '$base/releases/latest';
    return '$base/releases/download/$_releaseTag/$_apkAsset';
  }

  Future<void> _mergePr(String prUrl, {bool automatic = false}) async {
    if (_mergingPrs.contains(prUrl) || _mergedPrs.contains(prUrl)) return;
    final match = RegExp(r'https://github\.com/([^/]+)/([^/]+)/pull/(\d+)')
        .firstMatch(prUrl);
    if (match == null) return;
    setState(() => _mergingPrs.add(prUrl));
    try {
      try {
        // Pre-check: a PR already merged server-side (e.g. auto-merge)
        // would otherwise make the PUT below fail with a false error.
        final prRes = await _authedGet(
          Uri.parse(
            'https://api.github.com/repos/${match[1]}/${match[2]}/pulls/${match.group(3)}',
          ),
        );
        if (prRes.statusCode == 200) {
          final data = jsonDecode(prRes.body) as Map<String, dynamic>;
          if (data['merged'] == true) {
            final at = data['merged_at'];
            _mergedPrs.add(prUrl);
            _mergeTimes[prUrl] ??= (at is String && at.isNotEmpty)
                ? at
                : DateTime.now().toUtc().toIso8601String();
            _mergeErrors.remove(prUrl);
            final prefs = await SharedPreferences.getInstance();
            await prefs.setStringList('merged_prs', _mergedPrs.toList());
            await prefs.setString('merge_times', jsonEncode(_mergeTimes));
            if (mounted) setState(() {});
            await _pollBuilds();
            return;
          }
        }
      } catch (_) {
        // Pre-check is best-effort; the PUT below decides the outcome.
      }
      final res = await _authedPut(
        Uri.parse(
          'https://api.github.com/repos/${match[1]}/${match[2]}/pulls/${match[3]}/merge',
        ),
        jsonEncode({}),
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        _mergedPrs.add(prUrl);
        _mergeTimes[prUrl] = DateTime.now().toUtc().toIso8601String();
        _mergeErrors.remove(prUrl);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('merged_prs', _mergedPrs.toList());
        await prefs.setString('merge_times', jsonEncode(_mergeTimes));
        if (mounted) {
          setState(() {});
          _setStatus(
            automatic ? 'Pull request merged. Building…' : 'Merged. Building…',
          );
        }
        await _pollBuilds();
      } else {
        _mergeErrors[prUrl] =
            'Merge failed (${res.statusCode}): ${_errorMessage(res)}';
        if (mounted) setState(() {});
      }
    } catch (e) {
      _mergeErrors[prUrl] = 'Merge failed: $e';
      if (mounted) setState(() {});
    } finally {
      _mergingPrs.remove(prUrl);
      if (mounted) setState(() {});
    }
  }

  Future<void> _pollBuilds() async {
    if (_pollingBuilds || _buildWorkflow.trim().isEmpty) return;
    final pending = _mergedPrs
        .where((u) => _buildByPr[u]?.status != 'completed')
        .toList(growable: false);
    if (pending.isEmpty) return;
    _pollingBuilds = true;
    try {
      for (final prUrl in pending) {
        final match = RegExp(r'https://github\.com/([^/]+)/([^/]+)/pull/\d+')
            .firstMatch(prUrl);
        if (match == null) continue;
        final uri = Uri.parse(
          'https://api.github.com/repos/${match[1]}/${match[2]}'
          '/actions/workflows/${_buildWorkflow.trim()}/runs?per_page=5',
        );
        final res = await _authedGet(uri);
        if (res.statusCode != 200) continue;
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final runs = (data['workflow_runs'] as List?) ?? const [];
        final mergeTime = _mergeTimes[prUrl] == null
            ? null
            : DateTime.tryParse(_mergeTimes[prUrl]!);
        Map? chosen;
        for (final run in runs) {
          if (run is! Map) continue;
          final created = DateTime.tryParse(
            (run['created_at'] ?? '').toString(),
          );
          if (mergeTime == null ||
              created == null ||
              !created.isBefore(
                mergeTime.subtract(const Duration(minutes: 10)),
              )) {
            chosen = run;
            break;
          }
        }
        // With a known merge time, never fall back to the newest run overall:
        // that can be the previous build, shown as a second "live" build.
        chosen ??= (mergeTime == null && runs.whereType<Map>().isNotEmpty)
            ? runs.whereType<Map>().first
            : null;
        if (chosen != null) {
          final status = (chosen['status'] ?? '').toString();
          final conclusion = chosen['conclusion']?.toString();
          // Once this PR's build has finished successfully, resolve the
          // download from THIS repo's own latest release. The Menu
          // tag/APK settings describe one configured repo at a time, so
          // building the link from them points Sonora/CivilWatch tasks at
          // the wrong tag/file whenever another repo was configured last.
          var downloadUrl = _buildByPr[prUrl]?.downloadUrl;
          if (status == 'completed' &&
              conclusion == 'success' &&
              (downloadUrl == null || downloadUrl.isEmpty)) {
            try {
              final relRes = await _authedGet(
                Uri.parse(
                  'https://api.github.com/repos/${match[1]}/${match[2]}'
                  '/releases?per_page=10',
                ),
              );
              if (relRes.statusCode == 200) {
                downloadUrl = apkDownloadUrlFromReleases(
                  jsonDecode(relRes.body),
                );
              }
            } catch (_) {
              // Keep the Menu-settings fallback URL for the button.
            }
          }
          _buildByPr[prUrl] = _BuildInfo(
            status: status,
            conclusion: conclusion,
            url: (chosen['html_url'] ?? '').toString(),
            downloadUrl: downloadUrl,
          );
        }
      }
      if (mounted) setState(() {});
    } catch (_) {
      // Build status is best-effort; the download buttons still work.
    } finally {
      _pollingBuilds = false;
    }
  }

  Widget _buildInboxTab() {
    return RefreshIndicator(
      onRefresh: () => _refreshInbox(manual: true),
      child: ListView(
        controller: _inboxScrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
        children: [
          Row(
            children: [
              const Icon(Icons.inbox_outlined, size: 22, color: _accent),
              const SizedBox(width: 8),
              const Text(
                'Inbox',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'New chat',
                onPressed: _startNewChat,
                icon: const Icon(Icons.add_comment_outlined, size: 20),
              ),
              IconButton(
                tooltip: 'Check updates',
                onPressed: _checkingUpdate
                    ? null
                    : () => _checkForUpdate(manual: true),
                icon: _checkingUpdate
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.system_update_alt_outlined, size: 20),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: () => _refreshInbox(manual: true),
                icon: const Icon(Icons.refresh, size: 20),
              ),
              if (_replies.isNotEmpty && !_selectionMode)
                TextButton.icon(
                  onPressed: _clearAllActivity,
                  icon: const Icon(Icons.delete_outline, size: 17),
                  label: const Text('Clear'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Chats, tasks and workflow runs in one place — no GitHub visit '
            'needed. Tap a run to see its steps here. Hold any run or chat/task '
            'to select several, then Delete permanently removes the selected '
            'runs from GitHub; runs that fail stay here so you can retry. '
            'Chats/tasks are only hidden on this phone. Bookmarked runs are '
            'protected and cannot be deleted.',
            style: TextStyle(color: _muted, fontSize: 12.5, height: 1.45),
          ),
          if (_lastSync != null) ...[
            const SizedBox(height: 4),
            Text(
              'Updated ${_ago(_lastSync)} · pull down to refresh',
              style: const TextStyle(color: _muted, fontSize: 11.5),
            ),
          ],
          if (_status != null) ...[const SizedBox(height: 12), _buildStatus()],
          _buildUpdateBanner(),
          const SizedBox(height: 14),
          Row(
            spacing: 6,
            children: [
              ChoiceChip(
                label: const Text('Runs'),
                selected: _statusFilter == 'runs',
                onSelected: (_) => setState(() {
                  _statusFilter = 'runs';
                  _runChatFilter = null;
                  _selectionMode = false;
                  _selectedReplyKeys.clear();
                  _selectedRunKeys.clear();
                }),
              ),
              ChoiceChip(
                label: const Text('Failed'),
                selected: _statusFilter == 'failed',
                onSelected: (_) => setState(() {
                  _statusFilter = 'failed';
                  _runChatFilter = null;
                  _selectionMode = false;
                  _selectedReplyKeys.clear();
                  _selectedRunKeys.clear();
                }),
              ),
              ChoiceChip(
                label: const Text('Chat'),
                selected: _statusFilter == 'chat',
                onSelected: (_) => setState(() {
                  _statusFilter = 'chat';
                  _runChatFilter = null;
                  _selectionMode = false;
                  _selectedReplyKeys.clear();
                  _selectedRunKeys.clear();
                }),
              ),
              ChoiceChip(
                label: const Text('Task'),
                selected: _statusFilter == 'task',
                onSelected: (_) => setState(() {
                  _statusFilter = 'task';
                  _runChatFilter = null;
                  _selectionMode = false;
                  _selectedReplyKeys.clear();
                  _selectedRunKeys.clear();
                }),
              ),
              ChoiceChip(
                label: const Text('All'),
                selected: _statusFilter == 'all',
                onSelected: (_) => setState(() {
                  _statusFilter = 'all';
                  if (_runChatFilter != null) _runChatFilter = null;
                  _selectionMode = false;
                  _selectedReplyKeys.clear();
                  _selectedRunKeys.clear();
                }),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Text(
                'Sort:',
                style: TextStyle(
                  color: _muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 4),
              ChoiceChip(
                label: const Text('New'),
                selected: _inboxSort == 'new',
                onSelected: (_) => _setInboxSort('new'),
              ),
              const SizedBox(width: 4),
              ChoiceChip(
                label: const Text('All'),
                selected: _inboxSort == 'all',
                onSelected: (_) => _setInboxSort('all'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildChatSwitcher(),
          if (_taskMode == 'chat' &&
              (_statusFilter == 'all' || _statusFilter == 'chat'))
            _buildChatLivePreview(),
          if (_statusFilter == 'all' ||
              _statusFilter == 'runs' ||
              _statusFilter == 'failed') ...[
            const Text(
              'WORKFLOW RUNS',
              style: TextStyle(
                color: _muted,
                fontSize: 11,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final visible = _visibleRuns();
                final visibleBookmarked = visible.bookmarked;
                final filteredRuns = visible.filtered;
                // Only selectable runs get a hit-test key and can be picked
                // up by a hold-and-drag range selection.
                final orderedRunKeys = selectableRunKeys(
                  filteredRuns.take(15),
                  _bookmarkedRuns.keys,
                );
                if (filteredRuns.isEmpty && visibleBookmarked.isEmpty) {
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _runChatFilter != null
                            ? 'No runs for this chat yet. Tap All chats to see every chat.'
                            : 'No workflow runs loaded yet. Pull down to refresh.',
                        style: const TextStyle(
                          color: _muted,
                          fontSize: 13,
                          height: 1.5,
                        ),
                      ),
                    ),
                  );
                }
                return Column(
                  children: [
                    if (visibleBookmarked.isNotEmpty) ...[
                      const Text(
                        'BOOKMARKED — tap for details · protected from deletion',
                        style: TextStyle(
                          color: _muted,
                          fontSize: 11,
                          letterSpacing: 1.6,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final run in visibleBookmarked)
                        _buildRunCard(run, bookmarked: true),
                      const SizedBox(height: 6),
                    ],
                    for (final run in filteredRuns.take(15))
                      _buildRunCard(run, orderedKeys: orderedRunKeys),
                  ],
                );
              },
            ),
            const SizedBox(height: 6),
            const Text(
              'CHAT / TASKS',
              style: TextStyle(
                color: _muted,
                fontSize: 11,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (_statusFilter == 'runs')
            const SizedBox.shrink()
          else if (_replies.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'No activity yet. Send a chat or task from the Task tab and it '
                  'will appear here automatically.',
                  style: TextStyle(color: _muted, fontSize: 13, height: 1.5),
                ),
              ),
            )
          else ...[
            Builder(
              builder: (context) {
                final filtered = _filteredReplies();
                final orderedKeys = filtered
                    .map((r) => replySelectionKey(r.id, r.url))
                    .toList(growable: false);
                if (filtered.isEmpty) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            'Nothing here for this filter. Tap "All" to see everything.',
                            style: TextStyle(
                              color: _muted,
                              fontSize: 13,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final reply in filtered)
                      _buildReply(reply, orderedKeys),
                  ],
                );
              },
            ),
          ],
          if (_connected) ...[const SizedBox(height: 6), _buildInboxReplyBox()],
        ],
      ),
    );
  }

  /// Tappable chat channels (#1, #2, #3…) so switching threads happens
  /// here in the Inbox instead of in Menu settings. The selected chip also
  /// filters WORKFLOW RUNS; tap it again (or All chats) to clear the filter.
  Widget _buildChatSwitcher() {
    final options = _chatChannelOptions;
    // Never offer to remove the last remaining channel.
    final canRemove =
        visibleChatChannels(_issueOptions, _hiddenIssueNumbers).length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'CHATS',
          style: TextStyle(
            color: _muted,
            fontSize: 11,
            letterSpacing: 1.6,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('All chats'),
              selected: _runChatFilter == null,
              onSelected: (_) => setState(() {
                _runChatFilter = null;
                // Changing the chat filter leaves bulk-selection mode.
                _selectionMode = false;
                _selectedReplyKeys.clear();
                _selectedRunKeys.clear();
              }),
            ),
            for (final option in options)
              InputChip(
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    '#${option.number} ${option.title}'.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                selected: _runChatFilter == option.number,
                showCheckmark: false,
                // Clearly labelled remove affordance beside every channel.
                tooltip: 'Remove chat #${option.number} on this phone',
                deleteIcon: const Icon(Icons.close, size: 16),
                onDeleted: canRemove
                    ? () => _deleteChatChannel(option.number)
                    : null,
                onSelected: (_) {
                  // Ignore the bool: re-tapping the selected chip clears it.
                  setState(() {
                    _runChatFilter = _runChatFilter == option.number
                        ? null
                        : option.number;
                    // Changing the chat filter leaves bulk-selection mode.
                    _selectionMode = false;
                    _selectedReplyKeys.clear();
                    _selectedRunKeys.clear();
                  });
                  // Filtering never disturbs the reply thread, but tapping a
                  // different chat still switches it as before.
                  if (option.number != _issueNumber) {
                    unawaited(_selectChatIssue(option.number));
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildRunCard(
    WorkflowRunInfo run, {
    bool bookmarked = false,
    List<String> orderedKeys = const <String>[],
  }) {
    final color = _statusColor(run.status, run.conclusion);
    final title = friendlyRunTitle(
      run,
      _replies.map((r) => (body: r.body, isMine: r.isMine)),
    );
    final key = run.key;
    // Bookmarked and running runs never enter selection; only completed,
    // visible runs in [orderedKeys] get a card key and can be range-selected.
    final canSelect = !bookmarked && orderedKeys.contains(key);
    final selected = _selectionMode && _selectedRunKeys.contains(key);
    final cardKey = canSelect
        ? _runItemKeys.putIfAbsent(key, () => GlobalKey())
        : null;

    return GestureDetector(
      // Normal mode leaves onTap null so the inner InkWell still opens run
      // details. Selection mode taps toggle this card (AbsorbPointer below
      // keeps the inner buttons inert).
      onTap: _selectionMode && canSelect
          ? () {
              setState(() {
                if (_selectedRunKeys.contains(key)) {
                  _selectedRunKeys.remove(key);
                } else {
                  _selectedRunKeys.add(key);
                }
              });
            }
          : null,
      onLongPressStart: canSelect
          ? (_) {
              HapticFeedback.selectionClick();
              setState(() {
                _selectionMode = true;
                _selectedRunKeys.add(key);
              });
            }
          : null,
      onLongPressMoveUpdate: canSelect
          ? (details) {
              // `key` is the held card; hit-test the run card under the
              // finger and union-select the contiguous range between them.
              String? hit;
              for (final otherKey in orderedKeys) {
                final ctx = _runItemKeys[otherKey]?.currentContext;
                if (ctx == null) continue;
                final box = ctx.findRenderObject();
                if (box is! RenderBox || !box.hasSize) continue;
                final local = box.globalToLocal(details.globalPosition);
                if (local.dx >= 0 &&
                    local.dy >= 0 &&
                    local.dx <= box.size.width &&
                    local.dy <= box.size.height) {
                  hit = otherKey;
                  break;
                }
              }
              if (hit == null || hit == key) return;
              final range = selectionKeysBetween(orderedKeys, key, hit);
              final added = range.where((k) => !_selectedRunKeys.contains(k));
              if (added.isEmpty) return;
              // Drag only union-selects; it never deselects a crossed card.
              setState(() => _selectedRunKeys.addAll(added));
            }
          : null,
      child: AbsorbPointer(
        absorbing: _selectionMode,
        child: Container(
          key: cardKey,
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: selected
                ? _accent.withValues(alpha: 0.13)
                : color.withValues(alpha: 0.055),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? _accent : color.withValues(alpha: 0.28),
              width: selected ? 2 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _showRunDetail(run),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_selectionMode && canSelect) ...[
                    Icon(
                      selected
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                      size: 20,
                      color: selected ? _accent : _muted,
                    ),
                    const SizedBox(width: 6),
                  ],
                  _statusIconWidget(run.status, run.conclusion, 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            height: 1.4,
                          ),
                        ),
                        if (_inboxSort == 'new' &&
                            isInboxItemNew(run.createdAt, _sessionSeenAt))
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: _newBadge(),
                          ),
                        const SizedBox(height: 3),
                        Text(
                          '${run.repoSlug} · ${run.branch.isEmpty ? 'run #${run.id}' : run.branch} · ${_ago(run.createdAt)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _muted, fontSize: 11.5),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          workflowStateLabel(run.status, run.conclusion),
                          style: TextStyle(
                            color: color,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (bookmarked)
                    // Tappable, never silent: explain why deletion is blocked.
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: IconButton(
                        tooltip: 'Bookmarked — protected from deletion',
                        onPressed: () {
                          final reason =
                              runDeleteBlockReason(run, _bookmarkedRuns.keys) ??
                              'Bookmarked — protected from deletion.';
                          _setStatus(reason, error: true);
                          _showMessage(reason, error: true);
                        },
                        icon: const Icon(
                          Icons.bookmark,
                          color: _accent,
                          size: 20,
                        ),
                      ),
                    )
                  else if (!_selectionMode) ...[
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: IconButton(
                        tooltip: 'Bookmark (protects from deletion)',
                        onPressed: () => _toggleRunBookmark(run),
                        icon: const Icon(
                          Icons.bookmark_border,
                          color: _muted,
                          size: 20,
                        ),
                      ),
                    ),
                    // Running runs can't be deleted; don't offer a trash that
                    // would silently do nothing. [_deleteRun] still guards the
                    // detail-sheet path for them.
                    if (run.isCompleted)
                      SizedBox(
                        width: 44,
                        height: 44,
                        child: IconButton(
                          tooltip: 'Delete run from GitHub',
                          onPressed: () => _deleteRun(run),
                          icon: const Icon(
                            Icons.delete_outline,
                            color: _red,
                            size: 20,
                          ),
                        ),
                      ),
                  ],
                  const Icon(Icons.chevron_right, color: _muted, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Reply box for the current chat thread. Sends through the normal
  /// flow: Chat mode posts a plain comment, Task mode posts a real task.
  Widget _buildInboxReplyBox() {
    final isTask = _taskMode != 'chat';
    final currentTitle = _chatChannelOptions
        .firstWhere(
          (o) => o.number == _issueNumber,
          orElse: () => (number: _issueNumber, title: ''),
        )
        .title;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Reply in this chat',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              currentTitle.isEmpty
                  ? 'Chat #$_issueNumber · stays in this app, no GitHub visit needed.'
                  : '#$_issueNumber $currentTitle · stays in this app.',
              style: const TextStyle(
                color: _muted,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              isTask
                  ? 'Builds in: $_buildSlug · By: OpenCode agent (auto-rotates models on limits)'
                  : 'Chat only — no code build · By: OpenCode assistant (auto-rotates models on limits)',
              style: const TextStyle(color: _muted, fontSize: 12, height: 1.45),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'chat',
                  label: Text('Chat'),
                  icon: Icon(Icons.chat_bubble_outline, size: 16),
                ),
                ButtonSegment(
                  value: 'task',
                  label: Text('Task'),
                  icon: Icon(Icons.edit_note, size: 16),
                ),
              ],
              selected: {_taskMode},
              showSelectedIcon: false,
              onSelectionChanged: (selection) {
                setState(() {
                  _taskMode = selection.first;
                  _clearStaleErrorStatus();
                });
                _save();
              },
              style: SegmentedButton.styleFrom(
                textStyle: const TextStyle(fontSize: 11),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _inboxReply,
              minLines: 2,
              maxLines: 5,
              onChanged: isTask ? null : (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: isTask
                    ? 'Describe the fix or feature…'
                    : 'Write a message…',
              ),
            ),
            if (!isTask)
              _buildOutgoingPreview(isChat: true, text: _inboxReply.text),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : () => _pairVm(fromInbox: true),
                icon: const Icon(Icons.cloud_outlined, size: 18),
                label: const Text('Pair VM'),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _sendInboxReply,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_rounded, size: 18),
              label: Text(isTask ? 'Send task' : 'Send reply'),
            ),
            if (isTask) ...[
              const SizedBox(height: 8),
              Text(
                'Runs as a task in $_buildSlug and opens a pull request here.',
                style: const TextStyle(color: _muted, fontSize: 11.5),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildReply(_Reply reply, List<String> orderedKeys) {
    final Color color;
    final String label;
    final IconData icon;
    if (reply.isMine) {
      color = _blue;
      label = 'You';
      icon = Icons.person_outline;
    } else if (reply.isChat) {
      color = _blue;
      label = 'Assistant';
      icon = Icons.chat_bubble_outline;
    } else if (reply.isFailed) {
      color = _red;
      label = 'Failed';
      icon = Icons.error_outline;
    } else if (reply.isDone) {
      color = _accent;
      label = 'Done';
      icon = Icons.check_circle_outline;
    } else if (reply.isAck) {
      final stale = replyIsStaleAckAt(
        _replies
            .map((r) => (body: r.body, isMine: r.isMine, created: r.created))
            .toList(),
        _replies.indexOf(reply),
        now: DateTime.now(),
      );
      color = _amber;
      label = stale ? 'No result' : 'Working on it';
      icon = stale ? Icons.error_outline : Icons.hourglass_top;
    } else {
      color = _blue;
      label = 'Bot reply';
      icon = Icons.smart_toy_outlined;
    }

    final clean = _cleanBody(reply.body);
    final key = replySelectionKey(reply.id, reply.url);
    // Bot chat replies start collapsed to a short preview. Long text can be
    // expanded with a Show more/less label inside the card, so the action
    // buttons below (Send as Task, Run details, Merge PR) stay untouched.
    final previewable = !reply.isMine && reply.isChat && clean.length > 160;
    final expanded = !previewable || _expandedReplyKeys.contains(key);
    final pr = reply.prUrl;
    final merged = pr != null && _mergedPrs.contains(pr);
    final merging = pr != null && _mergingPrs.contains(pr);
    final mergeError = pr == null ? null : _mergeErrors[pr];
    final build = pr == null ? null : _buildByPr[pr];

    // Downloading a build file is the only external action left on a
    // reply card. Run details and PR details open inside the app.
    final links = <(String, String)>[
      if (reply.apkUrl != null && !merged) ('Download build', reply.apkUrl!),
    ];

    final selected = _selectionMode && _selectedReplyKeys.contains(key);
    final cardKey = _replyItemKeys.putIfAbsent(key, () => GlobalKey());

    return GestureDetector(
      // In normal mode onTap is null: inner buttons keep their taps. In
      // selection mode a tap toggles this card (including deselect).
      onTap: _selectionMode
          ? () {
              setState(() {
                if (_selectedReplyKeys.contains(key)) {
                  _selectedReplyKeys.remove(key);
                } else {
                  _selectedReplyKeys.add(key);
                }
              });
            }
          : null,
      // Long-press to multi-select lives on the header row only. The body is
      // a SelectableText, so a body long-press now selects text (no competing
      // ancestor recognizer eating the gesture arena). Hold the header row to
      // enter/drag multi-select.
      child: AbsorbPointer(
        // Selection mode makes every inner button inert, so selection taps
        // can't accidentally merge a PR, open a link or delete a single card.
        absorbing: _selectionMode,
        child: Container(
          key: cardKey,
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: selected
                ? _accent.withValues(alpha: 0.13)
                : color.withValues(alpha: 0.055),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? _accent : color.withValues(alpha: 0.28),
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onLongPressStart: (_) {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _selectionMode = true;
                    _selectedReplyKeys.add(key);
                  });
                },
                onLongPressMoveUpdate: (details) {
                  // The long-press recognizer keeps firing on the first-held
                  // card, so `key` is the anchor; hit-test the card currently
                  // under the finger.
                  String? hit;
                  for (final otherKey in orderedKeys) {
                    final ctx = _replyItemKeys[otherKey]?.currentContext;
                    if (ctx == null) continue;
                    final box = ctx.findRenderObject();
                    if (box is! RenderBox || !box.hasSize) continue;
                    final local = box.globalToLocal(details.globalPosition);
                    if (local.dx >= 0 &&
                        local.dy >= 0 &&
                        local.dx <= box.size.width &&
                        local.dy <= box.size.height) {
                      hit = otherKey;
                      break;
                    }
                  }
                  if (hit == null || hit == key) return;
                  final range = selectionKeysBetween(orderedKeys, key, hit);
                  final added =
                      range.where((k) => !_selectedReplyKeys.contains(k));
                  if (added.isEmpty) return;
                  // Drag only ever union-selects; never deselects a card.
                  setState(() => _selectedReplyKeys.addAll(added));
                },
                child: Row(
                  children: [
                    if (_selectionMode) ...[
                      Icon(
                        selected
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        size: 20,
                        color: selected ? _accent : _muted,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_inboxSort == 'new' &&
                        isInboxItemNew(reply.created, _sessionSeenAt))
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: _newBadge(),
                      ),
                    const Spacer(),
                    Text(
                      _ago(reply.created),
                      style: const TextStyle(color: _muted, fontSize: 11),
                    ),
                    if (!_selectionMode && clean.isNotEmpty)
                      IconButton(
                        tooltip: 'Copy',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(
                              text: cleanReplyBody(reply.body, forCopy: true),
                            ),
                          );
                          if (mounted) _showMessage('Copied.');
                        },
                        icon: const Icon(
                          Icons.copy,
                          size: 18,
                          color: _muted,
                        ),
                      ),
                    if (!_selectionMode)
                      IconButton(
                        tooltip: 'Delete message',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => _deleteActivity(reply),
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 18,
                          color: _muted,
                        ),
                      ),
                  ],
                ),
              ),
              if (clean.isNotEmpty) ...[
                const SizedBox(height: 6),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      clean,
                      maxLines: expanded ? null : 3,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.55,
                        color: Color(0xFFC9D1D9),
                      ),
                    ),
                    if (previewable) ...[
                      const SizedBox(height: 2),
                      GestureDetector(
                        onTap: !_selectionMode
                            ? () {
                                setState(() {
                                  if (!_expandedReplyKeys.add(key)) {
                                    _expandedReplyKeys.remove(key);
                                  }
                                });
                              }
                            : null,
                        child: Text(
                          expanded ? 'Show less' : 'Show more',
                          style: const TextStyle(
                            color: _accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (!reply.isMine && pr != null) ...[
                const SizedBox(height: 10),
                if (merged)
                  Row(
                    children: [
                      const Icon(Icons.check_circle, size: 18, color: _accent),
                      const SizedBox(width: 6),
                      const Text(
                        'Merged',
                        style: TextStyle(
                          color: _accent,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: merging
                            ? null
                            : () {
                                _mergeErrors.remove(pr);
                                _mergePr(pr);
                              },
                        icon: merging
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.merge_type, size: 18),
                        label: Text(merging ? 'Merging…' : 'Merge PR'),
                      ),
                      TextButton.icon(
                        onPressed: () => _showPrDetail(pr),
                        icon: const Icon(Icons.visibility_outlined, size: 16),
                        label: const Text('PR details'),
                      ),
                    ],
                  ),
                if (merged) ...[
                  const SizedBox(height: 8),
                  if (build != null && build.status != 'completed')
                    const Row(
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Building…',
                          style: TextStyle(color: _amber, fontSize: 13),
                        ),
                      ],
                    )
                  else if (build != null && build.conclusion == 'success')
                    FilledButton.icon(
                      // Prefer the URL resolved from this PR repo's own
                      // release; the Menu tag/APK settings are only a
                      // fallback for repos configured at some other time.
                      onPressed: () => _open(
                        (build.downloadUrl?.isNotEmpty ?? false)
                            ? build.downloadUrl!
                            : _releaseDownloadUrl(pr),
                      ),
                      icon: const Icon(Icons.download, size: 18),
                      label: Text(
                        (_apkAsset.trim().isEmpty &&
                                (build.downloadUrl == null ||
                                    build.downloadUrl!.isEmpty))
                            ? 'Open latest release'
                            : 'Download APK',
                      ),
                    )
                  else if (build != null && build.status == 'completed')
                    Wrap(
                      spacing: 8,
                      children: [
                        const Text(
                          'Build failed',
                          style: TextStyle(color: _red, fontSize: 13),
                        ),
                        if (build.url != null && build.url!.isNotEmpty)
                          TextButton.icon(
                            onPressed: () => _showRunDetailForUrl(build.url!),
                            icon: const Icon(Icons.timeline_outlined, size: 16),
                            label: const Text('Build details'),
                          ),
                      ],
                    )
                  else if (_apkAsset.trim().isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => _open(_releaseDownloadUrl(pr)),
                      icon: const Icon(Icons.download, size: 18),
                      label: const Text('Download latest build'),
                    ),
                ],
                if (mergeError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    mergeError,
                    style: const TextStyle(
                      color: _red,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
              if (reply.runUrl != null && !reply.isChat) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => _showRunDetailForUrl(reply.runUrl!),
                    icon: const Icon(Icons.timeline_outlined, size: 16),
                    label: const Text('Run details'),
                  ),
                ),
              ],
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
              // Chat assistant prepared a ready-to-send task from the user's
              // description/screenshot: preview it before sending or editing.
              if (!reply.isMine && reply.taskPrompt != null) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    onPressed: _busy
                        ? null
                        : () => _previewTaskPrompt(reply.taskPrompt!),
                    icon: const Icon(Icons.send_rounded, size: 16),
                    label: const Text(
                      'Send as Task',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ],
              // Live-session pair link minted by the workflow: connect
              // straight to the agents in that session (5-min, one
              // use), or copy just the link for the OpenCode app.
              if (!reply.isMine && parseRemotePairLink(reply.body) != null) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _remoteBusy
                          ? null
                          : () => _connectLiveSession(reply.body),
                      icon: const Icon(Icons.link, size: 16),
                      label: const Text(
                        'Connect live session',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => _copyPairLink(reply.body),
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text(
                        'Copy pair link',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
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
          '3. Auto-merge (Menu toggle) or tap Merge PR in the Inbox\n'
          '4. The build runs and Download appears in the Inbox',
          style: TextStyle(color: _muted, fontSize: 12.5, height: 1.6),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            TextButton.icon(
              onPressed: _goToInbox,
              icon: const Icon(Icons.inbox_outlined, size: 16),
              label: const Text('Open Inbox'),
            ),
            TextButton.icon(
              onPressed: () => _open(
                _apkAsset.trim().isEmpty
                    ? 'https://github.com/$_slug/releases/latest'
                    : 'https://github.com/$_slug/releases/download/$_releaseTag/$_apkAsset',
              ),
              icon: const Icon(Icons.android, size: 16),
              label: Text(
                _apkAsset.trim().isEmpty ? 'Latest release' : 'Latest build',
              ),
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
