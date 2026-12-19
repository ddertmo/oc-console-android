import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('parseRemotePairLink', () {
    test('parses the printed link line', () {
      final parsed = parseRemotePairLink(
        'https://abc.opentunnel.xyz/auth/connect/akUadeq4_h6e1DtXQcRDIA',
      );
      expect(parsed, isNotNull);
      expect(parsed!.baseUrl, 'https://abc.opentunnel.xyz');
      expect(parsed.code, 'akUadeq4_h6e1DtXQcRDIA');
    });

    test('finds the link inside surrounding pasted text', () {
      final parsed = parseRemotePairLink(
        'Open this link:\nhttp://127.0.0.1:49374/auth/connect/code123\nthanks',
      );
      expect(parsed!.baseUrl, 'http://127.0.0.1:49374');
      expect(parsed.code, 'code123');
    });

    test('parses QR JSON and prefers a non-loopback URL', () {
      final parsed = parseRemotePairLink(
        '{"code":"xyz789","urls":["http://127.0.0.1:49374",'
        '"https://tunnel.example.com"]}',
      );
      expect(parsed!.baseUrl, 'https://tunnel.example.com');
      expect(parsed.code, 'xyz789');
    });

    test('falls back to a loopback-only QR payload', () {
      final parsed = parseRemotePairLink(
        '{"code":"abc","urls":["http://localhost:49374"]}',
      );
      expect(parsed!.baseUrl, 'http://localhost:49374');
    });

    test('rejects garbage and empty input', () {
      expect(parseRemotePairLink('not a link'), isNull);
      expect(parseRemotePairLink(''), isNull);
      expect(parseRemotePairLink('{"code":"x"}'), isNull);
    });
  });

  group('remoteBasicAuthHeader', () {
    test('is Basic opencode:<token>', () {
      expect(
        remoteBasicAuthHeader('tok123'),
        'Basic ${base64Encode(utf8.encode('opencode:tok123'))}',
      );
    });
  });

  group('parseRemoteSessions', () {
    test('reads {data:[...]}, titles, dirs, newest first', () {
      final sessions = parseRemoteSessions({
        'data': [
          {
            'id': 'ses_old',
            'time': {'created': 100, 'updated': 200},
            'location': {'directory': '/vm/sonora'},
          },
          {
            'id': 'ses_new',
            'title': 'Fix lyrics',
            'time': {'created': 300, 'updated': 900},
            'location': {'directory': '/vm/app'},
          },
          'junk',
          {'time': {}},
        ],
      });
      expect(sessions.length, 2);
      expect(sessions.first.id, 'ses_new');
      expect(sessions.first.title, 'Fix lyrics');
      expect(sessions.first.directory, '/vm/app');
      expect(sessions[1].title, 'Untitled session');
      expect(sessions[1].updatedMs, 200);
    });

    test('empty on junk', () {
      expect(parseRemoteSessions(null), isEmpty);
      expect(parseRemoteSessions({'data': 'x'}), isEmpty);
    });
  });

  group('parseRemoteMessages', () {
    test('oldest first; user text + assistant text parts only', () {
      final messages = parseRemoteMessages({
        'data': [
          {
            'id': 'msg_idle',
            'type': 'idle',
            'outcome': 'succeeded',
          },
          {
            'id': 'msg_a1',
            'type': 'assistant',
            'time': {'created': 10, 'completed': 20},
            'content': [
              {'type': 'reasoning', 'text': 'thinking…'},
              {'type': 'text', 'text': 'pong'},
            ],
          },
          {
            'id': 'msg_u1',
            'type': 'user',
            'time': {'created': 5},
            'text': 'Say exactly: pong',
          },
        ],
      });
      expect(messages.length, 2);
      expect(messages[0].mine, isTrue);
      expect(messages[0].text, 'Say exactly: pong');
      expect(messages[1].mine, isFalse);
      expect(messages[1].text, 'pong');
    });
  });

  group('remoteCompletedAssistantId', () {
    test('returns newest completed assistant id', () {
      expect(
        remoteCompletedAssistantId({
          'data': [
            {
              'id': 'msg_a2',
              'type': 'assistant',
              'time': {'created': 30},
            },
            {
              'id': 'msg_a1',
              'type': 'assistant',
              'time': {'created': 10, 'completed': 20},
            },
          ],
        }),
        'msg_a1',
      );
    });

    test('empty when nothing completed', () {
      expect(
        remoteCompletedAssistantId({
          'data': [
            {
              'id': 'msg_a2',
              'type': 'assistant',
              'time': {'created': 30},
            },
          ],
        }),
        '',
      );
      expect(remoteCompletedAssistantId(null), '');
    });
  });

  group('newPairLinkReplyBody', () {
    ({bool isMine, String body, String key}) botReply(String body, String key) =>
        (isMine: false, body: body, key: key);

    test('finds the new bot link, skipping old links and mine', () {
      final replies = [
        botReply('old https://h.example/auth/connect/oldcode1', 'id:1'),
        (isMine: true, body: 'mine https://h.example/auth/connect/minecode', key: 'id:2'),
        botReply('new https://h2.example/auth/connect/newcode2', 'id:3'),
      ];
      expect(
        newPairLinkReplyBody(replies, {'id:1'}),
        contains('newcode2'),
      );
    });

    test('null when only previously-seen links exist', () {
      final replies = [
        botReply('https://h.example/auth/connect/oldcode1', 'id:1'),
      ];
      expect(newPairLinkReplyBody(replies, {'id:1'}), isNull);
    });

    test('null when only my own message contains a link', () {
      final replies = [
        (isMine: true, body: 'https://h.example/auth/connect/x', key: 'id:9'),
      ];
      expect(newPairLinkReplyBody(replies, {}), isNull);
    });
  });
}
