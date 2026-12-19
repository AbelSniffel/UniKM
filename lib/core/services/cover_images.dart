import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../database/database.dart';
import 'sync_entry_fingerprint.dart';

/// Covers live flat in `images/` beside the default database, named after the
/// game's normalized title, so games sharing a title share one file.
abstract final class CoverImages {
  static final _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static final _edgeDashes = RegExp(r'^-+|-+$');

  /// The file name, without extension, for [title]'s cover: lowercase
  /// letters and digits joined by dashes. Empty when the title has none.
  static String stem(String title) {
    final slug = title
        .toLowerCase()
        .replaceAll(_separators, '-')
        .replaceAll(_edgeDashes, '');
    return slug.runes.length <= 80
        ? slug
        : String.fromCharCodes(slug.runes.take(80)).replaceAll(_edgeDashes, '');
  }

  /// `images/` beside the default database, created on demand. Keeping it
  /// next to the database lets the whole data folder be moved in one go.
  static Future<Directory> directory() async {
    final dir = Directory(
      p.join(p.dirname(await AppDatabase.getDatabasePath()), 'images'),
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Stores a copy of the image at [path] in [directory], named after it,
  /// and returns the stored file's path.
  static Future<String> storeFile(String path) async => (await store(
    await directory(),
    p.basenameWithoutExtension(path),
    p.extension(path),
    await File(path).readAsBytes(),
  )).file.path;

  /// Stores [bytes] as [title]'s cover in [dir]. An identical image already
  /// under the title's name is reused; a different one keeps its file and
  /// this image gets a short content hash appended. Never overwrites, so
  /// [created] tells whether the file is new.
  static Future<({File file, bool created})> store(
    Directory dir,
    String title,
    String extension,
    List<int> bytes,
  ) async {
    final hash = SyncEntryFingerprint.hashBytes(bytes);
    final ext = extension.isEmpty ? '.img' : extension.toLowerCase();
    final name = stem(title);
    final candidates = [
      if (name.isNotEmpty) ...[name, '$name-${hash.substring(0, 8)}'],
      hash,
    ];
    for (final candidate in candidates) {
      final file = File(p.join(dir.path, '$candidate$ext'));
      if (!await file.exists()) {
        await file.writeAsBytes(bytes, flush: true);
        return (file: file, created: true);
      }
      if (candidate == candidates.last ||
          SyncEntryFingerprint.hashBytes(await file.readAsBytes()) == hash) {
        return (file: file, created: false);
      }
    }
    throw StateError('unreachable');
  }

  /// Renames [old] to [title]'s cover name in [dir], as [store] would name
  /// it; null when that name is taken or the rename fails.
  static Future<File?> _renameInto(
    Directory dir,
    String title,
    String extension,
    File old,
  ) async {
    final name = stem(title);
    if (name.isEmpty) return null;
    final ext = extension.isEmpty ? '.img' : extension.toLowerCase();
    final file = File(p.join(dir.path, '$name$ext'));
    if (await file.exists()) return null;
    try {
      return await old.rename(file.path);
    } on FileSystemException {
      return null;
    }
  }

  static const _legacyFolders = ['steam', 'sync'];

  /// Moves covers out of the old `images/steam` (Steam app ID names) and
  /// `images/sync` (content hash names) folders into [root], renamed after
  /// their game, and points [db]'s games at them. Logical sync versions are
  /// kept, since the images themselves do not change.
  ///
  /// Other databases sharing the folder may still point at the old paths, so
  /// a missing old file is looked up in [root] by title or file name, and
  /// files no game here uses move to [root] unchanged. A cover found nowhere
  /// is gone, so its path is cleared rather than looked for on every open.
  ///
  /// [onProgress] gets (covers done, covers total), first with 0 done, only
  /// when there is a file to move.
  static Future<void> migrateLegacyFolders(
    AppDatabase db, {
    Directory? root,
    void Function(int done, int total)? onProgress,
  }) async {
    final dir = root ?? await directory();
    final legacy = {
      for (final name in _legacyFolders) p.normalize(p.join(dir.path, name)),
    };
    final games = db.games;
    final rows =
        await (db.selectOnly(games)
              ..addColumns([games.id, games.title, games.coverImage])
              ..where(games.coverImage.like('%images%')))
            .get();
    final pending = [
      for (final row in rows)
        if (SyncEntryFingerprint.coverFile(row.read(games.coverImage)!)
            case final old when legacy.contains(p.normalize(old.parent.path)))
          (row: row, old: old),
    ];
    // A file only one game uses is renamed in place: copying, hashing and
    // flushing every cover made the first 1.4.0 launch slow on large
    // libraries. Shared files are copied, so each game finds its own.
    final uses = <String, int>{};
    for (final (:old, row: _) in pending) {
      uses.update(old.path, (n) => n + 1, ifAbsent: () => 1);
    }
    final exists = {
      for (final path in uses.keys) path: await File(path).exists(),
    };
    if (exists.containsValue(true) ||
        legacy.any((path) => Directory(path).existsSync())) {
      onProgress?.call(0, pending.length);
    }
    final updates = <int, String>{};
    final moved = <String>{};
    var done = 0;
    for (final (:row, :old) in pending) {
      if (done > 0 && done % 20 == 0) onProgress?.call(done, pending.length);
      done++;
      final title = row.read(games.title)!;
      final ext = p.extension(old.path);
      File? target;
      if (exists[old.path]!) {
        target = uses[old.path] == 1
            ? await _renameInto(dir, title, ext, old)
            : null;
        if (target == null) {
          target = (await store(dir, title, ext, await old.readAsBytes())).file;
          moved.add(old.path);
        }
      } else {
        for (final name in {'${stem(title)}$ext', p.basename(old.path)}) {
          final file = File(p.join(dir.path, name));
          if (await file.exists()) {
            target = file;
            break;
          }
        }
      }
      // Not found anywhere: the game shows no cover, as it already did.
      updates[row.read(games.id)!] = target?.path ?? '';
    }

    if (updates.isNotEmpty) {
      await db.transaction(() async {
        final versions = await db.getSyncRecords();
        await db.batch((batch) {
          for (final MapEntry(key: id, value: path) in updates.entries) {
            batch.update(
              games,
              GamesCompanion(coverImage: Value(path)),
              where: (game) => game.id.equals(id),
            );
          }
        });
        await db.restoreSyncRecordVersions([
          for (final record in versions)
            if (updates.containsKey(record['id'])) record,
        ]);
      });
    }

    for (final path in moved) {
      await _tryDelete(File(path));
    }
    for (final path in legacy) {
      final folder = Directory(path);
      if (!await folder.exists()) continue;
      await for (final entity in folder.list(followLinks: false)) {
        if (entity is! File) continue;
        final target = File(p.join(dir.path, p.basename(entity.path)));
        if (!await target.exists()) {
          await entity.rename(target.path);
        } else if (SyncEntryFingerprint.hashBytes(await target.readAsBytes()) ==
            SyncEntryFingerprint.hashBytes(await entity.readAsBytes())) {
          await _tryDelete(entity);
        }
      }
      try {
        await folder.delete();
      } on FileSystemException {
        // Left in place while it still holds anything.
      }
    }
  }

  static Future<void> _tryDelete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A locked or already removed file only costs disk space.
    }
  }
}
