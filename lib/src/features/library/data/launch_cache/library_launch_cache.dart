// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../constants/enum.dart';
import '../../../../global_providers/global_providers.dart';
import '../../../../utils/crash/diagnostics.dart';
import '../../../../utils/crash/redact_tokens.dart';
import '../../../auth/data/auth_credentials_store.dart';
import '../../../manga_book/domain/manga/manga_model.dart';
import '../../../settings/presentation/server/widget/client/server_port_tile/server_port_tile.dart';
import '../../../settings/presentation/server/widget/client/server_url_tile/server_url_tile.dart';
import '../../domain/category/category_model.dart';
import 'library_cache_store.dart';

/// Null disables the launch cache; main supplies the platform's store.
final libraryCacheStoreProvider = Provider<LibraryCacheStore?>((ref) => null);

/// Null without a store, or while the signed-in account is unknown.
final libraryLaunchCacheProvider = Provider<LibraryLaunchCache?>((ref) {
  final store = ref.watch(libraryCacheStoreProvider);
  if (store == null) return null;
  final authType = ref.watch(authTypeKeyProvider);
  final account = ref.watch(
    authCredentialsStoreProvider.select((value) {
      final binding = value.value?.accountBinding;
      return binding == null
          ? null
          : (binding.catalogId, binding.userId, binding.username);
    }),
  );
  if (authType == AuthType.uiLogin && account == null) return null;
  return LibraryLaunchCache(
    store: store,
    // One account's library must never show for another server or account.
    owner: jsonEncode([
      ref.watch(serverExternalUrlProvider),
      ref.watch(serverLanUrlProvider),
      ref.watch(serverPortProvider),
      ref.watch(serverPortToggleProvider),
      authType?.name,
      if (account != null) ...[account.$1, account.$2, account.$3],
    ]),
  );
});

/// The last server answers, shown at launch until the server answers again.
class LibraryLaunchCache {
  LibraryLaunchCache({required this.store, required this.owner});

  final LibraryCacheStore store;
  final String owner;

  final mangas = LaunchRefresh<LibraryAnswer>();
  final categories = LaunchRefresh<List<CategoryDto>?>();
  final defaultCategoryId = LaunchRefresh<int?>();

  Future<List<MangaDto>?> readMangas() async {
    final list = await _read(
      'mangas',
      (text) => compute(_decodeMangas, (text, owner)),
    );
    return list == null || list.isEmpty ? null : list;
  }

  Future<void> writeMangas(List<MangaDto> mangas) =>
      _write('mangas', () => compute(_encodeMangas, (mangas, owner)));

  Future<List<CategoryDto>?> readCategories() async {
    final list = await _read('categories', (text) async {
      final data = _unwrap(text, owner) as List<dynamic>?;
      return data == null
          ? null
          : [
              for (final e in data)
                CategoryDto.fromJson(e as Map<String, dynamic>),
            ];
    });
    return list == null || list.isEmpty ? null : list;
  }

  Future<void> writeCategories(List<CategoryDto> categories) => _write(
    'categories',
    () async => _wrap([for (final c in categories) c.toJson()], owner),
  );

  Future<int?> readDefaultCategoryId() =>
      _read('default_category', (text) async => _unwrap(text, owner) as int?);

  Future<void> writeDefaultCategoryId(int id) =>
      _write('default_category', () async => _wrap(id, owner));

  // A missing, damaged or outdated copy only means waiting for the server.
  Future<T?> _read<T>(
    String name,
    Future<T?> Function(String text) decode,
  ) async {
    try {
      final text = await store.read(name);
      return text == null ? null : await decode(text);
    } catch (e) {
      _log('read $name failed: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> _write(String name, Future<String> Function() encode) async {
    try {
      await store.write(name, await encode());
    } catch (e) {
      _log('write $name failed: ${e.runtimeType}');
    }
  }

  void _log(String message) => recordDiagnostic(
    redactTokens(
      '[${DateTime.now().toIso8601String()}] library-launch-cache: $message\n',
    ),
  );
}

/// [syncGeneration] is the offline catalogue's when the request was sent.
typedef LibraryAnswer = ({int syncGeneration, List<MangaDto>? mangas});

/// Lets a provider return its cached value, then rebuild once with the answer
/// of the request sent meanwhile. The provider never goes back to loading.
class LaunchRefresh<T> {
  bool _answered = false;
  Future<T>? _settled;
  final _sinceSettled = Stopwatch();

  /// Whether the cache was already superseded, so it must not be shown again.
  bool get answered => _answered;

  void markAnswered() => _answered = true;

  /// The settled request the current rebuild was made for, if any.
  Future<T>? takeSettled() {
    final settled = _settled;
    _settled = null;
    // A paused provider rebuilds late, when the answer may be outdated.
    return _sinceSettled.elapsed < const Duration(seconds: 2) ? settled : null;
  }

  void rebuildWhenSettled(Ref ref, Future<T> request) {
    void settled() {
      // Let the cached value reach its listeners before replacing it.
      Timer.run(() {
        if (!ref.mounted) return;
        _answered = true;
        _settled = request;
        _sinceSettled
          ..reset()
          ..start();
        ref.invalidateSelf();
      });
    }

    unawaited(request.then((_) => settled(), onError: (Object _) => settled()));
  }
}

// Raise when a stored shape changes incompatibly.
const _version = 1;

String _wrap(Object data, String owner) =>
    jsonEncode({'version': _version, 'owner': owner, 'data': data});

Object? _unwrap(String text, String owner) {
  final json = jsonDecode(text) as Map<String, dynamic>;
  return json['version'] == _version && json['owner'] == owner
      ? json['data']
      : null;
}

// Top level so they can run off the UI isolate: a large library is megabytes.
String _encodeMangas((List<MangaDto>, String) input) =>
    _wrap([for (final m in input.$1) m.toJson()], input.$2);

List<MangaDto>? _decodeMangas((String, String) input) {
  final data = _unwrap(input.$1, input.$2) as List<dynamic>?;
  return data == null
      ? null
      : [for (final e in data) MangaDto.fromJson(e as Map<String, dynamic>)];
}
