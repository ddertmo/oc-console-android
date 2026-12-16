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

  group('reply classification (no more error chat)', () {
    test('a chat marker must lead the body', () {
      expect(replyBodyIsChat('💬 here is the fix'), isTrue);
      expect(replyBodyIsChat('/oc [CHAT] \nhello'), isTrue);
      expect(replyBodyIsChat('[CHAT] hi'), isTrue);
      // A failed task reply that merely quotes [CHAT] is not a chat reply.
      expect(replyBodyIsChat('❌ failed to build [CHAT] reply'), isFalse);
    });

    test('a failure must be a strong marker or lead the body', () {
      expect(replyBodyIsFailed('❌ build failed'), isTrue);
      expect(replyBodyIsFailed('Failed: could not merge'), isTrue);
      // A success reply saying it fixed failed tests is not red/Failed.
      expect(replyBodyIsFailed('✅ fixed the failed tests'), isFalse);
    });
  });

  group('chat live preview picker', () {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    ({String body, bool isMine, DateTime? created}) row(
      String body, {
      bool isMine = false,
      DateTime? created,
    }) => (
      body: body,
      isMine: isMine,
      created: created ?? now,
    );

    test('skips a newest failed task reply, shows the older chat reply', () {
      final replies = [
        row('❌ failed build that quotes [CHAT]'),
        row('💬 the real assistant answer'),
      ];
      expect(
        chatPreviewReplyIndex(replies, awaiting: false, now: now),
        1,
      );
    });

    test('falls back to a pending ack when no chat reply exists yet', () {
      expect(
        chatPreviewReplyIndex([row('Working on it…')], awaiting: true, now: now),
        0,
      );
    });

    test('hides a stale chat reply when nothing is pending', () {
      final replies = [
        row('💬 old answer', created: now.subtract(const Duration(hours: 3))),
      ];
      expect(
        chatPreviewReplyIndex(replies, awaiting: false, now: now),
        -1,
      );
    });

    test('shows a recent chat reply when nothing is pending', () {
      final replies = [
        row('💬 fresh answer', created: now.subtract(const Duration(minutes: 5))),
      ];
      expect(
        chatPreviewReplyIndex(replies, awaiting: false, now: now),
        0,
      );
    });
  });

  group('working banner liveness', () {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    ({String body, bool isMine, DateTime? created}) row(
      String body, {
      bool isMine = false,
      DateTime? created,
    }) => (
      body: body,
      isMine: isMine,
      created: created ?? now,
    );

    test('true only for a newest bot ack', () {
      expect(isLatestReplyWorking([row('Working on it…')], now: now), isTrue);
    });

    test('false when the newest bot reply is done or failed', () {
      expect(
        isLatestReplyWorking([
          row('✅ Done — merged'),
          row('Working on it…'),
        ], now: now),
        isFalse,
      );
      expect(
        isLatestReplyWorking([
          row('❌ Failed to build'),
          row('Working on it…'),
        ], now: now),
        isFalse,
      );
    });

    test('false when the newest bot reply is a finished chat reply', () {
      expect(
        isLatestReplyWorking([
          row('💬 all done, see the PR'),
          row('Working on it…'),
        ], now: now),
        isFalse,
      );
    });

    test('a fresh ack is still working', () {
      expect(
        isLatestReplyWorking([
          row(
            'Working on it…',
            created: now.subtract(const Duration(minutes: 5)),
          ),
        ], now: now),
        isTrue,
      );
    });

    test('an ack at 5h59m is still working', () {
      expect(
        isLatestReplyWorking([
          row(
            'Working on it…',
            created: now.subtract(const Duration(hours: 5, minutes: 59)),
          ),
        ], now: now),
        isTrue,
      );
    });

    test('an ack at 6h01m is no longer working', () {
      expect(
        isLatestReplyWorking([
          row(
            'Working on it…',
            created: now.subtract(const Duration(hours: 6, minutes: 1)),
          ),
        ], now: now),
        isFalse,
      );
    });

    test('a done reply after an ack is never working, at any age', () {
      expect(
        isLatestReplyWorking([
          row('✅ Done — merged'),
          row('Working on it…', created: now.subtract(const Duration(days: 2))),
        ], now: now),
        isFalse,
      );
    });
  });

  group('stale ack card label', () {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    ({String body, bool isMine, DateTime? created}) row(
      String body, {
      bool isMine = false,
      DateTime? created,
    }) => (
      body: body,
      isMine: isMine,
      created: created ?? now,
    );

    test('a newest ack older than 6h with no result is stale', () {
      final replies = [
        row(
          'Working on it…',
          created: now.subtract(const Duration(hours: 6, minutes: 1)),
        ),
        row('/oc Fix it', isMine: true),
      ];
      expect(replyIsStaleAckAt(replies, 0, now: now), isTrue);
    });

    test('an ack with a newer result is not stale at any age', () {
      final replies = [
        row('✅ Done — merged'),
        row('Working on it…', created: now.subtract(const Duration(days: 2))),
      ];
      expect(replyIsStaleAckAt(replies, 1, now: now), isFalse);
    });
  });
}
