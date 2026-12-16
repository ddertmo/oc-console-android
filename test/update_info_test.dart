import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('updateChangesFromInfo', () {
    test('parses a list of changes, trimming and dropping blanks/null', () {
      expect(
        updateChangesFromInfo({
          'changes': [' Fix A ', '', 'Fix B', null, '  '],
        }),
        ['Fix A', 'Fix B'],
      );
    });

    test('accepts a single string as one change', () {
      expect(
        updateChangesFromInfo({'changes': ' Bug fixes and improvements. '}),
        ['Bug fixes and improvements.'],
      );
    });

    test('is tolerant of missing or wrong-typed fields', () {
      expect(updateChangesFromInfo({}), isEmpty);
      expect(updateChangesFromInfo({'changes': null}), isEmpty);
      expect(updateChangesFromInfo({'changes': 42}), isEmpty);
      expect(updateChangesFromInfo({'changes': [1, '', ' x ', null]}), [
        '1',
        'x',
      ]);
    });
  });

  group('formatUpdatePublishedAt', () {
    test('formats a UTC ISO timestamp', () {
      expect(
        formatUpdatePublishedAt({'published_at': '2026-12-16T14:30:00Z'}),
        'Dec 16, 2026 at 14:30 UTC',
      );
    });

    test('converts a non-UTC offset to UTC', () {
      expect(
        formatUpdatePublishedAt({'published_at': '2026-12-16T16:30:00+02:00'}),
        'Dec 16, 2026 at 14:30 UTC',
      );
    });

    test('returns null for missing, null or garbage values', () {
      expect(formatUpdatePublishedAt({}), isNull);
      expect(formatUpdatePublishedAt({'published_at': null}), isNull);
      expect(formatUpdatePublishedAt({'published_at': 'garbage'}), isNull);
    });
  });

  group('formatUpdateSizeLabel', () {
    test('returns empty for missing or non-positive sizes', () {
      expect(formatUpdateSizeLabel(0), '');
      expect(formatUpdateSizeLabel(-5), '');
    });

    test('formats bytes, KB and MB', () {
      expect(formatUpdateSizeLabel(512), '512 B');
      expect(formatUpdateSizeLabel(1536), '1.5 KB');
      expect(formatUpdateSizeLabel(1048576), '1.0 MB');
      expect(formatUpdateSizeLabel(12582912), '12.0 MB');
    });
  });

  group('shouldReuseDownloadedApk', () {
    bool reuse({
      int? saved = 123,
      int remote = 123,
      bool exists = true,
      int actual = 500,
      int expected = 500,
      bool sha = true,
    }) {
      return shouldReuseDownloadedApk(
        savedVersionCode: saved,
        remoteVersionCode: remote,
        fileExists: exists,
        actualSize: actual,
        expectedSize: expected,
        shaMatches: sha,
      );
    }

    test('true when file is verified for the same version', () {
      expect(reuse(), isTrue);
    });

    test('false for wrong/missing saved or remote code', () {
      expect(reuse(saved: null), isFalse);
      expect(reuse(saved: 122), isFalse);
      expect(reuse(remote: 0, saved: 0), isFalse);
    });

    test('false when the file is gone or fails verification', () {
      expect(reuse(exists: false), isFalse);
      expect(reuse(actual: 400), isFalse);
      expect(reuse(sha: false), isFalse);
    });

    test('size is only enforced when published', () {
      expect(reuse(expected: 0, actual: 400), isTrue);
    });
  });

  group('shouldAutoShowUpdatePage', () {
    test('opens once for a newer, unseen version code', () {
      expect(
        shouldAutoShowUpdatePage(
          remoteCode: 42,
          currentCode: 40,
          lastAutoShownCode: null,
        ),
        isTrue,
      );
    });

    test('never auto-opens the same version code again', () {
      expect(
        shouldAutoShowUpdatePage(
          remoteCode: 42,
          currentCode: 40,
          lastAutoShownCode: 42,
        ),
        isFalse,
      );
    });

    test('does not open for an older, equal, or missing version code', () {
      expect(
        shouldAutoShowUpdatePage(
          remoteCode: 40,
          currentCode: 40,
          lastAutoShownCode: null,
        ),
        isFalse,
      );
      expect(
        shouldAutoShowUpdatePage(
          remoteCode: 39,
          currentCode: 40,
          lastAutoShownCode: null,
        ),
        isFalse,
      );
      expect(
        shouldAutoShowUpdatePage(
          remoteCode: 0,
          currentCode: 0,
          lastAutoShownCode: null,
        ),
        isFalse,
      );
    });
  });
}
