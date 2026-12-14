import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/app_log.dart';

void main() {
  setUp(() async {
    await AppLog.clear();
  });

  test('records lines with timestamps and dumps them in order', () {
    AppLog.add('first problem');
    AppLog.add('second problem');

    final lines = AppLog.lines;
    expect(lines, hasLength(2));
    expect(lines[0], contains('first problem'));
    expect(lines[1], contains('second problem'));
    expect(AppLog.dump(), contains('first problem'));
    expect(AppLog.dump(), contains('second problem'));
  });

  test('keeps only the most recent 200 lines', () {
    for (var i = 0; i < 205; i++) {
      AppLog.add('msg $i');
    }
    final lines = AppLog.lines;
    expect(lines, hasLength(200));
    expect(lines.first, contains('msg 5'));
    expect(lines.last, contains('msg 204'));
  });

  test('logError includes the error and a short stack', () {
    AppLog.logError(
      'checkForUpdate',
      Exception('boom'),
      StackTrace.fromString('#0  main (file.dart:1:1)\n#1  x (y.dart:2:2)'),
    );
    final text = AppLog.dump();
    expect(text, contains('checkForUpdate'));
    expect(text, contains('boom'));
  });

  test('suppresses immediate repeats of the same message', () {
    AppLog.add('same failure');
    AppLog.add('same failure');
    AppLog.add('different failure');
    AppLog.add('same failure');
    final matches = AppLog.lines
        .where((l) => l.endsWith(' same failure'))
        .length;
    expect(matches, 1);
  });

  test('clear empties the log', () async {
    AppLog.add('something broke');
    expect(AppLog.lines, isNotEmpty);
    await AppLog.clear();
    expect(AppLog.lines, isEmpty);
    expect(AppLog.dump(), isEmpty);
  });
}
