import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

WorkflowRunInfo _run(String repoSlug) => WorkflowRunInfo(
  id: 1,
  repoSlug: repoSlug,
  name: 'Build',
  title: 'Build',
);

WorkflowRunInfo _runWithStatus(
  String repoSlug, {
  required String status,
  String? conclusion,
}) => WorkflowRunInfo(
  id: 1,
  repoSlug: repoSlug,
  name: 'Build',
  title: 'Build',
  status: status,
  conclusion: conclusion,
);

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

    test('a skipped sibling run is neither success nor failure', () {
      // Every console comment triggers both workflows; for a task the chat
      // workflow completes as skipped. It must not read as "Failed".
      final run = parseWorkflowRun({
        'id': 49465501933,
        'name': 'OC Chat',
        'display_title': 'Sonora',
        'status': 'completed',
        'conclusion': 'skipped',
        'head_branch': 'main',
        'created_at': '2026-12-15T04:45:06Z',
      }, 'ddertmo/opencode-console');

      expect(run, isNotNull);
      expect(run!.isSkipped, isTrue);
      expect(run.isFailure, isFalse);
      expect(run.isSuccess, isFalse);
      expect(workflowStateLabel(run.status, run.conclusion), 'Skipped');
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

    test('skipped is labelled Skipped, not Failed', () {
      expect(workflowStateLabel('completed', 'skipped'), 'Skipped');
      expect(workflowStateLabel('completed', 'failure'), 'Failed');
      expect(workflowStateLabel('completed', 'cancelled'), 'Failed');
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

  group('workflowRunMatchesChat', () {
    const console = 'ddertmo/opencode-console';
    const sonora = 'ddertmo/sonora';
    const android = 'ddertmo/oc-console-android';

    test('a console run matches #1 only', () {
      final run = _run(console);
      expect(workflowRunMatchesChat(run, 1, 'Console', console), isTrue);
      expect(workflowRunMatchesChat(run, 2, 'Sonora chat', console), isFalse);
      expect(
        workflowRunMatchesChat(run, 3, 'OC Console Android chat', console),
        isFalse,
      );
    });

    test('a Sonora run matches #2 only', () {
      final run = _run(sonora);
      expect(workflowRunMatchesChat(run, 1, 'Console', console), isFalse);
      expect(workflowRunMatchesChat(run, 2, 'Sonora chat', console), isTrue);
      expect(
        workflowRunMatchesChat(run, 3, 'OC Console Android chat', console),
        isFalse,
      );
    });

    test('an OC Console Android run matches #3 only', () {
      final run = _run(android);
      expect(workflowRunMatchesChat(run, 1, 'Console', console), isFalse);
      expect(workflowRunMatchesChat(run, 2, 'Sonora chat', console), isFalse);
      expect(
        workflowRunMatchesChat(run, 3, 'OC Console Android chat', console),
        isTrue,
      );
    });

    test('checks android before the generic console in a title', () {
      expect(
        workflowRunMatchesChat(
          _run(android),
          3,
          'OC Console Android chat',
          console,
        ),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(
          _run(console),
          3,
          'OC Console Android chat',
          console,
        ),
        isFalse,
      );
    });

    test('console title variants and an empty title match #1', () {
      final run = _run(console);
      expect(
        workflowRunMatchesChat(run, 1, 'OpenCode Console', console),
        isTrue,
      );
      expect(workflowRunMatchesChat(run, 1, 'Console', console), isTrue);
      expect(workflowRunMatchesChat(run, 1, '', console), isTrue);
    });

    test('falls back to the chat number when the title has no keyword', () {
      expect(
        workflowRunMatchesChat(_run(sonora), 2, 'Renamed chat', console),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(_run(android), 3, 'Renamed chat', console),
        isTrue,
      );
    });

    test('is case-insensitive', () {
      expect(
        workflowRunMatchesChat(
          _run('DDERTMO/SONORA'),
          2,
          'SONORA CHAT',
          console,
        ),
        isTrue,
      );
    });

    test('a renamed #1 still matches console only', () {
      // A title mentioning "android" must not send chip #1 to the Android
      // repo — that was the source of runs from other chats mixing in.
      final run = _run(console);
      expect(
        workflowRunMatchesChat(
          run,
          1,
          'OpenCode Console Android migration',
          console,
        ),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(_run(android), 1, 'OpenCode Console', console),
        isFalse,
      );
    });

    test('chats outside 1/2/3 fall back to a title keyword', () {
      expect(
        workflowRunMatchesChat(_run(sonora), 7, 'Sonora chat', console),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(_run(android), 7, 'OC Console Android', console),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(_run(console), 7, 'My console', console),
        isTrue,
      );
    });

    test('unrelated repos and chats with no keyword match nothing', () {
      final other = _run('someone/else');
      for (final number in [1, 2, 3]) {
        expect(workflowRunMatchesChat(other, number, '', console), isFalse);
      }
      expect(
        workflowRunMatchesChat(_run(console), 4, 'Unnamed chat', console),
        isFalse,
      );
      expect(workflowRunMatchesChat(_run(sonora), 0, '', console), isFalse);
    });

    test('uses the passed-in console slug, not a hardcoded one', () {
      expect(
        workflowRunMatchesChat(
          _run('acme/my-console'),
          1,
          'Console',
          'acme/my-console',
        ),
        isTrue,
      );
      expect(
        workflowRunMatchesChat(_run(console), 1, 'Console', 'acme/my-console'),
        isFalse,
      );
    });
  });

  group('workflowRunMatchesFilter', () {
    const console = 'ddertmo/opencode-console';
    const sonora = 'ddertmo/sonora';

    WorkflowRunInfo run(String slug, {bool failed = false}) => _runWithStatus(
      slug,
      status: 'completed',
      conclusion: failed ? 'failure' : 'success',
    );

    test('chat + Failed excludes other chats and successful runs', () {
      bool matches(WorkflowRunInfo r) => workflowRunMatchesFilter(
        r,
        chatNumber: 1,
        chatTitle: 'Console',
        consoleSlug: console,
        statusFilter: 'failed',
      );
      expect(matches(run(console, failed: true)), isTrue);
      expect(matches(run(console)), isFalse);
      expect(matches(run(sonora, failed: true)), isFalse);
    });

    test('All chats + Failed keeps failures from every repo', () {
      bool matches(WorkflowRunInfo r) => workflowRunMatchesFilter(
        r,
        chatNumber: null,
        chatTitle: '',
        consoleSlug: console,
        statusFilter: 'failed',
      );
      expect(matches(run(sonora, failed: true)), isTrue);
      expect(matches(run(console, failed: true)), isTrue);
      expect(matches(run(sonora)), isFalse);
    });

    test('Failed filter excludes skipped sibling runs', () {
      final skipped = _runWithStatus(
        console,
        status: 'completed',
        conclusion: 'skipped',
      );
      expect(skipped.isFailure, isFalse);
      expect(
        workflowRunMatchesFilter(
          skipped,
          chatNumber: null,
          chatTitle: '',
          consoleSlug: console,
          statusFilter: 'failed',
        ),
        isFalse,
      );
      expect(
        workflowRunMatchesFilter(
          skipped,
          chatNumber: null,
          chatTitle: '',
          consoleSlug: console,
          statusFilter: 'all',
        ),
        isTrue,
      );
    });

    test('a non-failed status keeps every run of the selected chat', () {
      bool matches(WorkflowRunInfo r) => workflowRunMatchesFilter(
        r,
        chatNumber: 2,
        chatTitle: 'Sonora chat',
        consoleSlug: console,
        statusFilter: 'all',
      );
      expect(matches(run(sonora)), isTrue);
      expect(matches(run(sonora, failed: true)), isTrue);
      expect(matches(run(console)), isFalse);
    });
  });

  group('apkDownloadUrlFromReleases', () {
    Map<String, Object?> release(String tag, List<String> assets) => {
      'tag_name': tag,
      'assets': [
        for (final name in assets)
          {
            'name': name,
            'browser_download_url':
                'https://github.com/ddertmo/sonora/releases/download/$tag/$name',
          },
      ],
    };

    test('prefers the rolling -latest release APK over a newer versioned one', () {
      final url = apkDownloadUrlFromReleases([
        release('v1.2.3', ['Sonora.apk']),
        release('apk-latest', ['Sonora-latest.apk.sha256', 'Sonora-latest.apk']),
      ]);
      expect(
        url,
        'https://github.com/ddertmo/sonora/releases/download/apk-latest/'
        'Sonora-latest.apk',
      );
    });

    test('falls back to any release APK when there is no rolling tag', () {
      final url = apkDownloadUrlFromReleases([
        release('release-latest', ['CivilWatch.apk']),
      ]);
      expect(url, contains('release-latest/CivilWatch.apk'));
      final versioned = apkDownloadUrlFromReleases([
        release('v2.0', ['app.apk']),
      ]);
      expect(versioned, contains('v2.0/app.apk'));
    });

    test('skips releases without an APK and ignores junk payloads', () {
      expect(
        apkDownloadUrlFromReleases([
          release('apk-latest', ['notes.txt']),
          release('v1', ['app.apk']),
        ]),
        contains('v1/app.apk'),
      );
      expect(apkDownloadUrlFromReleases(const []), isNull);
      expect(apkDownloadUrlFromReleases(null), isNull);
      expect(apkDownloadUrlFromReleases({'not': 'a list'}), isNull);
      expect(
        apkDownloadUrlFromReleases([
          release('apk-latest', ['build.sha256']),
        ]),
        isNull,
      );
    });
  });

  group('friendlyRunTitle', () {
    const console = 'ddertmo/opencode-console';
    const rawMergeTitle =
        'Merge opencode/task-4974 into main (auto-merge OC Console task ...)';
    const runUrl =
        'https://github.com/ddertmo/opencode-console/actions/runs/4974';

    ({String body, bool isMine}) row(String body, {bool mine = false}) =>
        (body: body, isMine: mine);

    WorkflowRunInfo mergeRun({int id = 4974, String slug = console}) =>
        WorkflowRunInfo(
          id: id,
          repoSlug: slug,
          name: 'OC Console',
          title: rawMergeTitle,
        );

    test('merge title + linked result summary becomes the headline', () {
      final body = '✅ Done — merged\n\n'
          'Summary: Fixed the update popup showing twice.\n\n'
          'Changed files:\n- lib/main.dart\n\n'
          'PR: https://github.com/ddertmo/oc-console-android/pull/99\n'
          'Run: $runUrl';
      expect(
        friendlyRunTitle(mergeRun(), [row(body)]),
        'Fixed the update popup showing twice',
      );
    });

    test('ack-only body (run link, no Summary) keeps the raw title', () {
      final ack = '⏳ Working on it...\nRun: $runUrl';
      expect(friendlyRunTitle(mergeRun(), [row(ack)]), rawMergeTitle);
    });

    test('a result linking a different run id keeps the raw title', () {
      final body = '✅ Done\nSummary: Unrelated change.\n'
          'Run: https://github.com/ddertmo/opencode-console/actions/runs/12';
      expect(friendlyRunTitle(mergeRun(), [row(body)]), rawMergeTitle);
    });

    test('a result linking a different repo keeps the raw title', () {
      final body = '✅ Done\nSummary: Unrelated change.\n'
          'Run: https://github.com/ddertmo/sonora/actions/runs/4974';
      expect(friendlyRunTitle(mergeRun(), [row(body)]), rawMergeTitle);
    });

    test('ordinary titles are untouched even with a linked summary', () {
      final body = '✅ Done\nSummary: Something else.\nRun: $runUrl';
      final run = _runWithStatus(
        console,
        status: 'completed',
        conclusion: 'success',
      );
      expect(friendlyRunTitle(run, [row(body)]), 'Build');
    });

    test('no replies keeps the raw title', () {
      expect(friendlyRunTitle(mergeRun(), const []), rawMergeTitle);
    });

    test('own summary is ignored', () {
      final body = '✅ Done\nSummary: My own note.\nRun: $runUrl';
      expect(
        friendlyRunTitle(mergeRun(), [row(body, mine: true)]),
        rawMergeTitle,
      );
    });

    test('newest matching body wins and markdown collapses to first sentence', () {
      final ack = '⏳ Working on it...\nRun: $runUrl';
      final result = '✅ Done\n\n**Summary:**\n'
          '- Fixed **the update** bug with [the link](https://example.com).\n'
          '- Added tests.\n\nChanged files:\n- lib/main.dart\n\nRun: $runUrl';
      expect(
        friendlyRunTitle(mergeRun(), [row(result), row(ack)]),
        'Fixed the update bug with the link',
      );
    });

    test('empty summary keeps the raw title', () {
      final body = '✅ Done\nSummary:\n\nChanged files:\n- lib/main.dart\nRun: $runUrl';
      expect(friendlyRunTitle(mergeRun(), [row(body)]), rawMergeTitle);
    });

    test('merge pattern and run slug are case-insensitive', () {
      final run = mergeRun(slug: 'DDERTMO/OPENCODE-CONSOLE');
      final title = 'MERGE opencode/task-4974 into main';
      final body = '✅ Done\nsummary: Fixed a case issue.\nRun: $runUrl';
      expect(
        friendlyRunTitle(
          WorkflowRunInfo(
            id: run.id,
            repoSlug: run.repoSlug,
            name: run.name,
            title: title,
          ),
          [row(body)],
        ),
        'Fixed a case issue',
      );
    });
  });
}
