// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'library_cache_store_stub.dart'
    if (dart.library.io) 'library_cache_store_io.dart'
    as platform;

/// Named text entries that may disappear at any time.
abstract interface class LibraryCacheStore {
  /// Null when absent.
  Future<String?> read(String name);
  Future<void> write(String name, String content);
  Future<void> clear();
}

/// Null on web.
LibraryCacheStore? createLibraryCacheStore() =>
    platform.createLibraryCacheStore();
