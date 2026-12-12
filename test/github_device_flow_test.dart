import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oc_console/github_device_flow.dart';

void main() {
  group('GitHub device flow', () {
    test('requests a device code and parses the response', () async {
      final client = MockClient((request) async {
        expect(request.url.toString(), contains('/login/device/code'));
        expect(request.body, contains('client_id=Iv_test'));
        expect(request.body, contains('scope=offline_access'));
        return http.Response(
          jsonEncode({
            'device_code': 'device-123',
            'user_code': 'WDJB-MJHT',
            'verification_uri': 'https://github.com/login/device',
            'expires_in': 900,
            'interval': 5,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final auth = await requestDeviceAuthorization(
        clientId: 'Iv_test',
        scope: 'offline_access',
        client: client,
      );

      expect(auth.userCode, 'WDJB-MJHT');
      expect(auth.deviceCode, 'device-123');
      expect(auth.expiresIn, 900);
      expect(auth.interval, 5);
    });

    test('polls through authorization_pending until success', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.body, contains('grant_type='));
        expect(request.body, contains('device_code=device-123'));
        if (calls == 1) {
          return http.Response(
            jsonEncode({'error': 'authorization_pending'}),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'access_token': 'ghu_test',
            'refresh_token': 'ghr_test',
            'expires_in': 28800,
            'token_type': 'bearer',
          }),
          200,
        );
      });

      const auth = DeviceAuthorization(
        deviceCode: 'device-123',
        userCode: 'WDJB-MJHT',
        verificationUri: 'https://github.com/login/device',
        expiresIn: 900,
        interval: 0,
      );

      final result = await pollDeviceToken(
        clientId: 'Iv_test',
        authorization: auth,
        isCancelled: () => false,
        client: client,
      );

      expect(result.accessToken, 'ghu_test');
      expect(result.refreshToken, 'ghr_test');
      expect(result.expiresIn, 28800);
      expect(calls, 2);
    });

    test('surfaces access_denied', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode({'error': 'access_denied'}),
          200,
        );
      });

      const auth = DeviceAuthorization(
        deviceCode: 'device-123',
        userCode: 'WDJB-MJHT',
        verificationUri: 'https://github.com/login/device',
        expiresIn: 900,
        interval: 0,
      );

      await expectLater(
        pollDeviceToken(
          clientId: 'Iv_test',
          authorization: auth,
          isCancelled: () => false,
          client: client,
        ),
        throwsA(
          isA<DeviceFlowException>().having(
            (e) => e.code,
            'code',
            'access_denied',
          ),
        ),
      );
    });

    test('refreshes an access token', () async {
      final client = MockClient((request) async {
        expect(request.body, contains('grant_type=refresh_token'));
        expect(request.body, contains('refresh_token=ghr_old'));
        return http.Response(
          jsonEncode({
            'access_token': 'ghu_new',
            'refresh_token': 'ghr_new',
            'expires_in': 28800,
          }),
          200,
        );
      });

      final result = await refreshDeviceToken(
        clientId: 'Iv_test',
        refreshToken: 'ghr_old',
        client: client,
      );

      expect(result.accessToken, 'ghu_new');
      expect(result.refreshToken, 'ghr_new');
    });
  });
}
