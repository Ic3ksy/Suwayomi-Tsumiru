// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../auth/data/auth_credentials_store.dart';
import '../../manga_book/domain/manga/manga_model.dart';
import 'category_repository.dart';
import 'launch_cache/library_launch_cache.dart';

/// Reset with the server or session, so one account's series never show for
/// another.
final libraryReplacementProvider = Provider<LibraryReplacement>((ref) {
  watchAuthSession(ref);
  ref.watch(categoryRepositoryProvider);
  return LibraryReplacement();
});

typedef _Replacement = ({int fromId, MangaDto target, bool sourceRemoved});

/// Migrated series the next library refresh shows before the server answers.
class LibraryReplacement {
  final refresh = LaunchRefresh<LibraryAnswer>();
  final _pending = <_Replacement>[];
  bool _awaitingAnswer = false;

  /// The last library returned. Replacements apply to it only when taken, so a
  /// newer answer received meanwhile is never undone.
  List<MangaDto>? shown;

  void add({
    required int fromId,
    required MangaDto target,
    required bool sourceRemoved,
  }) => _pending.add((
    fromId: fromId,
    target: target,
    sourceRemoved: sourceRemoved,
  ));

  /// The library to show while the server is asked, or null to build normally.
  ///
  /// Repeats the corrected library until an answer sent after the correction
  /// arrives ([answered]): leaving a migration refreshes more than once, and
  /// lists hidden meanwhile only see the last refresh.
  List<MangaDto>? take({required bool answered}) {
    final library = shown;
    final pending = [..._pending];
    _pending.clear();
    if (library == null) return null;
    if (pending.isNotEmpty) {
      _awaitingAnswer = true;
      return shown = pending.fold<List<MangaDto>>(library, _replace);
    }
    return _awaitingAnswer && !answered ? library : null;
  }

  /// [library] now includes every migration shown so far.
  void settle(List<MangaDto> library) {
    shown = library;
    _awaitingAnswer = false;
  }

  void discard() {
    _pending.clear();
    _awaitingAnswer = false;
  }
}

/// Puts the target where its source was, unless it already has a place.
List<MangaDto> _replace(List<MangaDto> library, _Replacement replacement) {
  final (:fromId, :target, :sourceRemoved) = replacement;
  final inLibrary = target.user.inLibrary;
  final known = library.any((m) => m.id == target.id);
  final updated = <MangaDto>[];
  var placed = !inLibrary;
  for (final manga in library) {
    if (manga.id == target.id) {
      if (inLibrary) updated.add(target);
      placed = true;
      continue;
    }
    final isSource = manga.id == fromId;
    if (!isSource || !sourceRemoved) updated.add(manga);
    if (isSource && !known && !placed) {
      updated.add(target);
      placed = true;
    }
  }
  if (!placed) updated.add(target);
  return updated;
}
