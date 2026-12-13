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
}
