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
