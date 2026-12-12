import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oc_console/github_auth.dart';

void main() {
  group('GitHub browser sign-in', () {
    test('proxy URI joins base and path without duplicate slashes', () {
      expect(
        buildGithubProxyUri('https://proxy.example.com/', '/exchange').toString(),
        'https://proxy.example.com/exchange',
      );
      expect(
        buildGithubProxyUri('https://proxy.example.com', '/refresh').toString(),
        'https://proxy.example.com/refresh',
      );
    });

    test('parses token response with refresh token and expiry', () {
      final tokens = parseGithubTokens(
        {
          'access_token': 'ghu_test',
          'refresh_token': 'ghr_test',
          'expires_in': 28800,
          'token_type': 'bearer',
        },
        200,
      );
      expect(tokens.accessToken, 'ghu_test');
      expect(tokens.refreshToken, 'ghr_test');
      expect(tokens.expiresInSeconds, 28800);
    });

    test('maps access_denied to a friendly message', () {
      expectLater(
        () async => parseGithubTokens({'error': 'access_denied'}, 200),
        throwsA(
          isA<GithubAuthException>().having(
            (e) => e.code,
            'code',
            'access_denied',
          ),
        ),
      );
    });

    test('exchange sends code + verifier to the proxy, never a secret', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'access_token': 'ghu_test',
            'refresh_token': 'ghr_test',
            'expires_in': 28800,
          }),
          200,
        );
      });

      final service = GithubAuthService(httpClient: client);
      final tokens = await service.exchangeCode(
        proxyUrl: 'https://proxy.example.com/',
        code: 'auth-code-123',
        codeVerifier: 'verifier-456',
        repositoryId: '1492942458',
      );

      expect(tokens.accessToken, 'ghu_test');
      expect(captured.url.toString(), 'https://proxy.example.com/exchange');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['code'], 'auth-code-123');
      expect(body['code_verifier'], 'verifier-456');
      expect(body['redirect_uri'], kGithubRedirectUri);
      expect(body['repository_id'], '1492942458');
      expect(body.containsKey('client_secret'), isFalse);
      expect(body.containsKey('client_id'), isFalse);
    });

    test('refresh goes through the proxy when configured', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({'access_token': 'ghu_new', 'expires_in': 28800}),
          200,
        );
      });

      final service = GithubAuthService(httpClient: client);
      final tokens = await service.refresh(
        proxyUrl: 'https://proxy.example.com',
        clientId: 'Iv_test',
        refreshToken: 'ghr_old',
      );

      expect(tokens.accessToken, 'ghu_new');
      expect(captured.url.toString(), 'https://proxy.example.com/refresh');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['refresh_token'], 'ghr_old');
      expect(body.containsKey('client_secret'), isFalse);
    });
  });
}
