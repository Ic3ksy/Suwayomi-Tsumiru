// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../manga_book/data/manga_book/manga_book_repository.dart';
import '../../../../manga_book/domain/manga/manga_model.dart';
import '../../../data/library_replacement.dart';
import 'library_manga_list.dart';

/// Beyond this, reading each series costs more than the library refresh.
const _maxReads = 20;

/// Refreshes the library, showing the series just added before it answers.
///
/// Call once their categories are set: they are read back to land in the right
/// tabs. Never throws: without them, the refresh alone brings the series.
Future<void> refreshLibraryAfterAdding(
  ProviderContainer container,
  List<int> mangaIds,
) async {
  try {
    if (mangaIds.length <= _maxReads &&
        container.read(libraryMangaListProvider.exists)) {
      // Replaced with the session, so a late read never reaches another account.
      final replacement = container.read(libraryReplacementProvider);
      final repository = container.read(mangaBookRepositoryProvider);
      final removals = replacement.removals;
      Future<MangaDto?> read(int id) async {
        try {
          return await repository
              .getManga(mangaId: id)
              .timeout(const Duration(seconds: 5));
        } catch (_) {
          return null;
        }
      }

      final added = await Future.wait(mangaIds.map(read));
      if (replacement.removals == removals &&
          container.read(libraryMangaListProvider.exists)) {
        added.nonNulls.forEach(replacement.put);
      }
    }
  } catch (_) {}
  try {
    container.invalidate(libraryMangaListProvider);
  } catch (_) {
    // The app closed while the series were read.
  }
}
