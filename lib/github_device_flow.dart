import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// GitHub OAuth 2.0 Device Authorization Grant (RFC 8628) client.
///
/// Used with a GitHub App client ID (recommended, least-privilege
/// permissions) or an OAuth App client ID. No client secret is involved:
/// device-flow tokens can be refreshed with the client ID + refresh token
/// only. See https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
class DeviceAuthorization {
  const DeviceAuthorization({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;
}

class DeviceTokenResult {
  const DeviceTokenResult({
    required this.accessToken,
    this.refreshToken,
    this.expiresIn,
    this.refreshExpiresIn,
  });

  final String accessToken;
  final String? refreshToken;
  final int? expiresIn;
  final int? refreshExpiresIn;
}

class DeviceFlowException implements Exception {
  const DeviceFlowException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class DeviceFlowCancelled extends DeviceFlowException {
  const DeviceFlowCancelled() : super('Authorization cancelled.');
}

Map<String, dynamic> _parseBody(String body) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return const {};
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
  } catch (_) {
    // Fall through to form-encoded parsing.
  }
  try {
    return Uri.splitQueryString(trimmed);
  } catch (_) {
    return const {};
  }
}

Future<http.Response> _post(
  Uri url,
  Map<String, String> body, {
  http.Client? client,
}) {
  final headers = const {'Accept': 'application/json'};
  final future = client == null
      ? http.post(url, headers: headers, body: body)
      : client.post(url, headers: headers, body: body);
  return future.timeout(const Duration(seconds: 30));
}

int _intValue(dynamic value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

String? _stringValue(Map<String, dynamic> map, String key) {
  final value = map[key];
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

/// Step 1: ask GitHub for a one-time user code.
Future<DeviceAuthorization> requestDeviceAuthorization({
  required String clientId,
  String scope = '',
  http.Client? client,
}) async {
  final response = await _post(
    Uri.parse('https://github.com/login/device/code'),
    {
      'client_id': clientId,
      if (scope.trim().isNotEmpty) 'scope': scope.trim(),
    },
    client: client,
  );

  final data = _parseBody(response.body);
  final deviceCode = _stringValue(data, 'device_code');
  final userCode = _stringValue(data, 'user_code');
  if (response.statusCode != 200 || deviceCode == null || userCode == null) {
    final description = _stringValue(data, 'error_description') ??
        _stringValue(data, 'message') ??
        _stringValue(data, 'error');
    if (_stringValue(data, 'error') == 'device_flow_disabled') {
      throw const DeviceFlowException(
        'Device flow is not enabled for this GitHub App yet. '
        'Enable it in the app settings (see README).',
        code: 'device_flow_disabled',
      );
    }
    throw DeviceFlowException(
      description ?? 'GitHub could not start authorization '
          '(${response.statusCode}). Please try again.',
      code: _stringValue(data, 'error'),
    );
  }

  return DeviceAuthorization(
    deviceCode: deviceCode,
    userCode: userCode,
    verificationUri:
        _stringValue(data, 'verification_uri') ?? 'https://github.com/login/device',
    expiresIn: _intValue(data['expires_in'], 900),
    interval: _intValue(data['interval'], 5),
  );
}

Future<void> _delaySeconds(int seconds, bool Function() isCancelled) async {
  for (var i = 0; i < seconds; i++) {
    if (isCancelled()) throw const DeviceFlowCancelled();
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  if (isCancelled()) throw const DeviceFlowCancelled();
}

/// Step 2: poll until the user authorizes, denies, or the code expires.
Future<DeviceTokenResult> pollDeviceToken({
  required String clientId,
  required DeviceAuthorization authorization,
  String repositoryId = '',
  required bool Function() isCancelled,
  http.Client? client,
}) async {
  var interval = authorization.interval < 1 ? 1 : authorization.interval;
  final deadline = DateTime.now().add(
    Duration(seconds: authorization.expiresIn),
  );
  var networkFailures = 0;

  while (DateTime.now().isBefore(deadline)) {
    if (isCancelled()) throw const DeviceFlowCancelled();
    await _delaySeconds(interval, isCancelled);

    final Map<String, dynamic> data;
    try {
      final response = await _post(
        Uri.parse('https://github.com/login/oauth/access_token'),
        {
          'client_id': clientId,
          'device_code': authorization.deviceCode,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          if (repositoryId.trim().isNotEmpty)
            'repository_id': repositoryId.trim(),
        },
        client: client,
      );
      data = _parseBody(response.body);
      networkFailures = 0;
    } catch (e) {
      if (e is DeviceFlowException) rethrow;
      networkFailures++;
      if (networkFailures >= 5) {
        throw DeviceFlowException(
          'Could not reach GitHub. Check your connection and try again.',
          code: 'network_error',
        );
      }
      continue;
    }

    final accessToken = _stringValue(data, 'access_token');
    if (accessToken != null) {
      return DeviceTokenResult(
        accessToken: accessToken,
        refreshToken: _stringValue(data, 'refresh_token'),
        expiresIn: data.containsKey('expires_in')
            ? _intValue(data['expires_in'], 0)
            : null,
        refreshExpiresIn: data.containsKey('refresh_token_expires_in')
            ? _intValue(data['refresh_token_expires_in'], 0)
            : null,
      );
    }

    final error = _stringValue(data, 'error') ?? 'unknown_error';
    switch (error) {
      case 'authorization_pending':
        continue;
      case 'slow_down':
        // GitHub adds 5 seconds; respect a server-provided interval if any.
        final serverInterval = _intValue(data['interval'], 0);
        interval = serverInterval > interval ? serverInterval : interval + 5;
        continue;
      case 'access_denied':
        throw const DeviceFlowException(
          'GitHub authorization was denied. Tap “Try again” to start over.',
          code: 'access_denied',
        );
      case 'expired_token':
        throw const DeviceFlowException(
          'That authorization code expired (15 minutes). '
          'Tap “Try again” for a new code.',
          code: 'expired_token',
        );
      case 'device_flow_disabled':
        throw const DeviceFlowException(
          'Device flow is not enabled for this GitHub App yet. '
          'Enable it in the app settings (see README).',
          code: 'device_flow_disabled',
        );
      case 'incorrect_client_credentials':
        throw const DeviceFlowException(
          'GitHub rejected the app client ID. '
          'Check the GITHUB_DEVICE_CLIENT_ID setting (see README).',
          code: 'incorrect_client_credentials',
        );
      case 'incorrect_device_code':
      case 'bad_verification_code':
        throw const DeviceFlowException(
          'This authorization code is no longer valid. '
          'Tap “Try again” for a new code.',
          code: error,
        );
      default:
        final description =
            _stringValue(data, 'error_description') ?? error;
        throw DeviceFlowException(
          'GitHub authorization failed: $description',
          code: error,
        );
    }
  }

  throw const DeviceFlowException(
    'That authorization code expired (15 minutes). '
    'Tap “Try again” for a new code.',
    code: 'expired_token',
  );
}

/// Exchange a refresh token for a fresh access token.
///
/// Tokens created through the device flow do not need a client secret here.
Future<DeviceTokenResult> refreshDeviceToken({
  required String clientId,
  required String refreshToken,
  http.Client? client,
}) async {
  final response = await _post(
    Uri.parse('https://github.com/login/oauth/access_token'),
    {
      'client_id': clientId,
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
    },
    client: client,
  );

  final data = _parseBody(response.body);
  final accessToken = _stringValue(data, 'access_token');
  if (response.statusCode != 200 || accessToken == null) {
    final description = _stringValue(data, 'error_description') ??
        _stringValue(data, 'error') ??
        'token refresh failed';
    throw DeviceFlowException(
      'GitHub session could not be refreshed: $description',
      code: _stringValue(data, 'error'),
    );
  }

  return DeviceTokenResult(
    accessToken: accessToken,
    refreshToken: _stringValue(data, 'refresh_token'),
    expiresIn: data.containsKey('expires_in')
        ? _intValue(data['expires_in'], 0)
        : null,
    refreshExpiresIn: data.containsKey('refresh_token_expires_in')
        ? _intValue(data['refresh_token_expires_in'], 0)
        : null,
  );
}
