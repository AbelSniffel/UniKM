/// Tracks an active decrypted session for an encrypted database.
///
/// When the database file is encrypted (stored as `<dbPath>.enc`), the app
/// decrypts it into a temporary SQLite file and opens Drift on that temp file.
/// On app exit, changes must be re-encrypted back into the `.enc` file.
library;

import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../../shared/storage/encrypted_save_coordinator.dart';

import '../database/database.dart';
import 'encryption_manager.dart';

class EncryptedDbSession({
  /// Base path (without `.enc`) used by [EncryptionManager].
  required final String baseDbPath,

  /// Temporary plaintext SQLite database file path.
  required final String tempDbPath,

  /// Password used to decrypt/encrypt for this session (in-memory only).
  required final String password,

  /// The manager that decrypted the file: saves reuse its derived key.
  EncryptionManager? manager,
}) {
  this : encryptionManager = manager ?? EncryptionManager(baseDbPath);

  final EncryptionManager encryptionManager;

  late final _saves = EncryptedSaveCoordinator(_writeSnapshot);
  bool _closing = false;

  File get tempFile => File(tempDbPath);

  Future<void> _writeSnapshot() async {
    // Use a separate SQLite connection so WAL contents are included. VACUUM
    // INTO produces a consistent database even while the app connection is open.
    // Inside the copy's own folder, so a crash mid-save leaves nothing that
    // EncryptionManager.deleteAbandonedTempCopies does not also delete.
    final snapshotDirectory = await tempFile.parent.createTemp('snapshot_');
    final snapshotPath = '${snapshotDirectory.path}/snapshot.db';
    final sourcePath = tempDbPath;
    try {
      await Isolate.run(() {
        final source = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
        try {
          source.execute('PRAGMA busy_timeout = 5000');
          source.execute("VACUUM INTO '${snapshotPath.replaceAll("'", "''")}'");
        } finally {
          source.close();
        }
      });
      await encryptionManager.reencryptFromTemp(snapshotPath, password);
    } finally {
      await snapshotDirectory.delete(recursive: true);
    }
  }

  Future<void> persistFromTemp() {
    if (_closing) {
      return Future.error(StateError('Database session is closing'));
    }
    return _saves.save();
  }

  /// Closes [db] and saves it into the encrypted file. If the save fails the
  /// decrypted copy, which holds every edit, is kept and saves stay allowed,
  /// so the caller can open it again and retry.
  Future<void> closeAndPersist(AppDatabase db) async {
    _closing = true;
    // Let accepted saves finish; the final snapshot covers any that failed.
    await _saves.flush().catchError((Object _) {});
    await db.close();
    try {
      // Always capture a final snapshot: legacy writers do not all mark
      // revisions.
      await _saves.save();
    } catch (_) {
      _closing = false;
      rethrow;
    }
    if (encryptionManager.isEncrypted) {
      await encryptionManager.deletePlaintextDatabaseFile(
        throwOnFailure: false,
      );
    }
    await _cleanupTempFiles();
  }

  /// Clean up temp files (call only after database is closed)
  Future<void> _cleanupTempFiles() =>
      EncryptionManager.releaseTempCopy(tempDbPath);
}
