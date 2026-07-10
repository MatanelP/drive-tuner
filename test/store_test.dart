import 'dart:io';

import 'package:drive_tuner/src/data/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('JsonStore serializes overlapping writes to the same key', () async {
    final dir = await Directory.systemTemp.createTemp('dt_store');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    final store = JsonStore(Directory('${dir.path}/state'));
    await Future.wait([
      for (var i = 0; i < 40; i++) store.write('podcasts', {'i': i}),
    ]);

    final json = await store.read('podcasts') as Map<String, dynamic>;
    expect(json['i'], 39);
    expect(
      Directory(
        '${dir.path}/state',
      ).listSync().where((entry) => entry.path.endsWith('.tmp')),
      isEmpty,
    );
  });
}
