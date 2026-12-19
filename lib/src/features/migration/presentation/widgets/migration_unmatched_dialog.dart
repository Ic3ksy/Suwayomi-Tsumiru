// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import '../../../../utils/extensions/custom_extensions.dart';
import '../../../../utils/motion/reduce_motion.dart';
import '../../domain/bulk_migration_types.dart';
import '../../domain/chapter_matcher.dart';
import '../migration_block_reason_text.dart';

/// Returns what the user agreed to lose, or null when cancelled.
Future<UnmatchedConsent?> confirmMigrateAnyway(
  BuildContext context,
  BulkMigrationEntry entry,
) {
  final l10n = context.l10n;
  // Only what is listed here may be accepted.
  final chapters = [...entry.unmatchedChapters]
    ..sort((a, b) => a.chapterNumber.compareTo(b.chapterNumber));

  // Captured before the dialog opens, so it matches what is shown.
  final consent = (
    toMangaId: entry.toMangaId!,
    chapterIds: [for (final c in chapters) c.id],
  );

  String stateText(ChapterState c) => [
    if (c.isRead)
      l10n.migrationChapterRead
    else if (c.lastPageRead > 0)
      l10n.migrationChapterInProgress,
    if (c.isBookmarked) l10n.bookmarked,
  ].join(' · ');

  return showDialog<UnmatchedConsent>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.migrationMigrateAnyway),
      content: SizedBox(
        width: 420,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: chapters.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  l10n.migrationMigrateAnywayWarning(
                    chapters.length,
                    entry.toSourceName ?? l10n.unknownSource,
                  ),
                ),
              );
            }
            final chapter = chapters[index - 1];
            final name = chapter.name.trim();
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                name.isNotEmpty
                    ? name
                    : l10n.chapterNumber(
                        formatMigrationChapter(chapter.chapterNumber),
                      ),
              ),
              subtitle: Text(stateText(chapter)),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: context.colorScheme.error,
            foregroundColor: context.colorScheme.onError,
          ),
          onPressed: () => Navigator.of(context).pop(consent),
          child: Text(l10n.migrationMigrateAnyway),
        ),
      ],
    ),
    animationStyle: context.motionStyle,
  );
}
