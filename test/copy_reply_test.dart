import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('cleanReplyBody', () {
    const fenced = 'Here is code:\n'
        '```dart\n'
        '  # keep this heading\n'
        '  **bold** stays\n'
        '  `tick` stays\n'
        '```\n'
        'Done.';

    test('forCopy keeps fenced code verbatim (indent, #, **, backticks)',
        () {
      final copy = cleanReplyBody(fenced, forCopy: true);
      expect(copy, contains('```dart'));
      expect(copy, contains('  # keep this heading'));
      expect(copy, contains('  **bold** stays'));
      expect(copy, contains('  `tick` stays'));
      expect(copy, contains('```'));
    });

    test('display drops fence markers but keeps the code lines', () {
      final display = cleanReplyBody(fenced);
      expect(display, isNot(contains('```')));
      expect(display, contains('# keep this heading'));
      expect(display, contains('**bold** stays'));
      expect(display, contains('`tick` stays'));
    });

    test('display is capped at 700 but forCopy is not', () {
      final long = 'x' * 900;
      final display = cleanReplyBody(long);
      final copy = cleanReplyBody(long, forCopy: true);
      expect(display.length, 701); // 700 chars + ellipsis
      expect(display.endsWith('…'), isTrue);
      expect(copy, long);
      expect(copy.length, 900);
    });

    test('TASK block, sub/details, HTML and footer are still stripped', () {
      const input = 'Visible text\n'
          '---TASK---\n'
          'secret task prompt\n'
          '---END TASK---\n'
          '<sub>hidden sub</sub>\n'
          '<details><summary>x</summary>hidden detail</details>\n'
          '<b>bold html</b>\n'
          '_Sent from OC Console on Android._';
      final copy = cleanReplyBody(input, forCopy: true);
      expect(copy, contains('Visible text'));
      expect(copy, contains('bold html'));
      expect(copy, isNot(contains('secret task prompt')));
      expect(copy, isNot(contains('hidden sub')));
      expect(copy, isNot(contains('hidden detail')));
      expect(copy, isNot(contains('_Sent from')));
    });

    test('empty and footer-only bodies return an empty string', () {
      expect(cleanReplyBody(''), '');
      expect(cleanReplyBody('_Sent from OC Console on Android._'), '');
    });
  });
}
