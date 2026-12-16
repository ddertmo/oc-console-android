import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('replySelectionKey', () {
    test('uses the comment id when present', () {
      expect(replySelectionKey(42, 'https://github.com/x/1'), 'id:42');
    });

    test('falls back to the url when the comment id is zero', () {
      expect(
        replySelectionKey(0, 'https://github.com/x/1'),
        'url:https://github.com/x/1',
      );
    });
  });

  group('selectionKeysBetween', () {
    const ordered = ['a', 'b', 'c', 'd'];

    test('returns an inclusive range forwards', () {
      expect(selectionKeysBetween(ordered, 'b', 'd'), ['b', 'c', 'd']);
    });

    test('returns an inclusive range backwards', () {
      expect(selectionKeysBetween(ordered, 'd', 'b'), ['b', 'c', 'd']);
    });

    test('handles a single tapped card', () {
      expect(selectionKeysBetween(ordered, 'c', 'c'), ['c']);
    });

    test('returns empty when either key is missing', () {
      expect(selectionKeysBetween(ordered, 'a', 'z'), isEmpty);
      expect(selectionKeysBetween(ordered, 'z', 'a'), isEmpty);
    });
  });

  group('selectableRunKeys', () {
    const slug = 'ddertmo/oc-console-android';
    WorkflowRunInfo run(int id, {required String status, String? conclusion}) =>
        WorkflowRunInfo(
          id: id,
          repoSlug: slug,
          name: 'Build',
          title: 'Build',
          status: status,
          conclusion: conclusion,
        );
    String key(int id) => '$slug#$id';

    test('keeps success AND failure runs, in visual order', () {
      final runs = [
        run(1, status: 'completed', conclusion: 'success'),
        run(2, status: 'completed', conclusion: 'failure'),
      ];
      expect(selectableRunKeys(runs, const {}), [key(1), key(2)]);
    });

    test('excludes running, bookmarked and already-deleted runs', () {
      final runs = [
        run(1, status: 'completed', conclusion: 'success'),
        run(2, status: 'in_progress'),
        run(3, status: 'completed', conclusion: 'failure'),
      ];
      expect(
        selectableRunKeys(
          runs,
          {key(3)},
          deletedKeys: {key(1)},
        ),
        isEmpty,
      );
      expect(
        selectableRunKeys(runs, const {}),
        [key(1), key(3)],
      );
    });

    test('excludes skipped sibling runs', () {
      final runs = [
        run(1, status: 'completed', conclusion: 'success'),
        run(2, status: 'completed', conclusion: 'skipped'),
        run(3, status: 'completed', conclusion: 'failure'),
      ];
      expect(selectableRunKeys(runs, const {}), [key(1), key(3)]);
    });

    test('returns empty when there are no runs', () {
      expect(selectableRunKeys(const [], const {}), isEmpty);
    });
  });

  group('isRunDeleteSuccess', () {
    test('treats 204 and other 2xx codes as deleted', () {
      expect(isRunDeleteSuccess(204), isTrue);
      expect(isRunDeleteSuccess(200), isTrue);
      expect(isRunDeleteSuccess(201), isTrue);
    });

    test('treats 404 (already gone on GitHub) as deleted', () {
      expect(isRunDeleteSuccess(404), isTrue);
    });

    test('rejects failures and network errors', () {
      expect(isRunDeleteSuccess(403), isFalse);
      expect(isRunDeleteSuccess(500), isFalse);
      expect(isRunDeleteSuccess(null), isFalse);
    });
  });

  group('deleteRunsPermanently', () {
    const slug = 'ddertmo/oc-console-android';
    WorkflowRunInfo run(int id) => WorkflowRunInfo(
          id: id,
          repoSlug: slug,
          name: 'Build',
          title: 'Build',
          status: 'completed',
          conclusion: 'success',
        );

    ({int statusCode, String errorMessage}) ok() =>
        (statusCode: 204, errorMessage: '');

    test('deletes every run in order when all calls succeed', () async {
      final attempted = <int>[];
      final result = await deleteRunsPermanently([run(1), run(2), run(3)], (
        r,
      ) async {
        attempted.add(r.id);
        return ok();
      });
      expect(attempted, [1, 2, 3]);
      expect(result.deleted.map((r) => r.id), [1, 2, 3]);
      expect(result.failed, isEmpty);
      expect(result.firstFailureMessage, isNull);
    });

    test('partitions successes and failures, preserving order', () async {
      final result = await deleteRunsPermanently(
        [run(1), run(2), run(3), run(4)],
        (r) async => (
          statusCode: r.id.isEven ? 403 : 404,
          errorMessage: r.id.isEven ? 'Resource not accessible' : '',
        ),
      );
      expect(result.deleted.map((r) => r.id), [1, 3]);
      expect(result.failed.map((r) => r.id), [2, 4]);
      expect(result.firstFailureMessage, '403: Resource not accessible');
    });

    test('keeps the FIRST failure reason when several runs fail', () async {
      final result = await deleteRunsPermanently(
        [run(1), run(2)],
        (r) async => (
          statusCode: 403,
          errorMessage: r.id == 1
              ? 'Resource not accessible by integration'
              : 'some later error',
        ),
      );
      expect(result.failed.map((r) => r.id), [1, 2]);
      expect(
        result.firstFailureMessage,
        contains('Resource not accessible by integration'),
      );
    });

    test('a thrown error fails that run but the loop continues', () async {
      final attempted = <int>[];
      final result = await deleteRunsPermanently([run(1), run(2), run(3)], (
        r,
      ) async {
        attempted.add(r.id);
        if (r.id == 2) throw Exception('network down');
        return ok();
      });
      expect(attempted, [1, 2, 3]);
      expect(result.deleted.map((r) => r.id), [1, 3]);
      expect(result.failed.map((r) => r.id), [2]);
      expect(result.firstFailureMessage, contains('network down'));
    });

    test('never calls deleteOne for an empty list', () async {
      var called = 0;
      final result = await deleteRunsPermanently(<WorkflowRunInfo>[], (
        r,
      ) async {
        called++;
        return ok();
      });
      expect(called, 0);
      expect(result.deleted, isEmpty);
      expect(result.failed, isEmpty);
      expect(result.firstFailureMessage, isNull);
    });

    test('does not report a failed run as deleted', () async {
      final result = await deleteRunsPermanently([
        run(1),
      ], (r) async => (statusCode: 500, errorMessage: 'server exploded'));
      expect(result.deleted, isEmpty);
      expect(result.failed.map((r) => r.id), [1]);
      expect(result.firstFailureMessage, '500: server exploded');
    });

    test('falls back to the status code when no message is given', () async {
      final result = await deleteRunsPermanently([
        run(1),
      ], (r) async => (statusCode: 500, errorMessage: ''));
      expect(result.firstFailureMessage, 'GitHub error 500');
    });
  });

  group('bulkDeleteCopy', () {
    test('runs-only selection warns about permanent deletion', () {
      final copy = bulkDeleteCopy(replyCount: 0, runCount: 3);
      expect(copy.title, 'Permanently delete 3 runs?');
      expect(copy.body, contains('permanently deleted from GitHub'));
      expect(copy.body, contains('cannot be undone'));
      expect(copy.button, 'Delete permanently');
    });

    test('messages-only selection is permanent on GitHub too', () {
      final copy = bulkDeleteCopy(replyCount: 2, runCount: 0);
      expect(copy.title, 'Permanently delete 2 messages?');
      expect(copy.body, contains('2 messages will be permanently deleted '
          'from GitHub'));
      expect(copy.body, contains('cannot be undone'));
      expect(copy.body, contains('still running are protected'));
      expect(copy.body, isNot(contains('only be hidden')));
      expect(copy.button, 'Delete permanently');
    });

    test('mixed selection is honest about both parts', () {
      final copy = bulkDeleteCopy(replyCount: 4, runCount: 2);
      expect(copy.title, 'Permanently delete 4 messages and 2 runs?');
      expect(copy.body, contains('2 runs will be permanently deleted'));
      expect(copy.body, contains('4 messages will be permanently deleted'));
      expect(copy.body, contains('cannot be undone'));
      expect(copy.button, 'Delete permanently');
    });

    test('uses singular wording for a single run', () {
      final copy = bulkDeleteCopy(replyCount: 0, runCount: 1);
      expect(copy.title, 'Permanently delete 1 run?');
      expect(copy.body, contains('1 run will be permanently deleted'));
    });

    test('uses singular wording for a single message', () {
      final copy = bulkDeleteCopy(replyCount: 1, runCount: 0);
      expect(copy.title, 'Permanently delete 1 message?');
      expect(copy.body, contains('1 message will be permanently deleted'));
    });
  });

  group('shouldConfirmBulkDelete', () {
    test('suppresses the dialog only when opted out AND runs are selected', () {
      expect(
        shouldConfirmBulkDelete(skipConfirmed: true, runCount: 3),
        isFalse,
      );
    });

    test('suppresses the dialog for message-only permanent deletions too', () {
      expect(
        shouldConfirmBulkDelete(
          skipConfirmed: true,
          runCount: 0,
          replyCount: 2,
        ),
        isFalse,
      );
    });

    test('always confirms when the user has not opted out', () {
      expect(
        shouldConfirmBulkDelete(skipConfirmed: false, runCount: 2),
        isTrue,
      );
      expect(
        shouldConfirmBulkDelete(skipConfirmed: false, runCount: 0),
        isTrue,
      );
      expect(
        shouldConfirmBulkDelete(
          skipConfirmed: false,
          runCount: 0,
          replyCount: 2,
        ),
        isTrue,
      );
    });

    test('empty selections always confirm', () {
      expect(shouldConfirmBulkDelete(skipConfirmed: true, runCount: 0), isTrue);
      expect(
        shouldConfirmBulkDelete(
          skipConfirmed: true,
          runCount: 0,
          replyCount: 0,
        ),
        isTrue,
      );
    });
  });

  group('deleteItemsPermanently (message comments)', () {
    test('partitions comment ids and keeps the first failure reason', () async {
      final attempted = <int>[];
      final result = await deleteItemsPermanently<int>([11, 12, 13], (id) async {
        attempted.add(id);
        return id == 12
            ? (statusCode: 403, errorMessage: 'Resource not accessible')
            : (statusCode: 204, errorMessage: '');
      });
      expect(attempted, [11, 12, 13]);
      expect(result.deleted, [11, 13]);
      expect(result.failed, [12]);
      expect(result.firstFailureMessage, '403: Resource not accessible');
    });

    test('a thrown error fails that comment but the loop continues', () async {
      final result = await deleteItemsPermanently<int>([11, 12], (id) async {
        if (id == 11) throw Exception('network down');
        return (statusCode: 204, errorMessage: '');
      });
      expect(result.deleted, [12]);
      expect(result.failed, [11]);
      expect(result.firstFailureMessage, contains('network down'));
    });
  });

  group('replyIsRunningAt', () {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    ({String body, bool isMine, DateTime? created}) row(
      String body, {
      bool mine = false,
      DateTime? created,
    }) => (
      body: body,
      isMine: mine,
      created: created ?? now,
    );

    test('protects the running ack and the task message that started it', () {
      final replies = [
        row('⏳ Working on it…'),
        row('/oc Fix the player', mine: true),
        row('✅ Done', mine: false),
      ];
      expect(replyIsRunningAt(replies, 0, now: now), isTrue);
      expect(replyIsRunningAt(replies, 1, now: now), isTrue);
      expect(replyIsRunningAt(replies, 2, now: now), isFalse);
    });

    test('does not protect older own messages', () {
      final replies = [
        row('⏳ Working on it…'),
        row('/oc New task', mine: true),
        row('✅ Done'),
        row('/oc Old task', mine: true),
      ];
      expect(replyIsRunningAt(replies, 1, now: now), isTrue);
      expect(replyIsRunningAt(replies, 3, now: now), isFalse);
    });

    test('a finished ack (done reply after it) is deletable history', () {
      final replies = [
        row('✅ Done'),
        row('⏳ Working on it…'),
        row('/oc Fix it', mine: true),
      ];
      expect(replyIsRunningAt(replies, 0, now: now), isFalse);
      expect(replyIsRunningAt(replies, 1, now: now), isFalse);
      expect(replyIsRunningAt(replies, 2, now: now), isFalse);
    });

    test('a stale ack past 6h and its task message are deletable', () {
      final replies = [
        row(
          '⏳ Working on it…',
          created: now.subtract(const Duration(hours: 6, minutes: 1)),
        ),
        row('/oc Fix it', mine: true),
      ];
      expect(replyIsRunningAt(replies, 0, now: now), isFalse);
      expect(replyIsRunningAt(replies, 1, now: now), isFalse);
    });

    test('chat replies and empty lists are never running tasks', () {
      final replies = [row('💬 Assistant\nhello'), row('hi', mine: true)];
      expect(replyIsRunningAt(replies, 0, now: now), isFalse);
      expect(replyIsRunningAt(replies, 1, now: now), isFalse);
      expect(replyIsRunningAt(const [], 0, now: now), isFalse);
      expect(replyIsRunningAt(replies, 9, now: now), isFalse);
      expect(replyIsRunningAt(replies, -1, now: now), isFalse);
    });
  });
}
