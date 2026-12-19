// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:graphql/client.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/auth/data/auth_credentials_store.dart';
import 'package:tsumiru/src/features/library/data/category_repository.dart';
import 'package:tsumiru/src/features/library/data/default_category.dart';
import 'package:tsumiru/src/features/library/data/launch_cache/library_cache_store.dart';
import 'package:tsumiru/src/features/library/data/launch_cache/library_launch_cache.dart';
import 'package:tsumiru/src/features/library/data/library_replacement.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_additions.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_controller.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_manga_list.dart';
import 'package:tsumiru/src/features/manga_book/data/manga_book/manga_book_repository.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/migration/controller/bulk_migration_providers.dart';
import 'package:tsumiru/src/features/migration/domain/migration_models.dart';
import 'package:tsumiru/src/features/offline/data/background/catchup_work_spec.dart';
import 'package:tsumiru/src/features/offline/data/offline_cover_warmer.dart';
import 'package:tsumiru/src/features/offline/data/offline_download_providers.dart';
import 'package:tsumiru/src/features/offline/data/offline_repository.dart';
import 'package:tsumiru/src/features/offline/data/offline_server_identity_repository.dart';
import 'package:tsumiru/src/features/offline/data/server_reachability.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/graphql/__generated__/schema.graphql.dart';

class _Session extends AuthCredentialsStore {
  @override
  Future<AuthCredentialsState> build() async => const AuthCredentialsState();
}

class _Covers extends OfflineCoverWarmer {
  @override
  void build() {}
  @override
  Future<void> warmLibraryCovers(List<MangaDto> mangas) async {}
}

class _Store implements LibraryCacheStore {
  final files = <String, String>{};
  @override
  Future<String?> read(String name) async => files[name];
  @override
  Future<void> write(String name, String content) async =>
      files[name] = content;
  @override
  Future<void> clear() async => files.clear();
}

class _Repository extends CategoryRepository {
  _Repository()
    : super(
        GraphQLClient(
          link: Link.function((request, [forward]) => const Stream.empty()),
          cache: GraphQLCache(),
        ),
      );
  final answers = <Completer<List<MangaDto>?>>[];
  @override
  Future<List<MangaDto>?> getAllLibraryMangas({bool withFirstUnread = true}) {
    final answer = Completer<List<MangaDto>?>();
    answers.add(answer);
    return answer.future;
  }
}

MangaDto _manga(int id, {bool inLibrary = true}) => MangaDto(
  id: id,
  title: 'M$id',
  chapters: Fragment$MangaDto$chapters(totalCount: 1),
  genre: const ['Action'],
  initialized: true,
  meta: const [],
  sourceId: '1',
  status: Enum$MangaStatus.ONGOING,
  categories: Fragment$MangaDto$categories(
    nodes: [Fragment$MangaDto$categories$nodes(id: 4)],
  ),
  trackRecords: Fragment$MangaDto$trackRecords(nodes: const []),
  updateStrategy: Enum$UpdateStrategy.ALWAYS_UPDATE,
  url: '/manga/1',
  user: Fragment$MangaDto$user(
    bookmarkCount: 0,
    downloadCount: 0,
    inLibrary: inLibrary,
    inLibraryAt: '0',
    unreadCount: 1,
  ),
);

Future<void> _until(bool Function() done) async {
  final limit = Stopwatch()..start();
  while (!done()) {
    if (limit.elapsed > const Duration(seconds: 10)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Mangas implements MangaBookRepository {
  final reads = <int>[];
  final removed = <int>[];
  Object? readError;
  Object? removeError;
  Completer<void>? holdReads;

  @override
  Future<MangaDto?> getManga({required int mangaId}) async {
    reads.add(mangaId);
    await holdReads?.future;
    if (readError case final error?) throw error;
    return _manga(mangaId);
  }

  @override
  Future<void> removeMangaFromLibrary(int mangaId) async {
    if (removeError case final error?) throw error;
    removed.add(mangaId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

List<int>? _ids(List<MangaDto>? list) => list?.map((m) => m.id).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LibraryReplacement', () {
    final library = [_manga(1), _manga(2), _manga(3)];
    List<int>? after(
      int fromId,
      MangaDto target, {
      required bool sourceRemoved,
    }) {
      final replacement = LibraryReplacement()
        ..shown = library
        ..add(
          fromId: fromId,
          target: target,
          sourceRemoved: sourceRemoved,
        );
      return _ids(replacement.take(answered: false));
    }

    test('a migrated series takes the place of its source', () {
      expect(after(2, _manga(9), sourceRemoved: true), [1, 9, 3]);
    });

    test('a copied series joins its source', () {
      expect(after(2, _manga(9), sourceRemoved: false), [1, 2, 9, 3]);
    });

    test('a target already in the library is not duplicated', () {
      expect(after(1, _manga(3), sourceRemoved: true), [2, 3]);
      expect(after(3, _manga(1), sourceRemoved: true), [1, 2]);
    });

    test('a target outside the library is not shown', () {
      final target = _manga(9, inLibrary: false);
      expect(after(2, target, sourceRemoved: true), [1, 3]);
      expect(after(2, target, sourceRemoved: false), [1, 2, 3]);
    });

    test('a source missing from the list still brings its target', () {
      expect(after(7, _manga(9), sourceRemoved: true), [1, 2, 3, 9]);
    });

    test('a correction repeats until an answer settles it', () {
      final replacement = LibraryReplacement();
      void add() => replacement.add(
        fromId: 1,
        target: _manga(9),
        sourceRemoved: true,
      );
      add();
      expect(replacement.take(answered: false), isNull, reason: 'no library');
      replacement.shown = library;
      expect(replacement.take(answered: false), isNull);
      add();
      expect(_ids(replacement.take(answered: false)), [9, 2, 3]);
      expect(_ids(replacement.take(answered: false)), [9, 2, 3]);
      expect(replacement.take(answered: true), isNull);
      replacement.settle(library);
      expect(replacement.take(answered: false), isNull);
    });

    test('an answer never hides a migration made after it', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..add(fromId: 1, target: _manga(9), sourceRemoved: true);
      expect(_ids(replacement.take(answered: true)), [9, 2, 3]);
    });

    test('discarding drops the correction', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..add(fromId: 1, target: _manga(9), sourceRemoved: true);
      replacement.take(answered: false);
      replacement.discard();
      expect(replacement.take(answered: false), isNull);
    });

    test('an added series joins the end, or updates in place', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..put(_manga(9))
        ..put(_manga(2).copyWith(title: 'New'));
      final shown = replacement.take(answered: false)!;
      expect(_ids(shown), [1, 2, 3, 9]);
      expect(shown[1].title, 'New');
    });

    test('a removed series leaves, whatever came before', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..remove(2)
        ..remove(7)
        ..add(fromId: 1, target: _manga(8), sourceRemoved: true)
        ..remove(8);
      expect(_ids(replacement.take(answered: false)), [3]);
    });

    test('adding and removing the same series keeps the last action', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..put(_manga(9))
        ..remove(9)
        ..remove(3)
        ..put(_manga(3));
      expect(_ids(replacement.take(answered: false)), [1, 2, 3]);
    });

    test('replacements apply in order', () {
      final replacement = LibraryReplacement()
        ..shown = library
        ..add(fromId: 1, target: _manga(8), sourceRemoved: true)
        ..add(fromId: 8, target: _manga(9), sourceRemoved: true);
      expect(_ids(replacement.take(answered: false)), [9, 2, 3]);
    });
  });

  for (final withCache in [true, false]) {
    group('library after a migration, launch cache: $withCache', () {
      late _Repository repository;
      late _Mangas mangas;
      late _Store store;
      late ProviderContainer container;
      late ProviderContainer Function() open;
      late ProviderSubscription<Object?> libraryListener;

      setUp(() async {
        SharedPreferences.setMockInitialValues({
          CatchupStateStore.identityAuthorizedKey: true,
        });
        final prefs = await SharedPreferences.getInstance();
        repository = _Repository();
        store = _Store();
        mangas = _Mangas();
        open = () => ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            authCredentialsStoreProvider.overrideWith(_Session.new),
            categoryRepositoryProvider.overrideWithValue(repository),
            mangaBookRepositoryProvider.overrideWithValue(mangas),
            serverInstanceIdProvider.overrideWith((ref) async => 'server'),
            defaultCategoryIdProvider.overrideWith((ref) async => 0),
            offlineReadDatabaseProvider.overrideWithValue(null),
            offlineActiveProvider.overrideWithValue(false),
            offlineSyncProvider.overrideWithValue(null),
            offlineCoverWarmerProvider.overrideWith(_Covers.new),
            libraryCacheStoreProvider.overrideWithValue(
              withCache ? store : null,
            ),
          ],
        );
        container = open();
        addTearDown(container.dispose);
        libraryListener = container.listen(
          libraryMangaListProvider,
          (_, _) {},
        );
        await _until(() => repository.answers.length == 1);
        repository.answers[0].complete([_manga(1), _manga(2), _manga(3)]);
        await _until(
          () =>
              container.read(libraryMangaListProvider).hasValue &&
              (!withCache || store.files.containsKey('mangas')),
        );
      });

      AsyncValue<List<MangaDto>?> state() =>
          container.read(libraryMangaListProvider);

      void migrate(int from, int to) => container
          .read(libraryReplacementProvider)
          .add(
            fromId: from,
            target: _manga(to),
            sourceRemoved: true,
          );

      test('shows at once, then takes the answer of one request', () async {
        final saved = store.files['mangas'];
        migrate(1, 8);
        migrate(2, 9);
        expect(repository.answers, hasLength(1), reason: 'no refetch per series');

        container.invalidate(libraryMangaListProvider);
        await _until(() => state().value?.first.id == 8);
        expect(_ids(state().value), [8, 9, 3]);
        expect(repository.answers, hasLength(2));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(store.files['mangas'], saved);

        repository.answers[1].complete([_manga(3), _manga(8), _manga(9)]);
        await _until(() => state().value?.first.id == 3);
        expect(_ids(state().value), [3, 8, 9]);
        expect(repository.answers, hasLength(2));
        if (withCache) await _until(() => store.files['mangas'] != saved);
      });

      test('the migration runner records it without refetching', () async {
        await container.read(serverInstanceIdProvider.future);
        final runner = buildBulkMigrationRunner(
          container: container,
          entries: const [],
          targetSourceIds: const [],
          options: const MigrationOption(),
        );
        addTearDown(runner.dispose);
        await runner.onMigrated!(2, 9, sourceRemoved: true);
        expect(repository.answers, hasLength(1));
        expect(
          _ids(container.read(libraryReplacementProvider).take(answered: false)),
          [1, 9, 3],
        );
      });

      test('a migration during the refresh supersedes it', () async {
        final shown = <List<int>?>[];
        migrate(1, 8);
        container.invalidate(libraryMangaListProvider);
        await _until(() => state().value?.first.id == 8);
        migrate(2, 9);
        container.invalidate(libraryMangaListProvider);
        await _until(() => _ids(state().value)?[1] == 9);
        container.listen(
          libraryMangaListProvider,
          (_, next) => shown.add(_ids(next.value)),
        );
        repository.answers[1].complete([_manga(8), _manga(2), _manga(3)]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(_ids(state().value), [8, 9, 3]);
        repository.answers[2].complete([_manga(3), _manga(8), _manga(9)]);
        await _until(() => state().value?.first.id == 3);
        expect(shown, isNot(contains([8, 2, 3])));
        expect(repository.answers, hasLength(3));
      });

      test('applies to a newer answer received before it is shown', () async {
        container.invalidate(libraryMangaListProvider);
        await _until(() => repository.answers.length == 2);
        migrate(1, 8);
        repository.answers[1].complete([
          _manga(1),
          _manga(2),
          _manga(4),
          _manga(5),
        ]);
        await _until(() => _ids(state().value)?.last == 5);

        final shown = <List<int>?>[];
        container.listen(
          libraryMangaListProvider,
          (_, next) => shown.add(_ids(next.value)),
        );
        container.invalidate(libraryMangaListProvider);
        await _until(() => state().value?.first.id == 8);
        expect(_ids(state().value), [8, 2, 4, 5]);
        expect(shown.where((ids) => ids!.contains(3)), isEmpty);
        expect(repository.answers, hasLength(3));
      });

      test('stays when the server fails', () async {
        migrate(1, 8);
        container.invalidate(libraryMangaListProvider);
        await _until(() => state().value?.first.id == 8);
        repository.answers[1].completeError(StateError('server error'));
        await _until(() => state().hasError);
        expect(_ids(state().value), [8, 2, 3]);
      });

      test('a removed series leaves at once and stays away', () async {
        final saved = store.files['mangas'];
        // An answer from before the removal is still on its way.
        container.invalidate(libraryMangaListProvider);
        await _until(() => repository.answers.length == 2);

        await removeMangaFromLibraryAndPurge(container, 2);
        await _until(() => _ids(state().value)?.length == 2);
        expect(_ids(state().value), [1, 3]);
        expect(mangas.removed, [2]);

        repository.answers[1].complete([_manga(1), _manga(2), _manga(3)]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(_ids(state().value), [1, 3]);
        expect(store.files['mangas'], saved, reason: 'only answers are saved');

        repository.answers[2].complete([_manga(1), _manga(3), _manga(4)]);
        await _until(() => _ids(state().value)?.last == 4);
        expect(repository.answers, hasLength(3));
      });

      test('several removals in a row all leave', () async {
        await removeMangaFromLibraryAndPurge(container, 1);
        await removeMangaFromLibraryAndPurge(container, 3);
        container.invalidate(libraryMangaListProvider);
        await _until(() => _ids(state().value)?.length == 1);
        expect(_ids(state().value), [2]);
      });

      test('an older answer settling first brings nothing back', () async {
        final saved = store.files['mangas'];
        final shown = <List<int>?>[];
        await removeMangaFromLibraryAndPurge(container, 2);
        await _until(() => repository.answers.length == 2);
        await removeMangaFromLibraryAndPurge(container, 3);
        await _until(() => _ids(state().value)?.length == 1);
        expect(repository.answers, hasLength(3));
        container.listen(
          libraryMangaListProvider,
          (_, next) => shown.add(_ids(next.value)),
        );

        repository.answers[1].complete([_manga(1), _manga(3)]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(_ids(state().value), [1]);
        expect(store.files['mangas'], saved);

        repository.answers[2].complete([_manga(1), _manga(4)]);
        await _until(() => _ids(state().value)?.last == 4);
        expect(shown.where((ids) => ids!.contains(3)), isEmpty);
        expect(repository.answers, hasLength(3));
        if (withCache) {
          await _until(() => store.files['mangas'] != saved);
          expect(
            _ids(
              await container.read(libraryLaunchCacheProvider)!.readMangas(),
            ),
            [1, 4],
          );
        }
      });

      if (withCache) {
        for (final launchFirst in [true, false]) {
          test('a launch answer settling ${launchFirst ? 'before' : 'after'} '
              'the one of a removal brings nothing back', () async {
            container.dispose();
            container = open();
            addTearDown(container.dispose);
            final shown = <List<int>?>[];
            container.listen(libraryMangaListProvider, (_, _) {});
            await _until(() => _ids(state().value)?.length == 3);
            expect(repository.answers, hasLength(2), reason: 'still asked');

            await removeMangaFromLibraryAndPurge(container, 2);
            await _until(() => _ids(state().value)?.length == 2);
            expect(repository.answers, hasLength(3));
            container.listen(
              libraryMangaListProvider,
              (_, next) => shown.add(_ids(next.value)),
            );
            final launch = [_manga(1), _manga(2), _manga(3)];
            final current = [_manga(1), _manga(3), _manga(4)];
            repository.answers[launchFirst ? 1 : 2].complete(
              launchFirst ? launch : current,
            );
            await Future<void>.delayed(const Duration(milliseconds: 100));
            repository.answers[launchFirst ? 2 : 1].complete(
              launchFirst ? current : launch,
            );
            await _until(() => _ids(state().value)?.last == 4);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(_ids(state().value), [1, 3, 4]);
            expect(shown.where((ids) => ids!.contains(2)), isEmpty);
            expect(repository.answers, hasLength(3));
            expect(
              _ids(
                await container.read(libraryLaunchCacheProvider)!.readMangas(),
              ),
              [1, 3, 4],
            );
          });
        }
      }

      test('adding never fails, even once the app closed', () async {
        mangas.holdReads = Completer();
        final adding = refreshLibraryAfterAdding(container, [9]);
        await _until(() => mangas.reads.isNotEmpty);
        container.dispose();
        mangas.holdReads!.complete();
        await expectLater(adding, completes);
      });

      test('a removal the server refuses changes nothing', () async {
        mangas.removeError = StateError('refused');
        await expectLater(
          removeMangaFromLibraryAndPurge(container, 2),
          throwsStateError,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(_ids(state().value), [1, 2, 3]);
        expect(repository.answers, hasLength(1));
      });

      test('an added series shows before the server answers', () async {
        await refreshLibraryAfterAdding(container, [8, 9]);
        await _until(() => _ids(state().value)?.length == 5);
        expect(_ids(state().value), [1, 2, 3, 8, 9]);
        expect(repository.answers, hasLength(2));
      });

      test('an added series that cannot be read waits for the server', () async {
        mangas.readError = StateError('unreadable');
        await refreshLibraryAfterAdding(container, [9]);
        await _until(() => repository.answers.length == 2);
        expect(_ids(state().value), [1, 2, 3]);
        repository.answers[1].complete([_manga(1), _manga(9)]);
        await _until(() => _ids(state().value)?.last == 9);
      });

      test('a large batch only refreshes', () async {
        await refreshLibraryAfterAdding(container, [
          for (var id = 10; id < 31; id++) id,
        ]);
        await _until(() => repository.answers.length == 2);
        expect(mangas.reads, isEmpty);
      });

      test('a series removed while it is read does not come back', () async {
        mangas.holdReads = Completer();
        final adding = refreshLibraryAfterAdding(container, [9]);
        await _until(() => mangas.reads.isNotEmpty);
        await removeMangaFromLibraryAndPurge(container, 9);
        mangas.holdReads!.complete();
        await adding;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(_ids(state().value), [1, 2, 3]);
      });

      test('a change made while the library is closed is not kept', () async {
        libraryListener.close();
        await _until(() => !container.read(libraryMangaListProvider.exists));
        await removeMangaFromLibraryAndPurge(container, 1);
        await refreshLibraryAfterAdding(container, [9]);
        expect(mangas.reads, isEmpty);
        expect(
          container.read(libraryReplacementProvider).take(answered: false),
          isNull,
        );
      });

      test('a session change drops a series read for the old one', () async {
        mangas.holdReads = Completer();
        final adding = refreshLibraryAfterAdding(container, [9]);
        await _until(() => mangas.reads.isNotEmpty);
        container.invalidate(libraryReplacementProvider);
        final next = container.read(libraryReplacementProvider)
          ..shown = [_manga(5)];
        mangas.holdReads!.complete();
        await adding;
        expect(next.take(answered: false), isNull);
      });

      group('in the grid', () {
        final grid = categoryMangaListWithQueryAndFilterProvider(categoryId: 4);
        late ProviderSubscription<AsyncValue<List<MangaDto>?>> listener;
        late List<List<int>?> shown;
        // Null stands for a loading state without a list.
        List<int>? visible() => _ids(listener.read().value)?..sort();

        setUp(() async {
          shown = [];
          listener = container.listen(
            grid,
            (_, next) => shown.add(_ids(next.value)?..sort()),
          );
          await _until(() => visible()?.length == 3);
          shown.clear();
        });

        Future<void> pause([int milliseconds = 50]) =>
            Future<void>.delayed(Duration(milliseconds: milliseconds));

        Future<void> refreshTwiceHidden() async {
          listener.pause();
          migrate(1, 8);
          container.invalidate(libraryMangaListProvider);
          await pause();
          container.invalidate(libraryMangaListProvider);
          await pause();
        }

        test('two refreshes in a row still show the new series', () async {
          await refreshTwiceHidden();
          expect(repository.answers, hasLength(3));
          listener.resume();
          await pause();
          expect(visible(), [2, 3, 8], reason: 'no answer arrived yet');

          repository.answers[1].complete([_manga(1), _manga(2)]);
          await pause();
          expect(visible(), [2, 3, 8], reason: 'a superseded answer');
          repository.answers[2].complete([_manga(2), _manga(3), _manga(9)]);
          await _until(() => visible()?.last == 9);
          expect(shown, isNot(contains(null)));
          expect(repository.answers, hasLength(3));

          // The wait is over: a refresh no longer repeats the correction.
          container.invalidate(libraryMangaListProvider);
          await pause();
          expect(state().isLoading, isTrue);
          expect(visible(), [2, 3, 9]);
        });

        test('an answer that aged while hidden is asked again', () async {
          final root = libraryListener..pause();
          await refreshTwiceHidden();
          for (final answer in repository.answers.skip(1)) {
            answer.complete([_manga(2), _manga(3), _manga(8)]);
          }
          await pause(2200);
          final before = repository.answers.length;
          root.resume();
          listener.resume();
          await pause();
          expect(visible(), [2, 3, 8]);
          expect(repository.answers.length, lessThanOrEqualTo(before + 1));
          for (final answer in repository.answers.skip(1)) {
            if (!answer.isCompleted) {
              answer.complete([_manga(2), _manga(3), _manga(9)]);
            }
          }
          await pause();
          expect(state().isLoading, isFalse);
          expect(shown, isNot(contains(null)));
          expect(visible(), isNot(contains(1)));
        });

        test('a refresh during the wait keeps the new series', () async {
          migrate(1, 8);
          container.invalidate(libraryMangaListProvider);
          await _until(() => visible()?.last == 8);
          container.invalidate(libraryMangaListProvider);
          await pause();
          expect(visible(), [2, 3, 8]);
          expect(state().isLoading, isFalse);
          repository.answers[2].complete([_manga(2), _manga(9)]);
          await _until(() => visible()?.last == 9);
          expect(shown, isNot(contains(null)));
          expect(repository.answers, hasLength(3));
        });

        test('a server failure is not asked again', () async {
          await refreshTwiceHidden();
          listener.resume();
          repository.answers[2].completeError(StateError('server error'));
          await _until(() => state().hasError);
          await pause(200);
          expect(_ids(state().value), [8, 2, 3]);
          expect(visible(), [2, 3, 8]);
          expect(repository.answers, hasLength(3));
        });
      });

      test('is dropped while viewing offline', () async {
        migrate(1, 8);
        container.read(viewOfflineNowProvider.notifier).set(true);
        await _until(() => repository.answers.length == 2);
        expect(container.read(libraryReplacementProvider).take(answered: false), isNull);
        repository.answers[1].complete([_manga(2)]);
        await _until(() => _ids(state().value)?.length == 1);
        expect(_ids(state().value), [2]);
      });
    });
  }
}
