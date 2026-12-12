import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('parseWorkflowRun', () {
    test('parses a failed run (the red inbox rows)', () {
      final run = parseWorkflowRun({
        'id': 123,
        'name': 'OC Chat',
        'display_title': 'OC Chat workflow run failed for main branch',
        'status': 'completed',
        'conclusion': 'failure',
        'head_branch': 'main',
        'created_at': '2026-12-12T10:00:00Z',
        'html_url':
            'https://github.com/ddertmo/opencode-console/actions/runs/123',
      }, 'ddertmo/opencode-console');

      expect(run, isNotNull);
      expect(run!.id, 123);
      expect(run.repoSlug, 'ddertmo/opencode-console');
      expect(run.name, 'OC Chat');
      expect(run.title, contains('failed'));
      expect(run.isFailure, isTrue);
      expect(run.isSuccess, isFalse);
      expect(run.isRunning, isFalse);
      expect(run.branch, 'main');
      expect(workflowStateLabel(run.status, run.conclusion), 'Failed');
    });

    test('parses a running run', () {
      final run = parseWorkflowRun({
        'id': 124,
        'name': 'OpenCode Console',
        'status': 'in_progress',
        'conclusion': null,
      }, 'ddertmo/opencode-console');

      expect(run, isNotNull);
      expect(run!.isRunning, isTrue);
      expect(run.conclusion, isNull);
      // Title falls back to the workflow name without a display_title.
      expect(run.title, 'OpenCode Console');
      expect(workflowStateLabel(run.status, run.conclusion), 'Running');
    });

    test('parses a successful run', () {
      final run = parseWorkflowRun({
        'id': 125,
        'name': 'Build APK',
        'display_title': 'Build APK',
        'status': 'completed',
        'conclusion': 'success',
      }, 'ddertmo/sonora');

      expect(run!.isSuccess, isTrue);
      expect(run.isFailure, isFalse);
      expect(workflowStateLabel(run.status, run.conclusion), 'Success');
    });

    test('rejects unusable entries', () {
      expect(parseWorkflowRun(null, 'ddertmo/sonora'), isNull);
      expect(parseWorkflowRun('nope', 'ddertmo/sonora'), isNull);
      expect(parseWorkflowRun({'name': 'x'}, 'ddertmo/sonora'), isNull);
    });
  });

  group('workflowStateLabel', () {
    test('unknown status stays unknown', () {
      expect(workflowStateLabel('', null), 'Unknown');
    });
  });

  group('parseWorkflowRunUrl', () {
    test('extracts slug and id from a run link', () {
      final parsed = parseWorkflowRunUrl(
        'https://github.com/ddertmo/sonora/actions/runs/987',
      );
      expect(parsed, isNotNull);
      expect(parsed!.slug, 'ddertmo/sonora');
      expect(parsed.id, 987);
    });

    test('returns null for non-run links', () {
      expect(
        parseWorkflowRunUrl('https://github.com/ddertmo/sonora/pull/4'),
        isNull,
      );
      expect(parseWorkflowRunUrl('not a url'), isNull);
    });
  });

  group('parseRunJobs', () {
    test('parses jobs and steps with conclusions', () {
      final jobs = parseRunJobs({
        'jobs': [
          {
            'name': 'task',
            'status': 'completed',
            'conclusion': 'failure',
            'steps': [
              {
                'name': 'Plan task',
                'status': 'completed',
                'conclusion': 'success',
              },
              {
                'name': 'Build task',
                'status': 'completed',
                'conclusion': 'failure',
              },
            ],
          },
        ],
      });

      expect(jobs, hasLength(1));
      expect(jobs.first.name, 'task');
      expect(jobs.first.conclusion, 'failure');
      expect(jobs.first.steps, hasLength(2));
      expect(jobs.first.steps.first.name, 'Plan task');
      expect(jobs.first.steps.last.conclusion, 'failure');
    });

    test('returns empty for unexpected payloads', () {
      expect(parseRunJobs(null), isEmpty);
      expect(parseRunJobs({'no_jobs': true}), isEmpty);
      expect(parseRunJobs({'jobs': 'nope'}), isEmpty);
    });
  });
}
