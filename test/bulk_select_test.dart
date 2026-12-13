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

    test('deletes every run in order when all calls succeed', () async {
      final attempted = <int>[];
      final result = await deleteRunsPermanently(
        [run(1), run(2), run(3)],
        (r) async {
          attempted.add(r.id);
          return 204;
        },
      );
      expect(attempted, [1, 2, 3]);
      expect(result.deleted.map((r) => r.id), [1, 2, 3]);
      expect(result.failed, isEmpty);
    });

    test('partitions successes and failures, preserving order', () async {
      final result = await deleteRunsPermanently(
        [run(1), run(2), run(3), run(4)],
        (r) async => r.id.isEven ? 403 : 404,
      );
      expect(result.deleted.map((r) => r.id), [1, 3]);
      expect(result.failed.map((r) => r.id), [2, 4]);
    });

    test('a thrown error fails that run but the loop continues', () async {
      final attempted = <int>[];
      final result = await deleteRunsPermanently(
        [run(1), run(2), run(3)],
        (r) async {
          attempted.add(r.id);
          if (r.id == 2) throw Exception('network down');
          return 204;
        },
      );
      expect(attempted, [1, 2, 3]);
      expect(result.deleted.map((r) => r.id), [1, 3]);
      expect(result.failed.map((r) => r.id), [2]);
    });

    test('never calls deleteOne for an empty list', () async {
      var called = 0;
      final result = await deleteRunsPermanently(<WorkflowRunInfo>[], (r) async {
        called++;
        return 204;
      });
      expect(called, 0);
      expect(result.deleted, isEmpty);
      expect(result.failed, isEmpty);
    });

    test('does not report a failed run as deleted', () async {
      final result = await deleteRunsPermanently(
        [run(1)],
        (r) async => 500,
      );
      expect(result.deleted, isEmpty);
      expect(result.failed.map((r) => r.id), [1]);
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

    test('replies-only selection keeps the local-hide wording', () {
      final copy = bulkDeleteCopy(replyCount: 2, runCount: 0);
      expect(copy.title, 'Remove 2 here?');
      expect(copy.body, contains('only be hidden in this app on this phone'));
      expect(copy.button, 'Remove here');
    });

    test('mixed selection is honest about both parts', () {
      final copy = bulkDeleteCopy(replyCount: 4, runCount: 2);
      expect(copy.title, 'Permanently delete 2 runs?');
      expect(copy.body, contains('2 runs will be permanently deleted'));
      expect(copy.body, contains('4 chats/tasks will only be hidden'));
      expect(copy.body, contains('cannot be undone'));
      expect(copy.button, 'Delete permanently');
    });

    test('uses singular wording for a single run', () {
      final copy = bulkDeleteCopy(replyCount: 0, runCount: 1);
      expect(copy.title, 'Permanently delete 1 run?');
      expect(copy.body, contains('1 run will be permanently deleted'));
    });
  });

  group('shouldConfirmBulkDelete', () {
    test('suppresses the dialog only when opted out AND runs are selected', () {
      expect(
        shouldConfirmBulkDelete(skipConfirmed: true, runCount: 3),
        isFalse,
      );
    });

    test('always confirms when the user has not opted out', () {
      expect(shouldConfirmBulkDelete(skipConfirmed: false, runCount: 2), isTrue);
      expect(shouldConfirmBulkDelete(skipConfirmed: false, runCount: 0), isTrue);
    });

    test('reply-only and empty selections always confirm', () {
      expect(shouldConfirmBulkDelete(skipConfirmed: true, runCount: 0), isTrue);
    });
  });
}
