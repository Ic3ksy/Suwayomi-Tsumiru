// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:graphql/client.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/auth/data/auth_credentials_store.dart';
import 'package:tsumiru/src/features/library/data/category_repository.dart';
import 'package:tsumiru/src/features/library/data/default_category.dart';
import 'package:tsumiru/src/features/library/data/launch_cache/library_cache_store.dart';
import 'package:tsumiru/src/features/library/data/launch_cache/library_cache_store_io.dart';
import 'package:tsumiru/src/features/library/data/launch_cache/library_launch_cache.dart';
import 'package:tsumiru/src/features/library/domain/category/category_model.dart';
import 'package:tsumiru/src/features/library/domain/category/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/library/presentation/category/controller/edit_category_controller.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_manga_list.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/offline/data/offline_cover_warmer.dart';
import 'package:tsumiru/src/features/offline/data/offline_repository.dart';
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
  int mangaCalls = 0;
  int categoryCalls = 0;
  final mangas = Completer<List<MangaDto>?>();
  final categories = Completer<List<CategoryDto>?>();
  @override
  Future<List<MangaDto>?> getAllLibraryMangas({bool withFirstUnread = true}) {
    mangaCalls++;
    return mangas.future;
  }

  @override
  Future<List<CategoryDto>?> getCategoryList() {
    categoryCalls++;
    return categories.future;
  }
}

MangaDto _manga(String title) => MangaDto(
  id: 1,
  title: title,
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
    inLibrary: true,
    inLibraryAt: '0',
    unreadCount: 1,
  ),
);

CategoryDto _category(String name) => CategoryDto(
  defaultCategory: false,
  id: 4,
  includeInDownload: Enum$IncludeOrExclude.UNSET,
  includeInUpdate: Enum$IncludeOrExclude.UNSET,
  name: name,
  order: 1,
  mangas: Fragment$CategoryDto$mangas(totalCount: 1),
  meta: const [],
);

Future<void> _until(bool Function() done) async {
  final limit = Stopwatch()..start();
  while (!done()) {
    if (limit.elapsed > const Duration(seconds: 10)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late _Store store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    store = _Store();
  });

  ProviderContainer launch(_Repository repository) {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authCredentialsStoreProvider.overrideWith(_Session.new),
        categoryRepositoryProvider.overrideWithValue(repository),
        defaultCategoryIdProvider.overrideWith((ref) async => 0),
        offlineReadDatabaseProvider.overrideWithValue(null),
        offlineSyncProvider.overrideWithValue(null),
        offlineCoverWarmerProvider.overrideWith(_Covers.new),
        libraryCacheStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<void> seed() async {
    final repository = _Repository();
    repository.mangas.complete([_manga('old')]);
    repository.categories.complete([_category('old')]);
    final container = launch(repository);
    container.listen(libraryMangaListProvider, (_, _) {});
    container.listen(categoryControllerProvider, (_, _) {});
    await _until(() => store.files.length == 2);
    container.dispose();
  }

  test('the saved library shows before the server answers', () async {
    await seed();
    final repository = _Repository();
    final container = launch(repository);
    final shown = <String?>[];
    container.listen(libraryMangaListProvider, (_, next) {
      final title = next.value?.single.title;
      if (title != null && shown.lastOrNull != title) shown.add(title);
    });
    container.listen(categoryControllerProvider, (_, _) {});

    await _until(
      () =>
          container.read(libraryMangaListProvider).value != null &&
          container.read(categoryControllerProvider).value != null,
    );
    final cached = container.read(libraryMangaListProvider).value!.single;
    expect(cached.toJson(), _manga('old').toJson());
    expect(
      container.read(categoryControllerProvider).value!.single.name,
      'old',
    );
    expect(repository.mangaCalls, 1);

    repository.mangas.complete([_manga('new')]);
    repository.categories.complete([_category('new')]);
    await _until(
      () =>
          container.read(libraryMangaListProvider).value?.single.title ==
              'new' &&
          container.read(categoryControllerProvider).value?.single.name ==
              'new',
    );
    expect(shown, ['old', 'new']);
    expect(repository.mangaCalls, 1, reason: 'the answer is not refetched');
    expect(repository.categoryCalls, 1);
    await _until(() => store.files['mangas']!.contains('"new"'));
  });

  test('a later refresh asks the server, not the cache', () async {
    await seed();
    final repository = _Repository();
    repository.mangas.complete([_manga('new')]);
    final container = launch(repository);
    container.listen(libraryMangaListProvider, (_, _) {});
    await _until(
      () =>
          container.read(libraryMangaListProvider).value?.single.title == 'new',
    );

    container.invalidate(libraryMangaListProvider);
    final list = await container.read(libraryMangaListProvider.future);
    expect(list!.single.title, 'new');
    expect(repository.mangaCalls, 2);
  });

  test('the saved library stays when the server fails', () async {
    await seed();
    final repository = _Repository();
    final container = launch(repository);
    container.listen(libraryMangaListProvider, (_, _) {});
    await _until(() => container.read(libraryMangaListProvider).value != null);

    repository.mangas.completeError(StateError('server error'));
    await _until(() => container.read(libraryMangaListProvider).hasError);
    expect(
      container.read(libraryMangaListProvider).value!.single.title,
      'old',
    );
  });

  test('copies of another server and damaged copies are ignored', () async {
    final cache = LibraryLaunchCache(store: store, owner: 'a');
    await cache.writeMangas([_manga('old')]);
    expect(await cache.readMangas(), hasLength(1));
    expect(
      await LibraryLaunchCache(store: store, owner: 'b').readMangas(),
      isNull,
    );
    store.files['mangas'] = '{"version":';
    expect(await cache.readMangas(), isNull);
  });

  test('the file store replaces, reads back and clears entries', () async {
    final root = await Directory.systemTemp.createTemp('library-cache-');
    addTearDown(() => root.delete(recursive: true));
    final files = FileLibraryCacheStore(
      () async => Directory('${root.path}/nested'),
    );
    expect(await files.read('mangas'), isNull);
    await files.write('mangas', 'one');
    await files.write('mangas', 'two');
    expect(await files.read('mangas'), 'two');
    await files.clear();
    expect(await files.read('mangas'), isNull);
  });
}
