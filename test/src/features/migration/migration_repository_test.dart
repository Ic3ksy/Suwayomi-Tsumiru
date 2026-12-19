// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:gql/ast.dart';
import 'package:graphql/client.dart';
import 'package:tsumiru/src/features/manga_book/domain/chapter/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/migration/data/migration_repository.dart';
import 'package:tsumiru/src/features/migration/domain/migration_models.dart';

import '../manga_book/reader/reader_test_fixtures.dart';

void main() {
  for (final failTarget in [false, true]) {
    test(
      'dead source uses stored progress; target failure=$failTarget',
      () async {
        final calls = <String>[];
        String? writtenNotes;
        int? writtenId;
        final baseManga = testManga();
        final source = baseManga.copyWith(
          meta: [
            Fragment$MangaDto$meta(key: 'webUI_notes', value: 'My note'),
          ],
        );
        final target = baseManga.copyWith(
          id: 2,
          user: baseManga.user.copyWith(inLibrary: false),
        );
        final oldChapterBase = testChapter();
        final oldChapter = oldChapterBase.copyWith(
          user: oldChapterBase.user.copyWith(isRead: true, lastPageRead: 2),
        );
        final newChapter = testChapter(id: 20).copyWith(mangaId: 2);
        final client = GraphQLClient(
          cache: GraphQLCache(),
          defaultPolicies: DefaultPolicies(
            query: Policies(fetch: FetchPolicy.noCache),
            mutate: Policies(fetch: FetchPolicy.noCache),
          ),
          link: Link.function((request, [forward]) async* {
            final name = request.operation.document.definitions
                .whereType<OperationDefinitionNode>()
                .single
                .name!
                .value;
            calls.add(name);
            switch (name) {
              case 'GetManga':
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Query',
                    'manga': (request.variables['id'] == 1 ? source : target)
                        .toJson(),
                  },
                );
              case 'GetChapterPage':
                expect((request.variables['condition'] as Map)['mangaId'], 1);
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Query',
                    'chapters': {
                      '__typename': 'ChapterNodeList',
                      'nodes': [oldChapter.toJson()],
                      'totalCount': 1,
                      'pageInfo': {
                        '__typename': 'PageInfo',
                        'hasNextPage': false,
                        'hasPreviousPage': false,
                      },
                    },
                  },
                );
              case 'GetChaptersByMangaId':
                final id = (request.variables['input'] as Map)['mangaId'];
                if (id == 1 || failTarget) {
                  yield Response(
                    response: const {},
                    errors: [
                      GraphQLError(
                        message: 'Missing source 2528986671771677900',
                      ),
                    ],
                  );
                } else {
                  yield Response(
                    response: const {},
                    data: {
                      '__typename': 'Mutation',
                      'fetchChapters': {
                        '__typename': 'FetchChaptersPayload',
                        'chapters': [newChapter.toJson()],
                      },
                    },
                  );
                }
              case 'UpdateChapter':
                final input = request.variables['input'] as Map;
                expect(input['id'], 20);
                expect((input['patch'] as Map)['isRead'], true);
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Mutation',
                    'updateChapter': {
                      '__typename': 'UpdateChapterPayload',
                      'chapter': newChapter.toJson(),
                    },
                  },
                );
              case 'GetWebUiMangaMetas':
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Query',
                    'manga': {
                      '__typename': 'MangaType',
                      'meta': [],
                    },
                  },
                );
              case 'SetWebUiMangaMetas':
                final items =
                    (request.variables['input'] as Map)['items'] as List;
                final ids = (items.single as Map)['mangaIds'] as List;
                final metas = (items.single as Map)['metas'] as List;
                for (final m in metas) {
                  if ((m as Map)['key'] == 'webUI_notes') {
                    writtenId = ids.single as int;
                    writtenNotes = m['value'] as String;
                  }
                }
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Mutation',
                    'setMangaMetas': {'__typename': 'SetMangaMetasPayload'},
                  },
                );
              case 'UpdateManga':
                yield Response(
                  response: const {},
                  data: {
                    '__typename': 'Mutation',
                    'updateManga': {
                      '__typename': 'UpdateMangaPayload',
                      'manga': target
                          .copyWith(user: target.user.copyWith(inLibrary: true))
                          .toJson(),
                    },
                  },
                );
              default:
                fail('Unexpected operation: $name');
            }
          }),
        );
        final result = await MigrationRepositoryImpl(
          client,
        ).copyMangaData(1, 2, const MigrationOption(migrateCategories: false));
        expect(
          result.success,
          !failTarget,
          reason: '${result.error} ${result.warnings.join('; ')}',
        );
        expect(calls, contains('GetChapterPage'));
        if (failTarget) {
          expect(calls, isNot(contains('UpdateManga')));
        } else {
          expect(result.migratedChapters, 1);
          expect(
            calls.indexOf('UpdateManga'),
            greaterThan(calls.indexOf('UpdateChapter')),
          );
          expect(writtenNotes, 'My note');
          expect(writtenId, 2);
        }
      },
    );
  }

  group('unmatched chapters', () {
    // Chapter 10 matches; read 11 and bookmarked 12 do not exist on the target.
    Future<(MigrationCopyResult, List<String>)> copy(List<int> accepted) async {
      final calls = <String>[];
      final manga = testManga();
      final chapter = testChapter();
      final matched = chapter.copyWith(
        id: 10,
        user: chapter.user.copyWith(isRead: true),
      );
      final read = matched.copyWith(id: 11, chapterNumber: 11);
      final bookmarked = chapter.copyWith(
        id: 12,
        chapterNumber: 12,
        user: chapter.user.copyWith(isBookmarked: true),
      );
      final target = chapter.copyWith(id: 20, mangaId: 2);
      final client = GraphQLClient(
        cache: GraphQLCache(),
        defaultPolicies: DefaultPolicies(
          query: Policies(fetch: FetchPolicy.noCache),
          mutate: Policies(fetch: FetchPolicy.noCache),
        ),
        link: Link.function((request, [forward]) async* {
          final name = request.operation.document.definitions
              .whereType<OperationDefinitionNode>()
              .single
              .name!
              .value;
          calls.add(name);
          yield Response(
            response: const {},
            data: switch (name) {
              'GetManga' => {
                '__typename': 'Query',
                'manga':
                    (request.variables['id'] == 1
                            ? manga
                            : manga.copyWith(
                                id: 2,
                                user: manga.user.copyWith(inLibrary: false),
                              ))
                        .toJson(),
              },
              'GetChapterPage' => {
                '__typename': 'Query',
                'chapters': {
                  '__typename': 'ChapterNodeList',
                  'nodes': [
                    matched.toJson(),
                    read.toJson(),
                    bookmarked.toJson(),
                  ],
                  'totalCount': 3,
                  'pageInfo': {
                    '__typename': 'PageInfo',
                    'hasNextPage': false,
                    'hasPreviousPage': false,
                  },
                },
              },
              'GetChaptersByMangaId' => {
                '__typename': 'Mutation',
                'fetchChapters': {
                  '__typename': 'FetchChaptersPayload',
                  'chapters': [target.toJson()],
                },
              },
              'UpdateChapter' => {
                '__typename': 'Mutation',
                'updateChapter': {
                  '__typename': 'UpdateChapterPayload',
                  'chapter': target.toJson(),
                },
              },
              'GetWebUiMangaMetas' => {
                '__typename': 'Query',
                'manga': {'__typename': 'MangaType', 'meta': []},
              },
              'SetWebUiMangaMetas' => {
                '__typename': 'Mutation',
                'setMangaMetas': {'__typename': 'SetMangaMetasPayload'},
              },
              'UpdateManga' => {
                '__typename': 'Mutation',
                'updateManga': {
                  '__typename': 'UpdateMangaPayload',
                  'manga': manga.copyWith(id: 2).toJson(),
                },
              },
              _ => fail('Unexpected operation: $name'),
            },
          );
        }),
      );
      final result = await MigrationRepositoryImpl(client).copyMangaData(
        1,
        2,
        MigrationOption(
          migrateCategories: false,
          acceptedUnmatchedChapterIds: accepted,
        ),
      );
      return (result, calls);
    }

    test('all accepted: the rest is copied and the copy succeeds', () async {
      final (result, calls) = await copy([11, 12]);
      expect(result.success, isTrue, reason: '${result.warnings}');
      expect(result.migratedChapters, 1);
      expect(result.warnings.single, contains('2 chapter(s)'));
      expect(calls, contains('UpdateManga'));
    });

    for (final accepted in [<int>[], [11], [10, 99]]) {
      test('accepting $accepted still fails and keeps the source', () async {
        final (result, calls) = await copy(accepted);
        expect(result.success, isFalse);
        expect(
          result.warnings.last,
          contains('${accepted.contains(11) ? 1 : 2} chapter(s)'),
        );
        expect(result.warnings.last, contains('kept the source'));
        expect(calls, isNot(contains('UpdateManga')));
      });
    }
  });
}
