import 'package:flutter_test/flutter_test.dart';
import 'package:oc_console/main.dart';

void main() {
  group('defaultBuildProfileForRepo', () {
    test('known apps get their real workflow, tag and APK name', () {
      expect(
        defaultBuildProfileForRepo('ddertmo/sonora'),
        const BuildTrackingProfile(
          workflowFile: 'build-apk.yml',
          releaseTag: 'apk-latest',
          apkFile: 'Sonora-latest.apk',
        ),
      );
      expect(
        defaultBuildProfileForRepo('ddertmo/oc-console-android'),
        const BuildTrackingProfile(
          workflowFile: 'build-apk.yml',
          releaseTag: 'apk-latest',
          apkFile: 'OC-Console.apk',
        ),
      );
      expect(
        defaultBuildProfileForRepo('ddertmo/civilwatch-app'),
        const BuildTrackingProfile(
          workflowFile: 'build-apk.yml',
          releaseTag: 'release-latest',
          apkFile: 'CivilWatch.apk',
        ),
      );
    });

    test('is case-insensitive and falls back generically for new repos', () {
      expect(
        defaultBuildProfileForRepo('DDERTMO/SONORA').apkFile,
        'Sonora-latest.apk',
      );
      final generic = defaultBuildProfileForRepo('acme/new-app');
      expect(generic.workflowFile, 'build-apk.yml');
      expect(generic.releaseTag, 'apk-latest');
      expect(generic.apkFile, 'new-app-latest.apk');
    });
  });

  group('pickReleaseTag', () {
    test('prefers apk-latest, then release-latest, then any -latest', () {
      expect(pickReleaseTag(['release-latest', 'apk-latest']), 'apk-latest');
      expect(pickReleaseTag(['v1', 'release-latest']), 'release-latest');
      expect(pickReleaseTag(['v1', 'mobile-latest']), 'mobile-latest');
    });

    test('falls back to the first tag and ignores empties', () {
      expect(pickReleaseTag(['v2', 'v1']), 'v2');
      expect(pickReleaseTag(['', 'v1']), 'v1');
      expect(pickReleaseTag(const []), isNull);
      expect(pickReleaseTag(const ['']), isNull);
    });
  });

  group('pickApkAsset', () {
    test('prefers the asset matching the repo name', () {
      expect(
        pickApkAsset(
          ['OC-Console.apk', 'Sonora-latest.apk'],
          'ddertmo/sonora',
        ),
        'Sonora-latest.apk',
      );
      expect(
        pickApkAsset(
          ['other.apk', 'CivilWatch.apk'],
          'ddertmo/civilwatch-app',
        ),
        'CivilWatch.apk',
      );
      expect(
        pickApkAsset(
          ['Sonora-latest.apk', 'OC-Console.apk'],
          'ddertmo/oc-console-android',
        ),
        'OC-Console.apk',
      );
    });

    test('then a -latest.apk, then the first APK; non-APK ignored', () {
      expect(
        pickApkAsset(['a.apk', 'b-latest.apk'], 'acme/zzzz'),
        'b-latest.apk',
      );
      expect(pickApkAsset(['a.apk', 'b.apk'], 'acme/zzzz'), 'a.apk');
      expect(pickApkAsset(['notes.txt', 'x.apk'], 'acme/zzzz'), 'x.apk');
      expect(pickApkAsset(const [], 'acme/zzzz'), isNull);
      expect(pickApkAsset(['only.sha256'], 'acme/zzzz'), isNull);
    });
  });

  group('pickWorkflowFile', () {
    test('prefers build-apk.yml, else the first file', () {
      expect(
        pickWorkflowFile(['ci.yml', 'build-apk.yml']),
        'build-apk.yml',
      );
      expect(pickWorkflowFile(['ci.yml', 'release.yml']), 'ci.yml');
      expect(pickWorkflowFile(const []), isNull);
    });
  });

  group('parseBuildProfiles', () {
    test('round-trips through toJson', () {
      const profile = BuildTrackingProfile(
        workflowFile: 'build-apk.yml',
        releaseTag: 'apk-latest',
        apkFile: 'Sonora-latest.apk',
      );
      final parsed = parseBuildProfiles({
        'ddertmo/sonora': profile.toJson(),
      });
      expect(parsed['ddertmo/sonora'], profile);
      expect(BuildTrackingProfile.fromJson(profile.toJson()), profile);
    });

    test('skips junk entries and junk payloads', () {
      expect(parseBuildProfiles(null), isEmpty);
      expect(parseBuildProfiles('junk'), isEmpty);
      expect(
        parseBuildProfiles({
          'ddertmo/sonora': 'not-a-map',
          '': {
            'workflow': 'build-apk.yml',
            'tag': 'apk-latest',
            'apk': 'x.apk',
          },
        }),
        isEmpty,
      );
    });
  });
}
