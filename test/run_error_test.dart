import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('extractErrorLines', () {
    test('pulls the real error lines out of a job log', () {
      const logs = '''
2026-12-12T00:50:00Z ##[group]Run timeout 600 opencode run
2026-12-12T00:50:05Z > build · muse-ember-1.1-free
something normal here
Error: Model unavailable: opencode/muse-ember-1.1-free[@]}
Error: Process completed with exit code 1.
##[debug]Set output exit_code = 1
''';
      final lines = extractErrorLines(logs);
      expect(lines, contains(contains('Model unavailable')));
      expect(lines, contains(contains('exit code 1')));
      expect(lines.join('\n'), isNot(contains('something normal')));
      expect(lines.join('\n'), isNot(contains('##[debug]')));
    });

    test('strips ANSI escapes and caps line length', () {
      final long = 'Error: ${'x' * 400}';
      final lines = extractErrorLines('\x1B[91m$long\x1B[0m');
      expect(lines, hasLength(1));
      expect(lines.single.length, lessThanOrEqualTo(221));
      expect(lines.single, isNot(contains('\x1B')));
    });

    test('keeps only the last few error lines', () {
      final logs = List.generate(9, (i) => 'Error: problem $i').join('\n');
      final lines = extractErrorLines(logs);
      expect(lines, hasLength(5));
      expect(lines.first, contains('problem 4'));
      expect(lines.last, contains('problem 8'));
    });

    test('returns empty for a clean log', () {
      expect(extractErrorLines('all good\n##[group]done'), isEmpty);
      expect(extractErrorLines(''), isEmpty);
    });

    test('ignores passing test lines and strips timestamps', () {
      const logs = '''
2026-12-13T22:07:13.4147242Z ✅ /home/runner/work/test/app_log_test.dart: logError includes the error and a short stack
2026-12-13T22:07:13.5952038Z ✅ /home/runner/work/test/github_device_flow_test.dart: GitHub device flow surfaces access_denied
2026-12-13T22:10:36.3576298Z Error: The operation was canceled.
''';
      final lines = extractErrorLines(logs);
      expect(lines, hasLength(1));
      expect(lines.single, 'Error: The operation was canceled.');
    });

    test('strong errors win over weak noise lines', () {
      const logs = '''
Caught exception: Already watching path: /some/path
Error: Model unavailable: opencode/muse-ember-1.1-free
''';
      // "Caught exception" is not strong and renders no weak match either.
      final lines = extractErrorLines(logs);
      expect(lines, hasLength(1));
      expect(lines.single, contains('Model unavailable'));
    });

    test('falls back to weak lines when there is no strong error', () {
      const logs = '''
something failed while publishing
usage limit reached for this model
''';
      final lines = extractErrorLines(logs);
      expect(lines, hasLength(2));
      expect(lines.last, contains('usage limit'));
    });
  });

  group('friendlyGitHubMessage', () {
    test('explains the integration 403 in plain words', () {
      final text = friendlyGitHubMessage(
        'Resource not accessible by integration',
      );
      expect(text, contains('Resource not accessible by integration'));
      expect(text, contains('approve-code sign-in lacks permission'));
      expect(text, contains('token sign-in'));
    });

    test('passes other messages through unchanged', () {
      expect(friendlyGitHubMessage('Not Found'), 'Not Found');
      expect(friendlyGitHubMessage(''), '');
    });
  });

  group('RunJobInfo.isFailure', () {
    test('true only for completed non-success jobs', () {
      expect(
        const RunJobInfo(
          name: 'chat',
          status: 'completed',
          conclusion: 'failure',
        ).isFailure,
        isTrue,
      );
      expect(
        const RunJobInfo(
          name: 'chat',
          status: 'completed',
          conclusion: 'success',
        ).isFailure,
        isFalse,
      );
      expect(
        const RunJobInfo(name: 'chat', status: 'in_progress').isFailure,
        isFalse,
      );
    });
  });
}
