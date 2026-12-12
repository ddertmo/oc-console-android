import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('extractTaskPrompt', () {
    test('extracts the block between TASK markers', () {
      const body = '''
💬 **Assistant**

The play button overlaps the progress bar in your screenshot.

---TASK---
Fix the player screen: the play button overlaps the progress bar at the bottom. Move it above the seek bar with 16px padding.
Build repo: ddertmo/sonora
---END TASK---
''';
      expect(
        extractTaskPrompt(body),
        contains('play button overlaps the progress bar'),
      );
      expect(extractTaskPrompt(body), contains('Build repo: ddertmo/sonora'));
    });

    test('returns null when there is no task block', () {
      expect(extractTaskPrompt('Just a friendly answer.'), isNull);
      expect(extractTaskPrompt('---TASK---\n\n---END TASK---'), isNull);
    });
  });

  group('detectExplicitBuildRepo', () {
    test('finds an explicit Build repo slug', () {
      expect(
        detectExplicitBuildRepo('fix this\nBuild repo: ddertmo/oc-console-android.'),
        'ddertmo/oc-console-android',
      );
    });

    test('is case-insensitive on the label', () {
      expect(
        detectExplicitBuildRepo('work in build repo: SomeOne/My-App please'),
        'SomeOne/My-App',
      );
    });

    test('returns null without an explicit mention', () {
      expect(detectExplicitBuildRepo('fix the bug in the player'), isNull);
      expect(detectExplicitBuildRepo('work on ddertmo/sonora please'), isNull);
    });
  });
}
