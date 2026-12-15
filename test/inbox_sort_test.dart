import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

const _console = 'ddertmo/opencode-console';
const _other = 'ddertmo/sonora';

WorkflowRunInfo _run(
  int id, {
  required String repoSlug,
  DateTime? createdAt,
  String status = 'completed',
}) => WorkflowRunInfo(
  id: id,
  repoSlug: repoSlug,
  name: 'Build',
  title: 'Build',
  status: status,
  createdAt: createdAt,
);

void main() {
  final now = DateTime(2026, 12, 15, 12, 0);
  DateTime days(int n) => now.subtract(Duration(days: n));

  group('isInboxItemNew', () {
    test('a null watermark (first launch) means nothing is new', () {
      expect(isInboxItemNew(now, null), isFalse);
    });

    test('a missing creation date is never new', () {
      expect(isInboxItemNew(null, days(1)), isFalse);
    });

    test('only items created after the watermark are new', () {
      final seen = days(2);
      expect(isInboxItemNew(days(1), seen), isTrue);
      expect(isInboxItemNew(days(3), seen), isFalse);
      expect(isInboxItemNew(seen, seen), isFalse);
    });
  });

  group('sortWorkflowRunsForInbox', () {
    test('New pins current chat, then unread, then newest', () {
      final currentOld = _run(1, repoSlug: _console, createdAt: days(5));
      final unreadOther = _run(2, repoSlug: _other, createdAt: days(1));
      final readOther = _run(3, repoSlug: _other, createdAt: days(4));
      final sorted = sortWorkflowRunsForInbox(
        [readOther, unreadOther, currentOld],
        newFirst: true,
        seenAt: days(3),
        currentChatNumber: 1,
        consoleSlug: _console,
      );
      expect(sorted.map((r) => r.id).toList(), [1, 2, 3]);
    });

    test('All is plain newest-first, even for the current chat', () {
      final oldCurrent = _run(1, repoSlug: _console, createdAt: days(5));
      final mid = _run(2, repoSlug: _other, createdAt: days(2));
      final fresh = _run(3, repoSlug: _other, createdAt: days(1));
      final sorted = sortWorkflowRunsForInbox(
        [oldCurrent, fresh, mid],
        newFirst: false,
        seenAt: days(3),
        currentChatNumber: 1,
        consoleSlug: _console,
      );
      expect(sorted.map((r) => r.id).toList(), [3, 2, 1]);
    });

    test('null dates sink to the bottom', () {
      final noDate = _run(4, repoSlug: _other);
      final dated = _run(5, repoSlug: _other, createdAt: days(1));
      final sorted = sortWorkflowRunsForInbox(
        [noDate, dated],
        newFirst: false,
      );
      expect(sorted.map((r) => r.id).toList(), [5, 4]);
    });

    test('equal dates break by id descending', () {
      final a = _run(10, repoSlug: _other, createdAt: now);
      final b = _run(11, repoSlug: _other, createdAt: now);
      final sorted = sortWorkflowRunsForInbox([a, b], newFirst: false);
      expect(sorted.map((r) => r.id).toList(), [11, 10]);
    });

    test('does not mutate the input list', () {
      final a = _run(1, repoSlug: _other, createdAt: days(1));
      final b = _run(2, repoSlug: _other, createdAt: now);
      final input = [a, b];
      sortWorkflowRunsForInbox(input, newFirst: false);
      expect(input.map((r) => r.id).toList(), [1, 2]);
    });

    test('first launch still orders by newest', () {
      final old = _run(1, repoSlug: _other, createdAt: days(5));
      final fresh = _run(2, repoSlug: _other, createdAt: days(1));
      final sorted = sortWorkflowRunsForInbox(
        [old, fresh],
        newFirst: true,
        seenAt: null,
      );
      expect(sorted.map((r) => r.id).toList(), [2, 1]);
    });
  });

  group('runDeleteBlockReason', () {
    test('completed, unprotected runs are deletable', () {
      final run = _run(1, repoSlug: _other, createdAt: now);
      expect(runDeleteBlockReason(run, const <String>{}), isNull);
    });

    test('bookmarked runs explain the protection', () {
      final run = _run(1, repoSlug: _other, createdAt: now);
      expect(
        runDeleteBlockReason(run, {run.key}),
        contains('bookmarked'),
      );
    });

    test('running runs explain they must finish first', () {
      final run = _run(2, repoSlug: _other, status: 'in_progress');
      expect(
        runDeleteBlockReason(run, const <String>{}),
        contains('still running'),
      );
    });
  });
}
