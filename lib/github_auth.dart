import 'dart:async';
import 'dart:convert';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;

/// Browser-based GitHub sign-in (authorization code + PKCE) via AppAuth.
///
/// GitHub requires the client secret at the token endpoint for the web
/// flow, and a secret must never ship in the APK. So the app only obtains
/// an authorization code + PKCE verifier in the browser, then exchanges
/// them through the owner's tiny auth proxy (see `auth-proxy/`), which is
/// the only place the client secret exists.
const String kGithubAuthorizeEndpoint =
    'https://github.com/login/oauth/authorize';
const String kGithubTokenEndpoint = 'https://github.com/login/oauth/access_token';

/// Custom-scheme redirect registered as the GitHub App callback URL.
/// App Links would need a verified owned domain; a custom scheme plus
/// AppAuth's state/PKCE validation is the standard native-app approach.
const String kGithubRedirectUri = 'occonsole://auth';
const String kGithubRedirectScheme = 'occonsole';

class GithubTokens {
  const GithubTokens({
    required this.accessToken,
    this.refreshToken,
    this.expiresInSeconds,
  });

  final String accessToken;
  final String? refreshToken;
  final int? expiresInSeconds;
}

class GithubAuthCancelled implements Exception {
  const GithubAuthCancelled();

  @override
  String toString() => 'GitHub sign-in cancelled.';
}

class GithubAuthException implements Exception {
  const GithubAuthException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

Uri buildGithubProxyUri(String baseUrl, String path) {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final suffix = path.startsWith('/') ? path : '/$path';
  return Uri.parse('$base$suffix');
}

Map<String, dynamic> _parseJsonObject(String body) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return const {};
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
  } catch (_) {
    // Fall through to form-encoded parsing (GitHub's default response).
  }
  try {
    return Uri.splitQueryString(trimmed);
  } catch (_) {
    return const {};
  }
}

String? _stringValue(Map<String, dynamic> map, String key) {
  final value = map[key];
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

String _friendlyError(String? error, String? description) {
  switch (error) {
    case 'access_denied':
      return 'GitHub authorization was denied. '
          'Tap “Continue with GitHub” to try again.';
    case 'expired_token':
    case 'bad_verification_code':
      return 'That GitHub authorization expired. '
          'Tap “Continue with GitHub” to start again.';
    case 'incorrect_client_credentials':
      return 'GitHub rejected this app’s sign-in configuration. '
          'Please update the app or contact the app owner.';
    case 'server_not_configured':
      return 'GitHub sign-in is not available in this build yet.';
    case 'rate_limited':
      return 'Too many sign-in attempts. Please wait a minute and try again.';
    default:
      if (description != null && description.isNotEmpty) {
        return 'GitHub sign-in failed: $description';
      }
      return 'GitHub sign-in failed. Please try again.';
  }
}

/// Parses a GitHub/proxy token response, or throws a friendly exception.
GithubTokens parseGithubTokens(Map<String, dynamic> data, int statusCode) {
  final token = _stringValue(data, 'access_token');
  if (statusCode >= 200 && statusCode < 300 && token != null) {
    final expiresRaw = data['expires_in'];
    final expires = expiresRaw is int
        ? expiresRaw
        : int.tryParse(expiresRaw?.toString() ?? '');
    return GithubTokens(
      accessToken: token,
      refreshToken: _stringValue(data, 'refresh_token'),
      expiresInSeconds: expires,
    );
  }
  final error = _stringValue(data, 'error');
  throw GithubAuthException(
    _friendlyError(error, _stringValue(data, 'error_description')),
    code: error,
  );
}

class GithubAuthService {
  GithubAuthService({FlutterAppAuth? appAuth, http.Client? httpClient})
      : _appAuth = appAuth ?? const FlutterAppAuth(),
        _httpClient = httpClient;

  final FlutterAppAuth _appAuth;
  final http.Client? _httpClient;

  static const AuthorizationServiceConfiguration _serviceConfiguration =
      AuthorizationServiceConfiguration(
    authorizationEndpoint: kGithubAuthorizeEndpoint,
    tokenEndpoint: kGithubTokenEndpoint,
  );

  /// Opens GitHub in a Custom Tab and returns the authorization code +
  /// PKCE verifier. Throws [GithubAuthCancelled] if the user backs out.
  Future<({String code, String verifier})> authorize({
    required String clientId,
    List<String> scopes = const [],
  }) async {
    try {
      final response = await _appAuth.authorize(
        AuthorizationRequest(
          clientId,
          kGithubRedirectUri,
          serviceConfiguration: _serviceConfiguration,
          scopes: scopes.isEmpty ? null : scopes,
          additionalParameters: const {'allow_signup': 'true'},
        ),
      );
      final code = response.authorizationCode;
      final verifier = response.codeVerifier;
      if (code == null || code.isEmpty || verifier == null || verifier.isEmpty) {
        throw const GithubAuthException(
          'GitHub did not return an authorization code. Please try again.',
        );
      }
      return (code: code, verifier: verifier);
    } on GithubAuthException {
      rethrow;
    } on FlutterAppAuthUserCancelledException {
      throw const GithubAuthCancelled();
    } on FlutterAppAuthPlatformException catch (e) {
      final details = e.details;
      throw GithubAuthException(
        _friendlyError(details.error, details.errorDescription),
        code: details.error ?? details.code,
      );
    }
  }

  /// Recovers an authorization result received while the app process was
  /// recreated (e.g. the OS reclaimed memory during the browser flow).
  /// Returns null when nothing is pending.
  Future<({String code, String verifier})?> resumePending() async {
    try {
      final resumed = await _appAuth.resumePendingAuthorization();
      if (resumed is AuthorizationResumeResponseAuthorize) {
        final code = resumed.response.authorizationCode;
        final verifier = resumed.response.codeVerifier;
        if (code != null && code.isNotEmpty && verifier != null && verifier.isNotEmpty) {
          return (code: code, verifier: verifier);
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<http.Response> _postJson(Uri uri, Map<String, dynamic> body) {
    final future = _httpClient == null
        ? http.post(
            uri,
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
        : _httpClient.post(
            uri,
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          );
    return future.timeout(const Duration(seconds: 30));
  }

  Future<GithubTokens> _proxyPost(
    String proxyUrl,
    String path,
    Map<String, dynamic> body,
  ) async {
    final http.Response response;
    try {
      response = await _postJson(buildGithubProxyUri(proxyUrl, path), body);
    } on TimeoutException {
      throw const GithubAuthException(
        'GitHub sign-in timed out. Check your connection and try again.',
        code: 'network_error',
      );
    } catch (_) {
      throw const GithubAuthException(
        'Could not reach GitHub sign-in. Check your connection and try again.',
        code: 'network_error',
      );
    }
    return parseGithubTokens(_parseJsonObject(response.body), response.statusCode);
  }

  /// Exchanges an authorization code via the auth proxy (holds the secret).
  Future<GithubTokens> exchangeCode({
    required String proxyUrl,
    required String code,
    required String codeVerifier,
    String repositoryId = '',
  }) {
    return _proxyPost(proxyUrl, '/exchange', {
      'code': code,
      'code_verifier': codeVerifier,
      'redirect_uri': kGithubRedirectUri,
      if (repositoryId.trim().isNotEmpty) 'repository_id': repositoryId.trim(),
    });
  }

  /// Refreshes through the proxy when configured; otherwise falls back to
  /// GitHub directly, which works for legacy device-flow tokens (they do
  /// not need a client secret to refresh).
  Future<GithubTokens> refresh({
    required String proxyUrl,
    required String clientId,
    required String refreshToken,
  }) async {
    if (proxyUrl.trim().isNotEmpty) {
      return _proxyPost(proxyUrl, '/refresh', {
        'refresh_token': refreshToken,
      });
    }
    final response = await (_httpClient == null
            ? http.post(
                Uri.parse(kGithubTokenEndpoint),
                headers: const {'Accept': 'application/json'},
                body: {
                  'client_id': clientId,
                  'grant_type': 'refresh_token',
                  'refresh_token': refreshToken,
                },
              )
            : _httpClient.post(
                Uri.parse(kGithubTokenEndpoint),
                headers: const {'Accept': 'application/json'},
                body: {
                  'client_id': clientId,
                  'grant_type': 'refresh_token',
                  'refresh_token': refreshToken,
                },
              ))
        .timeout(const Duration(seconds: 30));
    return parseGithubTokens(_parseJsonObject(response.body), response.statusCode);
  }
}
