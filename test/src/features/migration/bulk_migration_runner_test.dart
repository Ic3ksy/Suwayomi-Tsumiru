// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/migration/data/bulk_migration_runner.dart';
import 'package:tsumiru/src/features/migration/data/migration_journal.dart';
import 'package:tsumiru/src/features/migration/data/migration_repository.dart';
import 'package:tsumiru/src/features/migration/domain/bulk_migration_types.dart';
import 'package:tsumiru/src/features/migration/domain/chapter_matcher.dart';
import 'package:tsumiru/src/features/migration/domain/concurrency.dart';
import 'package:tsumiru/src/features/migration/domain/migration_models.dart';

/// Controllable fake — records copy/remove calls and can be told to fail.
class FakeMigrationRepository implements MigrationRepository {
  final List<int> copyCalls = [];
  final List<int> removeCalls = [];

  /// Records the overwrite flag each copy was called with, keyed by fromMangaId.
  final Map<int, bool> copyOverwriteFlags = {};

  /// Accepted chapter IDs of each copy, in call order.
  final List<List<int>> copyAccepted = [];

  /// fromMangaId → number of times to fail copy before succeeding.
  final Map<int, int> copyFailuresRemaining;
  final Set<int> removeShouldFail;
  final bool sourceInLibrary;

  /// fromMangaId → preflight result to return.
  final Map<int, MigrationMergePreflight> preflights;

  FakeMigrationRepository({
    Map<int, int>? copyFailuresRemaining,
    Set<int>? removeShouldFail,
    Map<int, MigrationMergePreflight>? preflights,
    this.sourceInLibrary = true,
  }) : copyFailuresRemaining = copyFailuresRemaining ?? {},
       removeShouldFail = removeShouldFail ?? {},
       preflights = preflights ?? {};

  @override
  Future<MigrationMergePreflight> preflightMerge(
    int fromMangaId,
    int toMangaId,
  ) async =>
      preflights[fromMangaId] ??
      const MigrationMergePreflight(targetInLibrary: false);

  @override
  Future<MigrationCopyResult> copyMangaData(
    int fromMangaId,
    int toMangaId,
    MigrationOption options, [
    BuildContext? context,
  ]) async {
    copyCalls.add(fromMangaId);
    copyOverwriteFlags[fromMangaId] = options.overwriteExistingTracking;
    copyAccepted.add(options.acceptedUnmatchedChapterIds);
    final remaining = copyFailuresRemaining[fromMangaId] ?? 0;
    if (remaining > 0) {
      copyFailuresRemaining[fromMangaId] = remaining - 1;
      return MigrationCopyResult(
        success: false,
        sourceInLibrary: sourceInLibrary,
        warnings: const ['simulated copy failure'],
      );
    }
    return MigrationCopyResult(
      success: true,
      sourceInLibrary: sourceInLibrary,
      migratedChapters: 3,
      copiedSourceRecordIds: const [700],
    );
  }

  @override
  Future<({bool success, List<String> warnings})> removeSourceManga(
    int fromMangaId, {
    List<int> copiedSourceRecordIds = const [],
  }) async {
    removeCalls.add(fromMangaId);
    if (removeShouldFail.contains(fromMangaId)) {
      return (success: false, warnings: const ['simulated remove failure']);
    }
    return (success: true, warnings: const <String>[]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');

  @override
  Future<void> cancelMigration() async {}
}

BulkMigrationEntry entry(int from, {int? to, String? fromSourceId}) {
  final e = BulkMigrationEntry(
    fromMangaId: from,
    fromTitle: 'M$from',
    fromSourceId: fromSourceId,
  );
  if (to != null) {
    e.toMangaId = to;
    e.toTitle = 'T$to';
    e.confidence = 1.0;
    e.phase = BulkEntryPhase.ready;
  }
  return e;
}

BulkMigrationRunner makeRunner({
  required FakeMigrationRepository repo,
  required MigrationJournal journal,
  required List<BulkMigrationEntry> entries,
  MigrationOption options = const MigrationOption(),
  DirtyGate? dirtyGate,
  bool Function()? isSessionCurrent,
  Future<void> Function(int, int, MigrationOption)? migrateLocalState,
  bool Function()? isReauthNeeded,
  Future<void> Function(CancelToken)? waitAuthReady,
  BulkMatcher? matcher,
  Future<void> Function(int)? onSourceRemoved,
  Future<void> Function(int, int, {required bool sourceRemoved})? onMigrated,
  Future<List<ChapterState>?> Function(int)? loadTargetChapters,
  Future<List<ChapterState>?> Function(int)? loadSourceChapters,
}) => BulkMigrationRunner(
  repo: repo,
  journal: journal,
  isSessionCurrent: isSessionCurrent,
  migrateLocalState: migrateLocalState,
  options: options,
  entries: entries,
  matcher:
      matcher ??
      (e, t) async => MatchOutcome(toMangaId: e.toMangaId, confidence: 1.0),
  loadTargetChapters: loadTargetChapters,
  loadSourceChapters: loadSourceChapters,
  dirtyGate: dirtyGate ?? (id, t) async => true,
  isReauthNeeded: isReauthNeeded ?? () => false,
  waitAuthReady: waitAuthReady ?? (t) async {},
  onSourceRemoved: onSourceRemoved,
  onMigrated: onMigrated,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MigrationJournal journal;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    journal = MigrationJournal(await SharedPreferences.getInstance());
  });

  group('onMigrated', () {
    Future<(List<(int, int, bool)>, BulkEntryPhase)> commit(
      FakeMigrationRepository repo, {
      required bool deleteSource,
      bool fails = false,
    }) async {
      final calls = <(int, int, bool)>[];
      late final BulkMigrationRunner runner;
      runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 2)],
        loadTargetChapters: (_) async => const [
          ChapterState(
            id: 1,
            chapterNumber: 1,
            name: '1',
            isRead: false,
            isBookmarked: false,
            lastPageRead: 0,
          ),
        ],
        onMigrated: (from, to, {required sourceRemoved}) async {
          expect(runner.entries.single.phase, isNot(BulkEntryPhase.done));
          calls.add((from, to, sourceRemoved));
          if (fails) throw StateError('hook failed');
        },
      );
      await runner.commitOne(1, deleteSource: deleteSource);
      return (calls, runner.entries.single.phase);
    }

    test('reports a migration and a copy before they are done', () async {
      final migrated = await commit(
        FakeMigrationRepository(),
        deleteSource: true,
      );
      expect(migrated.$1, [(1, 2, true)]);
      expect(migrated.$2, BulkEntryPhase.done);
      final copied = await commit(
        FakeMigrationRepository(),
        deleteSource: false,
      );
      expect(copied.$1, [(1, 2, false)]);
      expect(copied.$2, BulkEntryPhase.done);
    });

    test('is silent when the copy or the removal fails', () async {
      for (final repo in [
        FakeMigrationRepository(copyFailuresRemaining: {1: 1}),
        FakeMigrationRepository(removeShouldFail: {1}),
      ]) {
        final result = await commit(repo, deleteSource: true);
        expect(result.$1, isEmpty);
        expect(result.$2, BulkEntryPhase.failed);
      }
    });

    test('its failure does not fail the migration', () async {
      for (final deleteSource in [true, false]) {
        final result = await commit(
          FakeMigrationRepository(),
          deleteSource: deleteSource,
          fails: true,
        );
        expect(result.$1, hasLength(1));
        expect(result.$2, BulkEntryPhase.done);
        expect(journal.entryFor(1), isNull);
      }
    });
  });

  test(
    'account journals survive restart without adopting another account or legacy data',
    () async {
      final prefs = await SharedPreferences.getInstance();
      const entry = MigrationJournalEntry(
        fromMangaId: 1,
        toMangaId: 2,
        state: MigrationPairState.copying,
        options: MigrationOption(),
      );
      await journal.put(entry);
      final legacy = prefs.getString(MigrationJournal.prefsKey);
      final first = MigrationJournal(prefs, accountId: 'account-a');
      final second = MigrationJournal(prefs, accountId: 'account-b');
      expect(first.entries(), isEmpty);
      expect(second.entries(), isEmpty);
      await first.put(entry);
      await second.put(entry.copyWith(state: MigrationPairState.copied));
      expect(
        MigrationJournal(prefs, accountId: 'account-a').entryFor(1)!.state,
        MigrationPairState.copying,
      );
      expect(
        MigrationJournal(prefs, accountId: 'account-b').entryFor(1)!.state,
        MigrationPairState.copied,
      );
      expect(prefs.getString(MigrationJournal.prefsKey), legacy);
    },
  );

  group('commit — Migrate', () {
    test('copies then removes, marks done, clears journal', () async {
      final repo = FakeMigrationRepository();
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100)],
      );
      await runner.commit(deleteSource: true);
      expect(runner.entries.single.phase, BulkEntryPhase.done);
      expect(repo.copyCalls, [1]);
      expect(repo.removeCalls, [1]);
      expect(journal.entries(), isEmpty);
    });

    test('copy failure keeps the source and does NOT remove', () async {
      final repo = FakeMigrationRepository(copyFailuresRemaining: {1: 1});
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100)],
      );
      await runner.commit(deleteSource: true);
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(repo.removeCalls, isEmpty);
      expect(journal.entryFor(1)!.state, MigrationPairState.failed);
    });

    test('two concurrent commitOne calls on one entry produce one copy', () async {
      final repo = FakeMigrationRepository();
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100)],
      );
      await Future.wait([
        runner.commitOne(1, deleteSource: false),
        runner.commitOne(1, deleteSource: false),
      ]);
      expect(repo.copyCalls, [1]);
      expect(runner.entries.single.phase, BulkEntryPhase.done);
    });

    test('concurrent Copy and Migrate rows keep their own modes', () async {
      final repo = FakeMigrationRepository();
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100), entry(2, to: 200)],
      );
      await Future.wait([
        runner.commitOne(1, deleteSource: false),
        runner.commitOne(2, deleteSource: true),
      ]);
      expect(runner.entries[0].phase, BulkEntryPhase.done);
      expect(runner.entries[1].phase, BulkEntryPhase.done);
      expect(repo.copyCalls, unorderedEquals([1, 2]));
      expect(
        repo.removeCalls,
        contains(2),
        reason: 'the Migrate row original is removed',
      );
      expect(
        repo.removeCalls,
        isNot(contains(1)),
        reason: 'the Copy row original is kept',
      );
    });

    test(
      'commitOne approves a needsReview match while bulk commit leaves it',
      () async {
        final repo = FakeMigrationRepository();
        final runner = makeRunner(
          repo: repo,
          journal: journal,
          entries: [entry(1, to: 100)..phase = BulkEntryPhase.needsReview],
        );
        await runner.commit(deleteSource: false);
        expect(repo.copyCalls, isEmpty);
        expect(runner.entries.single.phase, BulkEntryPhase.needsReview);
        await runner.commitOne(1, deleteSource: false);
        expect(repo.copyCalls, [1]);
        expect(runner.entries.single.phase, BulkEntryPhase.done);
      },
    );

  });

  group('self-target refusal', () {
    test('self-targets are refused and never committed', () async {
      Future<void> check({required bool deleteSource}) async {
        final repo = FakeMigrationRepository();
        final runner = makeRunner(
          repo: repo,
          journal: journal,
          entries: [
            entry(1, fromSourceId: 's1'),
            entry(2, fromSourceId: 's1'),
          ],
        );
        runner.overrideTarget(1, 1, 'M1', toSourceId: 's1');
        runner.overrideTarget(2, 200, 'T200', toSourceId: 's1');
        await runner.commit(deleteSource: deleteSource);
        expect(repo.copyCalls, isEmpty);
        expect(repo.removeCalls, isEmpty);
        for (final e in runner.entries) {
          expect(e.phase, BulkEntryPhase.failed);
          expect(e.blocksMigrate, isTrue);
          expect(e.blockKind, MigrationBlockKind.selfTarget);
          expect(e.message, isNull);
        }
      }

      await check(deleteSource: true);
      await check(deleteSource: false);
    });
  });

  group('migrate anyway', () {
    ChapterState chapter(int id, double number, {bool read = false}) =>
        ChapterState(
          id: id,
          chapterNumber: number,
          name: 'c$number',
          isRead: read,
          isBookmarked: false,
          lastPageRead: 0,
        );

    late List<ChapterState> source;
    setUp(() => source = [chapter(5, 5, read: true), chapter(6, 6, read: true)]);

    BulkMigrationRunner build(
      FakeMigrationRepository repo, {
      Future<List<ChapterState>?> Function(int)? target,
      DirtyGate? dirtyGate,
      BulkMigrationEntry? row,
    }) => makeRunner(
      repo: repo,
      journal: journal,
      entries: [row ?? entry(1, to: 100)],
      dirtyGate: dirtyGate,
      loadTargetChapters: target ?? (_) async => [chapter(10, 1)],
      loadSourceChapters: (_) async => source,
    );

    test('migrates and removes the source once every chapter is accepted', () async {
      final repo = FakeMigrationRepository();
      final runner = build(repo);
      await runner.inspectTarget(1);
      final e = runner.entries.single;
      expect(e.unmatchedChapters.map((c) => c.id), [5, 6]);
      expect(e.blocksMigrate, isTrue);
      expect(e.canMigrateAnyway, isTrue);
      expect(runner.isMigratable(e), isFalse);
      await runner.commitOne(
        1,
        deleteSource: true,
        consent: (toMangaId: 100, chapterIds: [5, 6]),
      );
      expect(e.phase, BulkEntryPhase.done);
      expect(repo.copyAccepted, [
        [5, 6],
      ]);
      expect(repo.removeCalls, [1]);
      expect(journal.entries(), isEmpty);
    });

    test('refuses when a chapter was not accepted', () async {
      for (final accepted in [<int>[], [5]]) {
        final repo = FakeMigrationRepository();
        final runner = build(repo);
        await runner.commitOne(
          1,
          deleteSource: true,
          consent: (toMangaId: 100, chapterIds: accepted),
        );
        expect(runner.entries.single.phase, BulkEntryPhase.failed);
        expect(repo.copyCalls, isEmpty);
        expect(repo.removeCalls, isEmpty);
      }
    });

    test('never bypasses another block', () async {
      final blocked = <MigrationBlockKind, BulkMigrationRunner Function(FakeMigrationRepository)>{
        MigrationBlockKind.targetEmpty: (repo) =>
            build(repo, target: (_) async => const []),
        MigrationBlockKind.targetChaptersUnavailable: (repo) =>
            build(repo, target: (_) async => null),
        MigrationBlockKind.selfTarget: (repo) =>
            build(repo, row: entry(1, to: 1)),
      };
      for (final MapEntry(:key, :value) in blocked.entries) {
        final repo = FakeMigrationRepository();
        final runner = value(repo);
        await runner.commitOne(
          1,
          deleteSource: true,
          consent: (
            toMangaId: runner.entries.single.toMangaId!,
            chapterIds: [5, 6],
          ),
        );
        expect(runner.entries.single.blockKind, key);
        expect(runner.entries.single.canMigrateAnyway, isFalse);
        expect(runner.entries.single.phase, BulkEntryPhase.failed);
        expect(repo.copyCalls, isEmpty);
        expect(repo.removeCalls, isEmpty);
      }
    });

    test('the batch action still refuses the row', () async {
      final repo = FakeMigrationRepository();
      final runner = build(repo);
      await runner.commit(deleteSource: true);
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(repo.copyCalls, isEmpty);
    });

    test('a copy never carries an acceptance', () async {
      final repo = FakeMigrationRepository();
      await build(repo).commitOne(
        1,
        deleteSource: false,
        consent: (toMangaId: 100, chapterIds: [5, 6]),
      );
      expect(repo.copyAccepted, [isEmpty]);
      expect(repo.removeCalls, isEmpty);
    });

    test('Retry needs a new acceptance, which rechecks the chapters', () async {
      final repo = FakeMigrationRepository(copyFailuresRemaining: {1: 1});
      final runner = build(repo);
      Future<void> accept(List<int> ids) => runner.commitOne(
        1,
        deleteSource: true,
        consent: (toMangaId: 100, chapterIds: ids),
      );
      final e = runner.entries.single;
      await accept([5, 6]);
      expect(e.phase, BulkEntryPhase.failed);
      expect(repo.copyCalls, [1]);

      await runner.retryOne(1);
      expect(e.phase, BulkEntryPhase.failed);
      expect(e.canMigrateAnyway, isTrue);
      expect(repo.copyCalls, [1], reason: 'the first consent is spent');

      source = [...source, chapter(7, 7, read: true)];
      await accept([5, 6]);
      expect(e.phase, BulkEntryPhase.failed);
      expect(e.unmatchedChapters.map((c) => c.id), [5, 6, 7]);
      expect(repo.copyCalls, [1], reason: 'chapter 7 was never shown');

      await accept([5, 6, 7]);
      expect(e.phase, BulkEntryPhase.done);
      expect(repo.removeCalls, [1]);
    });

    test('a target changed since the confirmation is refused', () async {
      final repo = FakeMigrationRepository();
      final runner = build(repo);
      await runner.inspectTarget(1);
      // Same chapters missing on the new target, so only the target differs.
      runner.overrideTarget(1, 200, 'T200');
      await runner.commitOne(
        1,
        deleteSource: true,
        consent: (toMangaId: 100, chapterIds: [5, 6]),
      );
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(repo.copyCalls, isEmpty);
      expect(repo.removeCalls, isEmpty);
      expect(journal.entries(), isEmpty);
    });

    test('a target changed while waiting for a slot is refused', () async {
      final repo = FakeMigrationRepository();
      final runner = build(repo);
      final gate = Completer<void>();
      final held = [
        for (var i = 0; i < 3; i++)
          runner.semaphore.withPermit(() => gate.future, CancelToken()),
      ];
      final commit = runner.commitOne(
        1,
        deleteSource: true,
        consent: (toMangaId: 100, chapterIds: [5, 6]),
      );
      await pumpEventQueue();
      runner.entries.single.toMangaId = 200;
      gate.complete();
      await Future.wait([...held, commit]);
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(repo.copyCalls, isEmpty);
      expect(repo.removeCalls, isEmpty);
    });

    test('a chapter found missing while queued drops the acceptance', () async {
      final repo = FakeMigrationRepository();
      late final BulkMigrationRunner runner;
      runner = build(
        repo,
        dirtyGate: (_, _) async {
          runner.entries.single.unmatchedChapters = [
            ...source,
            chapter(7, 7, read: true),
          ];
          return true;
        },
      );
      await runner.commitOne(
        1,
        deleteSource: true,
        consent: (toMangaId: 100, chapterIds: [5, 6]),
      );
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(repo.copyCalls, isEmpty);
    });

    test('the journal keeps the acceptance for recovery', () async {
      final prefs = await SharedPreferences.getInstance();
      await journal.put(
        const MigrationJournalEntry(
          fromMangaId: 1,
          toMangaId: 100,
          state: MigrationPairState.copying,
          options: MigrationOption(acceptedUnmatchedChapterIds: [5, 6]),
        ),
      );
      final restarted = MigrationJournal(prefs);
      expect(
        restarted.entryFor(1)!.options.acceptedUnmatchedChapterIds,
        [5, 6],
      );
      final repo = FakeMigrationRepository();
      await makeRunner(repo: repo, journal: restarted, entries: []).recover();
      expect(repo.copyAccepted, [
        [5, 6],
      ]);
      expect(repo.removeCalls, [1]);
    });

    test('a journal written before this option still loads', () async {
      final options = const MigrationOption(migrateTracking: true).toJson()
        ..remove('acceptedUnmatchedChapterIds');
      SharedPreferences.setMockInitialValues({
        MigrationJournal.prefsKey: jsonEncode([
          {'from': 1, 'to': 2, 'state': 'copying', 'opts': options, 'recs': []},
        ]),
      });
      final old = MigrationJournal(await SharedPreferences.getInstance());
      expect(old.entryFor(1)!.options.migrateTracking, isTrue);
      expect(old.entryFor(1)!.options.acceptedUnmatchedChapterIds, isEmpty);
    });
  });

  group('retryOne', () {
    test('retry re-inspects a transient source chapter-load failure', () async {
      var sourceCalls = 0;
      final repo = FakeMigrationRepository();
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100)],
        loadTargetChapters: (_) async => const [
          ChapterState(
            id: 10,
            chapterNumber: 1,
            name: 'c1',
            isRead: false,
            isBookmarked: false,
            lastPageRead: 0,
          ),
        ],
        loadSourceChapters: (_) async {
          if (sourceCalls++ == 0) throw Exception('flaky network');
          return const <ChapterState>[];
        },
      );
      await runner.commit(deleteSource: true);
      expect(runner.entries.single.phase, BulkEntryPhase.failed);
      expect(runner.entries.single.blocksMigrate, isTrue);
      await runner.retryOne(1);
      expect(runner.entries.single.phase, BulkEntryPhase.done);
      expect(repo.copyCalls, [1]);
      expect(repo.removeCalls, [1]);
    });
  });

  group('dirty-state gate', () {
    test('blocks removal when the source is dirty', () async {
      final repo = FakeMigrationRepository();
      final runner = makeRunner(
        repo: repo,
        journal: journal,
        entries: [entry(1, to: 100)],
        dirtyGate: (id, t) async => false,
      );
      await runner.commit(deleteSource: true);
      expect(runner.entries.single.phase, BulkEntryPhase.dirtyBlocked);
      expect(repo.copyCalls, isEmpty);
      expect(repo.removeCalls, isEmpty);
    });
  });

  group('recovery (simulated mid-batch kill)', () {
    test('copied → resume revalidates with a fresh copy, then removes', () async {
      // Journal copy may predate newer reads; recovery recopies before removing.
      await journal.put(
        const MigrationJournalEntry(
          fromMangaId: 1,
          toMangaId: 100,
          state: MigrationPairState.copied,
          options: MigrationOption(deleteSource: true),
          copiedSourceRecordIds: [700],
        ),
      );
      final repo = FakeMigrationRepository();
      final runner = makeRunner(repo: repo, journal: journal, entries: []);
      await runner.recover();
      expect(repo.copyCalls, [1], reason: 'removal needs a fresh copy');
      expect(repo.removeCalls, [1]);
      expect(journal.entries(), isEmpty);
    });

    test('copying → resume re-runs copy (idempotent) then removes', () async {
      await journal.put(
        const MigrationJournalEntry(
          fromMangaId: 1,
          toMangaId: 100,
          state: MigrationPairState.copying,
          options: MigrationOption(deleteSource: true),
        ),
      );
      final repo = FakeMigrationRepository();
      final runner = makeRunner(repo: repo, journal: journal, entries: []);
      await runner.recover();
      expect(repo.copyCalls, [1], reason: 'copy not proven — redo it');
      expect(repo.removeCalls, [1]);
      expect(journal.entries(), isEmpty);
    });
  });
}
