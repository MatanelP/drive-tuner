/// Atomic JSON file persistence for app state.
library;

import 'dart:convert';
import 'dart:io';

class JsonStore {
  JsonStore(this.directory);

  final Directory directory;
  final Map<String, Future<void>> _writeQueues = {};

  File _file(String name) => File('${directory.path}/$name.json');

  Future<dynamic> read(String name) async {
    final file = _file(name);
    try {
      if (!await file.exists()) return null;
      return jsonDecode(await file.readAsString());
    } catch (_) {
      return null; // Corrupt store: start fresh rather than crash.
    }
  }

  Future<void> write(String name, Object data) async {
    final previous = _writeQueues[name] ?? Future<void>.value();
    final next = previous.catchError((_) {}).then((_) => _writeNow(name, data));
    late final Future<void> queued;
    queued = next.whenComplete(() {
      if (identical(_writeQueues[name], queued)) {
        _writeQueues.remove(name);
      }
    });
    _writeQueues[name] = queued;
    return next;
  }

  Future<void> _writeNow(String name, Object data) async {
    await directory.create(recursive: true);
    final file = _file(name);
    final tmp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(file.path);
  }
}
