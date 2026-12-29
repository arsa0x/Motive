import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motive/core/project_store.dart';
import 'package:motive/motive_settings.dart';
// ignore: depend_on_referenced_packages, path_provider's own way to set folders in a test.
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Folders under [root]; `temp` is shared with other apps, as on Windows and Linux.
class _Folders extends PathProviderPlatform {
  _Folders(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => '$root/temp';
  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
}

void main() {
  test('appVersion follows pubspec.yaml', () {
    final line = File(
      'pubspec.yaml',
    ).readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line.split(':').last.trim().split('+').first, appVersion);
  });

  test('a release is newer only by its numbers', () {
    expect(isNewer('v0.2.0', '0.1.0'), isTrue);
    expect(isNewer('v0.1.0', '0.1.0'), isFalse);
    expect(isNewer('0.1.1', '0.1.0'), isTrue);
    expect(isNewer('v0.0.9', '0.1.0'), isFalse);
    expect(isNewer('v1.0', '0.9.9'), isTrue);
    expect(isNewer('nightly', '0.1.0'), isFalse);
  });

  test('counts layers and effects in project XML', () {
    const xml = '''
<scene><shape id="1"><effect id="com.alightcreative.effects.tile" locallyApplied="false"/>
<effect id="com.alightcreative.effects.tile"/></shape>
<text id="2"><effect id="com.alightcreative.effects.gaussianblur"/></text>
<embedScene id="3"><audio id="4"/></embedScene></scene>''';
    final c = countXml(xml);
    expect(c.layers, 4);
    expect(c.effects, {'tile': 2, 'gaussianblur': 1});
  });

  test('labels sizes and durations', () {
    expect(bytesLabel(512 * 1024), '512 KB');
    expect(bytesLabel(3 * 1024 * 1024 + 1024 * 512), '3.5 MB');
    expect(bytesLabel(2 << 30), '2.00 GB');
    expect(durationLabel(5 * 60000), '5 m');
    expect(durationLabel(125 * 60000), '2 h 5 m');
  });

  test('Indonesian falls back to English for words it lacks', () {
    expect(tr('Storage'), 'Storage');
    setIndonesianForTest(true);
    expect(tr('Storage'), 'Penyimpanan');
    expect(tr('Not translated'), 'Not translated');
    setIndonesianForTest(false);
  });

  testWidgets('Clean Up empties the cache and leaves the shared temp folder', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('clean_up');
    addTearDown(() => root.deleteSync(recursive: true));
    final before = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Folders(root.path);
    addTearDown(() => PathProviderPlatform.instance = before);
    final other = File('${root.path}/temp/other-app.txt')
      ..createSync(recursive: true);
    final own = File('${root.path}/cache/export/video.mp4')
      ..createSync(recursive: true);
    final docs = Directory('${root.path}/docs')..createSync();
    await tester.pumpWidget(
      MaterialApp(home: StoragePage(store: DiskProjectStore(docs))),
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    await until(() => find.text('Cache').evaluate().isNotEmpty);
    await tester.tap(find.text('Clean Up'));
    await until(() => find.textContaining('✓').evaluate().isNotEmpty);
    expect(other.existsSync(), isTrue);
    expect(own.existsSync(), isFalse);
  });
}
