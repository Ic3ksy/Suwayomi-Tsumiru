// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'library_cache_store.dart';

LibraryCacheStore? createLibraryCacheStore() => FileLibraryCacheStore(
  () async => Directory(
    p.join((await getApplicationCacheDirectory()).path, 'library_launch'),
  ),
);

class FileLibraryCacheStore implements LibraryCacheStore {
  FileLibraryCacheStore(this._directory);

  final Future<Directory> Function() _directory;
  Future<void> _tail = Future.value();

  @override
  Future<String?> read(String name) async {
    final file = File(p.join((await _directory()).path, '$name.json'));
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String name, String content) => _queued(() async {
    final directory = await (await _directory()).create(recursive: true);
    final path = p.join(directory.path, '$name.json');
    // Renaming keeps the previous copy whole if the app is killed mid-write.
    final partial = File('$path.tmp');
    await partial.writeAsString(content, flush: true);
    await partial.rename(path);
  });

  @override
  Future<void> clear() => _queued(() async {
    final directory = await _directory();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<void> _queued(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}
