import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('runStepCounts', () {
    test('counts completed steps across all jobs', () {
      const jobs = [
        RunJobInfo(
          name: 'build',
          status: 'in_progress',
          steps: [
            RunStepInfo(
              name: 'Checkout',
              status: 'completed',
              conclusion: 'success',
            ),
            RunStepInfo(
              name: 'Test',
              status: 'completed',
              conclusion: 'success',
            ),
            RunStepInfo(name: 'Build APK', status: 'in_progress'),
            RunStepInfo(name: 'Publish'),
          ],
        ),
        RunJobInfo(
          name: 'post',
          status: 'queued',
          steps: [RunStepInfo(name: 'Complete job', status: 'queued')],
        ),
      ];

      final counts = runStepCounts(jobs);
      expect(counts.done, 2);
      expect(counts.total, 5);
      expect(counts.done / counts.total, closeTo(0.4, 0.001));
    });

    test('empty jobs give zero counts', () {
      final counts = runStepCounts(const []);
      expect(counts.done, 0);
      expect(counts.total, 0);
    });

    test('failed steps still count as completed for progress', () {
      const jobs = [
        RunJobInfo(
          name: 'build',
          steps: [
            RunStepInfo(
              name: 'Test',
              status: 'completed',
              conclusion: 'failure',
            ),
          ],
        ),
      ];
      final counts = runStepCounts(jobs);
      expect(counts.done, 1);
      expect(counts.total, 1);
    });
  });
}
