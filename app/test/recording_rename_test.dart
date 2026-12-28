import 'dart:io';

import 'package:dronelab/comm/recorder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('renaming a recording renames its file, and never over another', () async {
    final dir = await Directory.systemTemp.createTemp('rename');
    addTearDown(() => dir.delete(recursive: true));
    Recording rec(String n) => Recording(File('${dir.path}/$n.wav')..writeAsStringSync(n), DateTime(2026), Duration.zero);
    final a = rec('one');
    rec('two');

    expect(await renameRecordingFile(a, '  '), isNotNull);
    expect(await renameRecordingFile(a, 'two'), contains('already'));
    expect(File('${dir.path}/two.wav').readAsStringSync(), 'two');
    expect(await renameRecordingFile(a, ' a/b: c '), isNull);
    expect(File('${dir.path}/a_b_ c.wav').readAsStringSync(), 'one');
    expect(a.file.existsSync(), isFalse);
  });
}
