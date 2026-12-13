import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('visibleChatChannels', () {
    final options = [
      (number: 1, title: 'Console'),
      (number: 2, title: 'Sonora chat'),
      (number: 3, title: 'Android chat'),
    ];

    test('keeps only channels that are not hidden, in order', () {
      expect(
        visibleChatChannels(options, const {2}).map((o) => o.number).toList(),
        [1, 3],
      );
    });

    test('returns an empty list when everything is hidden', () {
      expect(visibleChatChannels(options, const {1, 2, 3}), isEmpty);
    });

    test('a hidden current channel is never re-inserted by the UI fallback', () {
      final visible = visibleChatChannels(options, const {1});
      expect(visible.any((o) => o.number == 1), isFalse);
      expect(visible.first.number, 2);
    });
  });

  group('nextChatChannelAfterRemoval', () {
    final options = [
      (number: 1, title: 'One'),
      (number: 2, title: 'Two'),
      (number: 3, title: 'Three'),
    ];

    test('prefers the following channel', () {
      expect(
        nextChatChannelAfterRemoval(options, 1)?.number,
        2,
      );
    });

    test('falls back to the previous channel for the last item', () {
      expect(
        nextChatChannelAfterRemoval(options, 3)?.number,
        2,
      );
    });

    test('returns null when no channel remains', () {
      expect(nextChatChannelAfterRemoval(const [], 1), isNull);
    });
  });

  group('buildOutgoingComment', () {
    String chat() => buildOutgoingComment(
          text: 'hello',
          isChat: true,
          commandPrefix: '/oc',
          buildSlug: 'ddertmo/sonora',
          projectType: 'android',
          buildWorkflow: 'build-apk.yml',
          releaseTag: 'apk-latest',
          apkAsset: 'Sonora-latest.apk',
        );

    String task() => buildOutgoingComment(
          text: 'fix the player',
          isChat: false,
          commandPrefix: '/oc',
          buildSlug: 'ddertmo/sonora',
          projectType: 'android',
          buildWorkflow: 'build-apk.yml',
          releaseTag: 'apk-latest',
          apkAsset: 'Sonora-latest.apk',
        );

    test('chat output matches what _send posts exactly', () {
      expect(
        chat(),
        '/oc [CHAT] \nhello\n\n_Sent from OC Console on Android._\n',
      );
    });

    test('task output carries the Build repo and release lines', () {
      final body = task();
      expect(body, startsWith('/oc \nfix the player\n\n'));
      expect(body, contains('Build repo: ddertmo/sonora.'));
      expect(
        body,
        contains(
          'Release tag: apk-latest, asset: Sonora-latest.apk.',
        ),
      );
      expect(body, endsWith('_Sent from OC Console on Android._\n'));
    });

    test('screenshots are appended only when present', () {
      expect(task(), isNot(contains('Screenshots:')));
      final withImages = buildOutgoingComment(
        text: 'fix it',
        isChat: false,
        commandPrefix: '/oc',
        buildSlug: 'ddertmo/sonora',
        projectType: 'android',
        buildWorkflow: 'build-apk.yml',
        releaseTag: 'apk-latest',
        apkAsset: 'Sonora-latest.apk',
        imageUrls: const ['https://example.com/1.png'],
      );
      expect(
        withImages,
        contains('Screenshots:\nhttps://example.com/1.png\n'),
      );
    });
  });
}
