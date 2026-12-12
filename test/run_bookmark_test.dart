import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('workflowRunKey', () {
    test('joins repo slug and id', () {
      expect(
        workflowRunKey('ddertmo/opencode-console', 49030761886),
        'ddertmo/opencode-console#49030761886',
      );
    });

    test('run.key matches workflowRunKey', () {
      const run = WorkflowRunInfo(
        id: 42,
        repoSlug: 'ddertmo/sonora',
        name: 'Build APK',
        title: 'Build APK',
        url: 'https://github.com/ddertmo/sonora/actions/runs/42',
      );
      expect(run.key, 'ddertmo/sonora#42');
    });
  });

  group('bookmark JSON round-trip', () {
    test('preserves every display field', () {
      final created = DateTime(2026, 12, 12, 21, 51, 7);
      final run = WorkflowRunInfo(
        id: 49030761886,
        repoSlug: 'ddertmo/opencode-console',
        name: 'OC Chat',
        title: 'OC Console Android chat',
        status: 'completed',
        conclusion: 'failure',
        branch: 'main',
        createdAt: created,
        url: 'https://github.com/ddertmo/opencode-console/actions/runs/1',
      );

      final restored = workflowRunFromBookmarkJson(
        jsonDecode(jsonEncode(workflowRunToBookmarkJson(run))),
      );

      expect(restored, isNotNull);
      expect(restored!.key, run.key);
      expect(restored.name, run.name);
      expect(restored.title, run.title);
      expect(restored.status, run.status);
      expect(restored.conclusion, run.conclusion);
      expect(restored.branch, run.branch);
      expect(restored.createdAt, created);
      expect(restored.url, run.url);
      expect(restored.isFailure, isTrue);
    });

    test('tolerates missing optional fields', () {
      final restored = workflowRunFromBookmarkJson({
        'id': 7,
        'repoSlug': 'ddertmo/sonora',
      });
      expect(restored, isNotNull);
      expect(restored!.name, 'Workflow run');
      expect(restored.conclusion, isNull);
      expect(restored.createdAt, isNull);
    });

    test('returns null for unusable input', () {
      expect(workflowRunFromBookmarkJson(null), isNull);
      expect(workflowRunFromBookmarkJson('nope'), isNull);
      expect(workflowRunFromBookmarkJson({'repoSlug': 'a/b'}), isNull);
      expect(workflowRunFromBookmarkJson({'id': 1}), isNull);
    });
  });
}
