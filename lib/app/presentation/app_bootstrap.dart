import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../core/database/database.dart';
import '../../core/services/biometric_unlock.dart';
import '../../core/constants/app_constants.dart';
import '../../core/services/deadline_notification_service.dart';
import '../../core/services/encrypted_db_session.dart';
import '../../core/services/database_lock.dart';
import '../../core/services/database_switching.dart';
import '../../core/services/display_refresh_rate.dart';
import '../../core/services/encryption_manager.dart';
import '../../core/services/logging.dart';
import '../../core/settings/settings_model.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_providers.dart';
import '../../ui/dialogs/database_unlock_dialog.dart';
import '../../ui/dialogs/encryption_dialogs.dart';
import '../../ui/widgets/app_privacy_guard.dart';
import '../../ui/widgets/focus_anchor.dart';
import '../../ui/widgets/app_progress_indicator.dart';
import '../../ui/widgets/app_scrollbar.dart';
import '../../ui/widgets/notification_system.dart';
import '../application/database_session_loader.dart';
import '../unikm_app.dart';

/// Bootstraps the database.
///
/// If an encrypted database exists (`.enc`), prompts for password and opens
/// Drift on a temporary decrypted copy for this session.
class const UniKMBootstrap({super.key}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<UniKMBootstrap> createState() => _UniKMBootstrapState();
}

class _UniKMBootstrapState extends ConsumerState<UniKMBootstrap>
    with WindowListener {
  ProviderSubscription<bool>? _firstDeadlineCheck;
  bool _closingWindow = false;
  bool _closeSaveFailed = false;
  final _sessionLoader = const DatabaseSessionLoader();
  EncryptedDbSession? _encryptedSession;
  Object? _error;
  bool _booting = true;

  /// A one-time step the open is taking, shown instead of the plain loading
  /// message; null for a plain open.
  DatabaseOpenStage? _openStage;
  int _coversDone = 0;
  int _coversTotal = 0;

  bool _bootstrapStarted = false;
  final Completer<BuildContext> _materialContextCompleter =
      Completer<BuildContext>();

  /// Gets the current database from the notifier (may be null during boot/switch).
  AppDatabase? get _database => ref.read(databaseNotifierProvider).database;

  /// Desktop windows; the shell asks them to wait for [onWindowClose].
  static bool get _desktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    // Here rather than in the shell, which is gone while the app is locked,
    // switching databases or showing an error.
    if (_desktop) windowManager.addListener(this);
    ref.listenManual(
      frameRatePreferenceProvider,
      (_, preference) => applyFrameRatePreference(preference),
      fireImmediately: true,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Register the switch callback so the UI can trigger database switches
      ref.read(databaseSwitchCallbackProvider.notifier).set(_switchDatabase);
      // Also update encrypted session provider when it changes
      _updateEncryptedSessionProvider();
      // Start bootstrapping after the first frame so we have a MaterialApp.
      _bootstrap();
    });
  }

  @override
  void dispose() {
    if (_desktop) windowManager.removeListener(this);
    DeadlineNotificationService.instance.stopPeriodicCheck();
    super.dispose();
  }

  /// Saves an open encrypted database before the window closes. If that
  /// fails the window comes back with the error, still on the edits; closing
  /// again quits without saving them.
  @override
  void onWindowClose() async {
    if (_closingWindow || !await windowManager.isPreventClose()) return;
    _closingWindow = true;
    try {
      await windowManager.hide();
    } catch (_) {
      // Best effort only.
    }
    try {
      if (_encryptedSession != null) {
        NotificationManager.instance.info('Saving encrypted database…');
      }
      await _closeDatabase();
    } on SaveOnCloseException catch (e) {
      if (!_closeSaveFailed && mounted) {
        _closeSaveFailed = true;
        _closingWindow = false;
        NotificationManager.instance.error(
          '$e. Close again to quit without saving.',
        );
        await windowManager.show();
        return;
      }
    } catch (e) {
      AppLog.d('Database close on shutdown failed: $e');
    }
    try {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    } catch (_) {
      await windowManager.destroy();
    }
  }

  void _updateEncryptedSessionProvider() {
    ref.read(encryptedDbSessionProvider.notifier).set(_encryptedSession);
  }

  /// Shows a password dialog once the app's MaterialApp exists; null when
  /// this widget or that context is gone.
  Future<String?> _promptForPassword(
    Future<String?> Function(BuildContext context, AppThemeData theme) show,
  ) async {
    final dialogContext = await _materialContextCompleter.future;
    if (!mounted || !dialogContext.mounted) return null;
    return show(dialogContext, ref.read(themeProvider));
  }

  /// Starts or ends a boot, ending with [error] when it failed.
  void _setBooting(bool booting, [Object? error]) => setState(() {
    _booting = booting;
    _error = error;
    _openStage = null;
  });

  /// Shows what a slow first open of an older database is doing.
  void _showOpenProgress(
    DatabaseOpenStage stage, {
    int done = 0,
    int total = 0,
  }) {
    if (!mounted) return;
    setState(() {
      _openStage = stage;
      _coversDone = done;
      _coversTotal = total;
    });
  }

  String get _loadingMessage => switch (_openStage) {
    null => 'Loading Database…',
    DatabaseOpenStage.upgrading => 'Upgrading database to the new format…',
    DatabaseOpenStage.movingCovers when _coversTotal > 0 =>
      'Moving cover images ($_coversDone of $_coversTotal)…',
    DatabaseOpenStage.movingCovers => 'Moving cover images…',
  };

  /// Opens the configured database again from the start.
  Future<void> _restartBootstrap() {
    setState(() {
      _booting = true;
      _error = null;
      _openStage = null;
      _bootstrapStarted = false;
    });
    return _bootstrap();
  }

  Future<StartupDatabaseUnlockResult> _promptForStartupDatabasePassword(
    String currentDatabasePath,
    String baseDbPath,
  ) async {
    final biometricUnlock = await _biometricUnlockFor(baseDbPath);
    final dialogContext = await _materialContextCompleter.future;
    if (!mounted || !dialogContext.mounted) {
      return const StartupDatabaseUnlockResult.cancelled();
    }

    return DatabaseUnlockDialog.showForStartup(
      dialogContext,
      currentDatabasePath: currentDatabasePath,
      onBiometricUnlock: biometricUnlock,
    );
  }

  /// The password most recently read with a biometric check, so a pairing
  /// whose password no longer opens its file can be removed.
  String? _biometricPassword;

  /// Reads [baseDbPath]'s password with a biometric check when this phone
  /// has paired that database; null when only its password can unlock it.
  Future<Future<String?> Function()?> _biometricUnlockFor(
    String baseDbPath,
  ) async {
    final biometric = ref.read(biometricUnlockProvider);
    if (!await biometric.isPaired(baseDbPath) ||
        !await biometric.isAvailable()) {
      return null;
    }
    return () async =>
        _biometricPassword = await biometric.readPassword(baseDbPath);
  }

  /// Reports a wrong password, removing a stale biometric pairing when the
  /// password came from it.
  Future<void> _rejectPassword(String password, String baseDbPath) async {
    if (password != _biometricPassword) {
      NotificationManager.instance.error('Incorrect password');
      return;
    }
    _biometricPassword = null;
    await ref.read(biometricUnlockProvider).forget(baseDbPath);
    NotificationManager.instance.error(
      '${BiometricUnlock.label} unlock no longer matches this database '
      'and was turned off. Enter the password.',
    );
  }

  Future<void> _bootstrap() async {
    if (_bootstrapStarted) return;
    _bootstrapStarted = true;

    try {
      final prefs = ref.read(sharedPreferencesProvider);

      // Clean up any plaintext DB file that was locked during the previous
      // session's encryption process and could not be deleted at the time.
      // Only while it is still encrypted: otherwise it is the only copy.
      final pendingDelete = prefs.getString(
        EncryptionManager.pendingPlaintextDeletionKey,
      );
      if (pendingDelete != null) {
        await EncryptionManager(pendingDelete)
            .deletePlaintextDatabaseFile(throwOnFailure: false, maxAttempts: 1);
        await prefs.remove(EncryptionManager.pendingPlaintextDeletionKey);
      }
      await EncryptionManager.deleteAbandonedTempCopies();

      final baseDbPath = await AppDatabase.resolvePath(
        prefs.getString(SettingsKeys.databasePath) ?? '',
      );

      // Before any password prompt: another window may own this file.
      await DatabaseLock.acquire(baseDbPath);

      final encryptionManager = EncryptionManager(baseDbPath);

      if (encryptionManager.isEncrypted) {
        while (true) {
          final unlockResult = await _promptForStartupDatabasePassword(
            encryptionManager.encryptedPath,
            baseDbPath,
          );

          if (unlockResult.cancelled) exit(0);

          final selectedDatabasePath = unlockResult.selectedDatabasePath;
          if (selectedDatabasePath != null && selectedDatabasePath.isNotEmpty) {
            final selectedBasePath = DatabaseSessionLoader.basePath(
              selectedDatabasePath,
            );
            await ref
                .read(settingsProvider.notifier)
                .set(SettingsKeys.databasePath, selectedBasePath);

            if (!mounted) return;
            await _restartBootstrap();
            return;
          }

          final password = unlockResult.password;
          if (password == null) continue;

          try {
            final opened = await _sessionLoader.openEncrypted(
              baseDbPath,
              password,
              onProgress: _showOpenProgress,
            );
            _activateDatabase(opened.database, opened.encryptedSession);
            break;
          } on InvalidPasswordException {
            await _rejectPassword(password, baseDbPath);
          }
        }
      } else {
        final opened = await _sessionLoader.openPlain(
          baseDbPath,
          onProgress: _showOpenProgress,
        );
        _activateDatabase(opened.database, null);
      }

      await _addRecentDbPath(baseDbPath);

      if (!mounted) return;
      _setBooting(false);

      // Start daily deadline reminders and run an initial check after a
      // short delay so the app has had time to fully load.
      _startDeadlineReminders();
    } catch (e) {
      if (!mounted) return;
      _setBooting(false, e);
    }
  }

  void _activateDatabase(AppDatabase database, EncryptedDbSession? session) {
    ref.read(databaseNotifierProvider.notifier).setDatabase(database);
    _encryptedSession = session;
    _updateEncryptedSessionProvider();
    ref
        .read(encryptionStateProvider.notifier)
        .set(
          session == null
              ? EncryptionState.unencrypted
              : EncryptionState.encrypted,
        );
  }

  void _startDeadlineReminders() {
    DeadlineNotificationService.instance.startPeriodicCheck(ref);
    // The first check waits for the library's first snapshot; a fixed delay
    // could run before a large library has loaded.
    _firstDeadlineCheck?.close();
    _firstDeadlineCheck = null;
    if (!ref.read(gamesProvider).isLoading) {
      DeadlineNotificationService.instance.runCheck(ref);
      return;
    }
    _firstDeadlineCheck = ref.listenManual<bool>(
      gamesProvider.select((s) => s.isLoading),
      (_, loading) {
        if (loading) return;
        _firstDeadlineCheck?.close();
        _firstDeadlineCheck = null;
        DeadlineNotificationService.instance.runCheck(ref);
      },
    );
  }

  Future<void> _addRecentDbPath(String baseDbPath) async {
    final settingsNotifier = ref.read(settingsProvider.notifier);
    final recents = List<String>.from(
      ref.read(securitySettingsProvider).recentDatabasePaths,
    );

    recents.removeWhere((p) => p == baseDbPath);
    recents.insert(0, baseDbPath);
    if (recents.length > 10) recents.removeRange(10, recents.length);

    await settingsNotifier.set(SettingsKeys.recentDatabasePaths, recents);
  }

  /// Closes the open database, saving an encrypted one back to its file.
  /// When that save fails the database stays open (on its decrypted copy,
  /// which holds every edit) and [SaveOnCloseException] is rethrown.
  Future<void> _closeDatabase() async {
    final database = _database;
    final session = _encryptedSession;
    // Clear database from notifier so providers know it's gone
    ref.read(databaseNotifierProvider.notifier).clearDatabase();
    ref.read(encryptedDbSessionProvider.notifier).set(null);
    _encryptedSession = null;
    if (database == null) return;
    try {
      await _sessionLoader.close(database, session);
    } on SaveOnCloseException catch (e) {
      _activateDatabase(e.reopened, session);
      rethrow;
    }
  }

  /// Ends a boot or switch that failed with [error]. After a failed save the
  /// database is still open, so the app stays usable and shows the error.
  void _endBootWithError(Object error) {
    if (error is! SaveOnCloseException) return _setBooting(false, error);
    _setBooting(false);
    NotificationManager.instance.error(error.toString());
  }

  /// Closes the encrypted database after the app was idle and asks for its
  /// password again. Waits while a sync, Steam fetch or switch is running.
  Future<void> _lock() async {
    if (_booting ||
        _encryptedSession == null ||
        ref.read(databaseSwitchingProvider) ||
        ref.read(batchFetchProvider).isActive ||
        ref.read(deviceSyncServiceProvider).isReceiverSyncInFlight) {
      return;
    }
    final materialContext = await _materialContextCompleter.future;
    if (!mounted || !materialContext.mounted) return;
    // Dialogs and menus would outlive the database they show.
    Navigator.of(materialContext).popUntil((route) => route.isFirst);
    setState(() => _booting = true);
    try {
      await _closeDatabase();
    } catch (e) {
      if (mounted) _endBootWithError(e);
      return;
    }
    await _restartBootstrap();
  }

  Future<void> _switchDatabase(DatabaseSwitchRequest request) async {
    if (_booting) return;

    final selectedPath = request is OpenDatabaseRequest
        ? request.path
        : (request as CreateDatabaseRequest).path;
    final baseDbPath = DatabaseSessionLoader.basePath(selectedPath);
    // Checked before closing, so a file open elsewhere leaves this one open.
    try {
      await DatabaseLock.acquire(baseDbPath);
    } on DatabaseInUseException catch (e) {
      NotificationManager.instance.error(e.toString());
      return;
    }

    _setBooting(true);

    try {
      final encryptionManager = EncryptionManager(baseDbPath);

      // Close current database (and persist if encrypted) before switching.
      await _closeDatabase();

      AppDatabase newDb;
      EncryptedDbSession? newSession;

      if (request is CreateDatabaseRequest) {
        // Ensure parent directory exists.
        await File(baseDbPath).parent.create(recursive: true);

        if (request.encrypted) {
          // Create a new plain DB at baseDbPath so EncryptionManager.enable() can
          // generate a fresh salt and write `$baseDbPath.enc`.
          final created = [
            File(baseDbPath),
            File('$baseDbPath.enc'),
          ].where((file) => !file.existsSync()).toList();
          final plainDb = await _sessionLoader.createPlain(baseDbPath);
          await plainDb.close();

          final password = await _promptForPassword(
            EnableEncryptionDialog.showForNewDatabase,
          );
          if (password == null) {
            // User declined; remove only what this created (the picked file
            // may be an existing database) and reopen the previous one.
            for (final file in created) {
              if (!file.existsSync()) continue;
              try {
                await file.delete();
              } catch (_) {}
            }
            await _restartBootstrap();
            return;
          }

          await encryptionManager.enable(password);
          final opened = await _sessionLoader.openEncrypted(
            baseDbPath,
            password,
          );
          newDb = opened.database;
          newSession = opened.encryptedSession;
        } else {
          newDb = await _sessionLoader.createPlain(baseDbPath);
        }
      } else {
        // Open existing database.
        if (encryptionManager.isEncrypted) {
          // If the request provided a password, use it; otherwise prompt.
          String? providedPassword = (request is OpenDatabaseRequest)
              ? request.password
              : null;

          while (true) {
            final biometricUnlock = providedPassword == null
                ? await _biometricUnlockFor(baseDbPath)
                : null;
            final password =
                providedPassword ??
                await _promptForPassword(
                  (context, theme) => DatabaseUnlockDialog.show(
                    context,
                    onBiometricUnlock: biometricUnlock,
                  ),
                );
            if (password == null) {
              // User cancelled; reopen the previous db by re-running bootstrap.
              await _restartBootstrap();
              return;
            }

            try {
              final opened = await _sessionLoader.openEncrypted(
                baseDbPath,
                password,
                onProgress: _showOpenProgress,
              );
              newDb = opened.database;
              newSession = opened.encryptedSession;
              break;
            } on InvalidPasswordException {
              await _rejectPassword(password, baseDbPath);
              // If we attempted a provided password, clear it so the user is prompted
              // on the next loop iteration.
              providedPassword = null;
            }
          }
        } else {
          final opened = await _sessionLoader.openPlain(
            baseDbPath,
            mustExist: true,
            onProgress: _showOpenProgress,
          );
          newDb = opened.database;
        }
      }

      // Only persist settings after the new database has been opened.
      final settingsNotifier = ref.read(settingsProvider.notifier);
      await settingsNotifier.set(SettingsKeys.databasePath, baseDbPath);
      await _addRecentDbPath(baseDbPath);

      if (!mounted) return;

      // Set the new database in the notifier - this will trigger all watchers to rebuild
      _activateDatabase(newDb, newSession);
      // Inform the user which file we're now using
      if (request is! OpenDatabaseRequest || request.announce) {
        NotificationManager.instance.success(
          'Using database: ${p.basename(baseDbPath)}',
        );
      }

      _setBooting(false);

      // Keep the current search query visible/active across database file
      // switches while still clearing non-search filters.
      final preservedSearchQuery = ref.read(gamesProvider).filter.searchQuery;
      ref.read(gamesProvider.notifier).clearAllFilters();
      if (preservedSearchQuery.isNotEmpty) {
        ref.read(gamesProvider.notifier).setSearchQuery(preservedSearchQuery);
      }
      ref.read(gameLibraryScrollOffsetProvider.notifier).set(0);

      // Reset session so old game IDs don't suppress notifications for the
      // new database, then restart the periodic check.
      DeadlineNotificationService.instance.resetSession();
      _startDeadlineReminders();
    } catch (e) {
      if (!mounted) return;
      if (e is SaveOnCloseException) {
        // Still on the old database, so it takes its lock back.
        try {
          await DatabaseLock.acquire(
            await AppDatabase.resolvePath(
              ref.read(currentDatabasePathProvider),
            ),
          );
        } on Exception catch (_) {
          // Another window took it meanwhile; nothing better to do.
        }
      }
      _endBootWithError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final materialTheme = ref.watch(themeDataProvider);
    // Watch the database state so we rebuild when it changes
    final dbState = ref.watch(databaseNotifierProvider);
    final (autoLockMinutes, hideInRecents) = ref.watch(
      securitySettingsProvider.select(
        (s) => (s.autoLockMinutes, s.hideInRecents),
      ),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: materialTheme,
      themeAnimationDuration: Duration.zero,
      scrollBehavior: const AppScrollBehavior(),
      builder: (context, child) => _ReduceMotionAsDisabledAnimations(
        child: AppPrivacyGuard(
          lockAfter:
              _booting || _encryptedSession == null || autoLockMinutes <= 0
              ? null
              : Duration(minutes: autoLockMinutes),
          onLock: _lock,
          hideInRecents: hideInRecents,
          // Every text field, dialogs' included.
          child: Actions(
            actions: {EditableTextTapOutsideIntent: DeferredTapOutsideAction()},
            child: NotificationHost(child: child!),
          ),
        ),
      ),
      home: Builder(
        builder: (materialContext) {
          final isSwitching = ref.watch(databaseSwitchingProvider);
          if (!_materialContextCompleter.isCompleted) {
            _materialContextCompleter.complete(materialContext);
          }

          if (_booting || isSwitching) {
            return Scaffold(
              backgroundColor: theme.background,
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppCircularProgressIndicator.page(),
                    const SizedBox(height: 16),
                    Text(
                      _loadingMessage,
                      style: TextStyle(color: theme.textSecondary),
                    ),
                    if (_openStage != null) ...[
                      const SizedBox(height: kElementVSpacing),
                      Text(
                        'This happens once after an update.',
                        style: TextStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }

          if (_error != null || dbState.database == null) {
            return Scaffold(
              backgroundColor: theme.background,
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error, color: theme.secondary, size: 48),
                      const SizedBox(height: 12),
                      Text(
                        'Failed to start UniKM',
                        style: TextStyle(
                          color: theme.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: kElementVSpacing),
                      Text(
                        _error?.toString() ?? 'Database not available',
                        style: TextStyle(color: theme.textSecondary),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: _restartBootstrap,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          // No nested ProviderScope needed - providers read from databaseNotifierProvider
          return const UniKMApp();
        },
      ),
    );
  }
}

/// iOS reports Reduce Motion apart from disabled animations. The app's
/// animations check [MediaQuery.disableAnimationsOf], so both count there.
class const _ReduceMotionAsDisabledAnimations({required final Widget child})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        disableAnimations: media.disableAnimations || media.reduceMotion,
      ),
      child: child,
    );
  }
}
