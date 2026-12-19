// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:graphql/client.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:infinite_scroll_pagination/infinite_scroll_pagination.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/constants/enum.dart';
import 'package:tsumiru/src/features/browse_center/domain/source/source_model.dart';
import 'package:tsumiru/src/features/browse_center/presentation/source_manga_list/controller/source_manga_controller.dart';
import 'package:tsumiru/src/features/browse_center/presentation/source_manga_list/widgets/source_manga_display_view.dart';
import 'package:tsumiru/src/features/library/data/library_replacement.dart';
import 'package:tsumiru/src/features/library/domain/category/category_model.dart';
import 'package:tsumiru/src/features/library/presentation/category/controller/edit_category_controller.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_controller.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_manga_list.dart';
import 'package:tsumiru/src/features/manga_book/data/manga_book/manga_book_repository.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';

import '../../manga_book/reader/reader_test_fixtures.dart';

MangaDto _manga(int id, {bool inLibrary = true}) {
  final manga = testManga().copyWith.call(id: id, title: 'Series $id');
  return manga.copyWith.call(
    user: manga.user.copyWith(inLibrary: inLibrary),
  );
}

class _Repo extends MangaBookRepository {
  _Repo()
    : super(
        GraphQLClient(
          link: HttpLink('http://localhost:0'),
          cache: GraphQLCache(),
        ),
      );

  @override
  Future<List<int>> addMangasToLibrary(List<int> mangaIds) async => mangaIds;
  @override
  Future<MangaDto?> getManga({required int mangaId}) async => _manga(mangaId);
}

class _NoCategories extends CategoryController {
  @override
  Future<List<CategoryDto>?> build() async => const [];
}

class _Uncategorized extends LibraryDefaultCategory {
  @override
  int? build() => 0;
}

class _ListMode extends SourceDisplayMode {
  @override
  DisplayMode? build() => DisplayMode.list;
}

void main() {
  testWidgets('a bulk add shows its series in the library at once', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final replacement = LibraryReplacement()..shown = [_manga(1)];
    var refreshes = 0;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        mangaBookRepositoryProvider.overrideWithValue(_Repo()),
        categoryControllerProvider.overrideWith(_NoCategories.new),
        libraryDefaultCategoryProvider.overrideWith(_Uncategorized.new),
        libraryTrackerNamesProvider.overrideWithValue(const {}),
        sourceDisplayModeProvider.overrideWith(_ListMode.new),
        sourceProvider.overrideWith((ref, id) async => null),
        libraryReplacementProvider.overrideWithValue(replacement),
        libraryMangaListProvider.overrideWith((ref) async {
          refreshes++;
          return const <MangaDto>[];
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(libraryMangaListProvider, (_, _) {});
    final controller = PagingController<int, MangaDto>(
      getNextPageKey: (_) => null,
      fetchPage: (_) async => const [],
    );
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(
      pages: [
        [_manga(8, inLibrary: false), _manga(9, inLibrary: false)],
      ],
      keys: const [1],
      hasNextPage: false,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SourceMangaDisplayView(
              controller: controller,
              sourceId: '1',
              sourceType: SourceType.POPULAR,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Series 8'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Series 9'));
    await tester.pumpAndSettle();
    final before = refreshes;
    await tester.tap(find.byIcon(FluentIcons.heart_24_regular));
    await tester.pumpAndSettle();

    expect(replacement.take(answered: false)?.map((m) => m.id), [1, 8, 9]);
    expect(refreshes, before + 1);
    expect(controller.items?.every((m) => m.user.inLibrary), isTrue);
  });
}
