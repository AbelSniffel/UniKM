import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../../core/database/database.dart';
import '../../core/services/cover_images.dart';
import '../../core/services/encrypted_db_session.dart';
import '../../core/services/encryption_manager.dart';
import '../../core/services/legacy_db_converter.dart';
import '../../core/services/logging.dart';

/// An initialized connection and the persistence session that owns its file.
class const OpenedDatabase({
  required final AppDatabase database,
  required final LegacyDbConversionResult conversion,
  final EncryptedDbSession? encryptedSession,
});

/// Saving an encrypted database failed while closing it. [reopened] is its
/// decrypted copy opened again, with every edit, for the caller to keep using.
class const SaveOnCloseException(final Object error, final AppDatabase reopened)
    implements Exception {
  @override
  String toString() => 'Could not save the encrypted database: $error';
}

/// What the loader is doing beyond a plain open, for the loading screen.
enum DatabaseOpenStage { upgrading, movingCovers }

/// Reports a [DatabaseOpenStage]; [done] and [total] count covers while
/// they move.
typedef DatabaseOpenProgress = void Function(
  DatabaseOpenStage stage, {
  int done,
  int total,
});

/// Opens and closes database files without depending on dialogs or providers.
/// Startup and database switching share migration and initialization behavior.
class const DatabaseSessionLoader() {
  static String basePath(String selectedPath) =>
      selectedPath.toLowerCase().endsWith('.enc')
      ? selectedPath.substring(0, selectedPath.length - 4)
      : selectedPath;

  Future<AppDatabase> createPlain(String path) async {
    await File(path).parent.create(recursive: true);
    return _initialize(path);
  }

  Future<OpenedDatabase> openPlain(
    String path, {
    bool mustExist = false,
    DatabaseOpenProgress? onProgress,
  }) async {
    final file = File(path);
    if (mustExist && !file.existsSync()) {
      throw FileSystemException('Database file not found', path);
    }
    _reportUpgrade(path, onProgress);
    final conversion = await convertLegacyDbToCurrentLayoutIfNeeded(path);
    return OpenedDatabase(
      database: await _initialize(path, onProgress),
      conversion: conversion,
    );
  }

  Future<OpenedDatabase> openEncrypted(
    String path,
    String password, {
    DatabaseOpenProgress? onProgress,
  }) async {
    final manager = EncryptionManager(path);
    final tempPath = await manager.decryptToTemp(password);
    try {
      _reportUpgrade(tempPath, onProgress);
      final conversion = await convertLegacyDbToCurrentLayoutIfNeeded(tempPath);
      if (conversion.converted) {
        await manager.reencryptFromTemp(tempPath, password);
      }
      return OpenedDatabase(
        database: await _initialize(tempPath, onProgress),
        conversion: conversion,
        encryptedSession: EncryptedDbSession(
          baseDbPath: path,
          tempDbPath: tempPath,
          password: password,
          manager: manager,
        ),
      );
    } catch (_) {
      // Opening failed before any user edits or ownership transfer. The
      // encrypted source remains available; this private copy is disposable.
      await EncryptionManager.releaseTempCopy(tempPath);
      rethrow;
    }
  }

  /// Reports [DatabaseOpenStage.upgrading] when [path] holds a database from
  /// before the current schema, which opening it will upgrade.
  static void _reportUpgrade(String path, DatabaseOpenProgress? onProgress) {
    if (onProgress == null) return;
    final version = schemaVersionOf(path);
    if (version != null && version < AppDatabase.currentSchemaVersion) {
      onProgress(DatabaseOpenStage.upgrading);
    }
  }

  /// The schema version stored in [path], or null when it is missing, new
  /// or unreadable.
  static int? schemaVersionOf(String path) {
    if (!File(path).existsSync()) return null;
    try {
      final db = sqlite3.sqlite3.open(path, mode: sqlite3.OpenMode.readOnly);
      try {
        final version = db.userVersion;
        return version > 0 ? version : null;
      } finally {
        db.close();
      }
    } catch (_) {
      return null;
    }
  }

  Future<AppDatabase> _initialize(
    String path, [
    DatabaseOpenProgress? onProgress,
  ]) async {
    final database = AppDatabase.fromFile(File(path));
    try {
      await database.initDefaults();
      try {
        await CoverImages.migrateLegacyFolders(
          database,
          onProgress: onProgress == null
              ? null
              : (done, total) => onProgress(
                  DatabaseOpenStage.movingCovers,
                  done: done,
                  total: total,
                ),
        );
      } catch (e) {
        // Covers keep their old paths; the next open tries again.
        AppLog.d('Cover image migration failed: $e');
      }
      return database;
    } catch (_) {
      await database.close();
      rethrow;
    }
  }

  /// Closes [database], saving an encrypted one; throws
  /// [SaveOnCloseException] when that save fails.
  Future<void> close(AppDatabase database, EncryptedDbSession? session) async {
    if (session == null) {
      await database.close();
    } else if (session.encryptionManager.isEncrypted) {
      try {
        await session.closeAndPersist(database);
      } catch (error) {
        throw SaveOnCloseException(
          error,
          await _initialize(session.tempDbPath),
        );
      }
    } else {
      // Encryption may have been disabled while this connection was open.
      try {
        await database.close();
      } finally {
        // Never throws: a locked leftover is deleted at the next launch.
        await EncryptionManager.releaseTempCopy(session.tempDbPath);
      }
    }
  }
}
