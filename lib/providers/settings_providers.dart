/// Settings providers: user preferences, slice providers for typed access.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings/settings_model.dart';
import '../core/settings/settings_store.dart';
import 'database_providers.dart';
import '../models/game.dart';
import '../shared/time/calendar_date.dart';

// =============================================================================
// SETTINGS PROVIDERS
// =============================================================================

/// Settings state notifier
class SettingsNotifier extends Notifier<Map<String, dynamic>> {
  late SettingsStore _store;
  Future<void> _pendingWrites = Future.value();
  int _pendingResets = 0;

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _pendingWrites.then((_) => operation());
    // A failed write is reported to its caller without blocking later saves.
    _pendingWrites = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  @override
  Map<String, dynamic> build() {
    _store = SettingsStore(ref.watch(sharedPreferencesProvider));
    return _store.load();
  }

  /// Get a setting value
  T get<T>(String key) => state[key] as T;

  /// Set one preference through the same normalization and persistence path
  /// used by multi-setting updates.
  Future<void> set<T>(String key, T value) => setMany({key: value});

  /// Set multiple settings in a single state update.
  Future<void> setMany(Map<String, dynamic> updates) {
    if (updates.isEmpty) return Future.value();
    // A list saved with unchanged contents keeps its instance, so slices
    // holding it (compared by identity) do not notify.
    final values = {
      for (final MapEntry(:key, :value) in updates.entries)
        key:
            value is List &&
                const ListEquality<Object?>().equals(value, state[key])
            ? state[key]
            : value,
    };
    final store = _store;
    final afterReset = _pendingResets > 0;
    // Ordinary edits remain immediate; edits during reset publish after it.
    if (!afterReset) state = {...state, ...values};
    return _enqueue(() async {
      if (afterReset && ref.mounted) state = {...state, ...values};
      for (final entry in values.entries) {
        await store.save(entry.key, entry.value);
      }
    });
  }

  /// A change callback that stores each new value under [key].
  ValueChanged<T> setter<T>(String key) =>
      (value) => set(key, value);

  /// Reset preferences while retaining the active database, recents, and custom themes.
  Future<void> resetToDefaults() {
    final store = _store;
    _pendingResets++;
    return _enqueue(() async {
      try {
        final defaults = await store.resetToDefaults();
        if (ref.mounted) state = defaults;
      } finally {
        _pendingResets--;
      }
    });
  }
}

/// Settings provider
final settingsProvider =
    NotifierProvider<SettingsNotifier, Map<String, dynamic>>(
      SettingsNotifier.new,
    );

// =============================================================================
// SETTINGS SLICE PROVIDERS
// =============================================================================

// Keep selection at the settings boundary so unrelated updates do not rebuild
// consumers. Each call creates an independent, overrideable provider.
Provider<T> _settingsSlice<T>(T Function(Map<String, dynamic>) select) =>
    Provider<T>((ref) => ref.watch(settingsProvider.select(select)));

Provider<T> _setting<T>(String key) =>
    _settingsSlice((settings) => readSetting<T>(settings, key));

/// A numeric setting held from [min] to [max], whatever was saved.
Provider<T> _clampedSetting<T extends num>(String key, T min, T max) =>
    _settingsSlice(
      (settings) => readSetting<T>(settings, key).clamp(min, max) as T,
    );

/// Developer-only identity display; the sync identity itself is always retained.
final showSyncDeviceIdProvider = _setting<bool>(SettingsKeys.showSyncDeviceId);

/// Developer-only status line under the Devices dialog's devices.
final showSyncStatusProvider = _setting<bool>(SettingsKeys.showSyncStatus);

/// Frame Rate choice: 'auto' or a refresh rate in Hz.
final frameRatePreferenceProvider = _setting<String>(
  SettingsKeys.frameRatePreference,
);

/// Typed settings slice used by `GameTile`.
///
/// Uses `select` + value equality to prevent rebuilding every card when
/// unrelated settings change.
final gameCardSettingsProvider = _settingsSlice(gameCardSettingsFromMap);

final notificationsSettingsProvider = _settingsSlice(
  notificationsSettingsFromMap,
);

final updatesSettingsProvider = _settingsSlice(updatesSettingsFromMap);

final securitySettingsProvider = _settingsSlice(securitySettingsFromMap);

final appShellSettingsProvider = _settingsSlice(appShellSettingsFromMap);

final backupSettingsProvider = _settingsSlice(backupSettingsFromMap);

final navButtonArrangementHProvider = _setting<NavButtonArrangement>(
  SettingsKeys.navButtonArrangementH,
);

/// Arrangement for vertical nav panel (left/right position).
final navButtonArrangementVProvider = _setting<NavButtonArrangement>(
  SettingsKeys.navButtonArrangementV,
);

/// The chosen background pattern; [backgroundPatternProvider] is the one
/// shown.
final savedBackgroundPatternProvider = _setting<NavPanelOverlayStyle>(
  SettingsKeys.navPanelOverlayStyle,
);

final seasonalPatternProvider = _setting<bool>(SettingsKeys.seasonalPattern);

/// Whether the pattern choices list the seasonal patterns, from Dev Tools.
/// Hidden, they still show through [seasonalPatternProvider].
final showSeasonalPatternsProvider = _setting<bool>(
  SettingsKeys.showSeasonalPatterns,
);

/// The patterns [seasonalPatternFor] picks between.
const kSeasonalPatterns = {
  NavPanelOverlayStyle.halloween,
  NavPanelOverlayStyle.christmas,
};

/// Today, as a calendar date: what cards count deadlines and NEW from, and
/// the library sorts by. A timer moves it at midnight. Timers stop while the
/// device sleeps, so the app also calls [CurrentDay.check] when it resumes.
final currentDayProvider = NotifierProvider<CurrentDay, DateTime>(
  CurrentDay.new,
);

class CurrentDay extends Notifier<DateTime> {
  Timer? _midnight;

  @override
  DateTime build() {
    ref.onDispose(() => _midnight?.cancel());
    _schedule();
    return calendarDay(clock.now());
  }

  /// Moves to the new day if one has begun.
  void check() {
    final today = calendarDay(clock.now());
    if (today != state) state = today;
    _schedule();
  }

  void _schedule() {
    _midnight?.cancel();
    final now = clock.now();
    _midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      check,
    );
  }
}

/// The month the seasonal patterns follow, 1 for January.
final currentMonthProvider = Provider<int>(
  (ref) => ref.watch(currentDayProvider).month,
);

/// The seasonal pattern for [month] (Halloween in October, Christmas in
/// December), or null outside those months.
NavPanelOverlayStyle? seasonalPatternFor(int month) => switch (month) {
  DateTime.october => NavPanelOverlayStyle.halloween,
  DateTime.december => NavPanelOverlayStyle.christmas,
  _ => null,
};

/// The season's pattern while seasonal patterns are on and this month has
/// one, standing in for the chosen pattern; null otherwise.
final activeSeasonalPatternProvider = Provider<NavPanelOverlayStyle?>(
  (ref) => ref.watch(seasonalPatternProvider)
      ? seasonalPatternFor(ref.watch(currentMonthProvider))
      : null,
);

/// The background pattern every theme shows: the chosen one, or the
/// season's while seasonal patterns are on.
final backgroundPatternProvider = Provider<NavPanelOverlayStyle>(
  (ref) =>
      ref.watch(activeSeasonalPatternProvider) ??
      ref.watch(savedBackgroundPatternProvider),
);

/// The background pattern strength slider's range, as multipliers.
const kMinPatternStrength = 0.25;
const kMaxPatternStrength = 1.25;

/// How strongly the background pattern shows, as a multiplier.
final patternStrengthProvider = _clampedSetting(
  SettingsKeys.patternStrength,
  kMinPatternStrength,
  kMaxPatternStrength,
);

/// How the Lines pattern sways, from 0 (straight) to 1 (zigzag).
final patternWaveProvider = _clampedSetting(SettingsKeys.patternWave, 0.0, 1.0);

/// The largest background pattern angle, in degrees: its slider's end.
const kMaxPatternAngle = 180;

/// The background pattern's angle in degrees, from 0 to [kMaxPatternAngle].
final patternAngleProvider = _clampedSetting(
  SettingsKeys.patternAngle,
  0,
  kMaxPatternAngle,
);

final gradientAnimationSpeedProvider = _setting<GradientAnimationSpeed>(
  SettingsKeys.gradientAnimationSpeed,
);

final swapGradientColorsProvider = _setting<bool>(
  SettingsKeys.swapGradientColors,
);

/// Whether the Barber Pole's stripes curve, as in a spiral, or run straight.
final curvedPoleStripesProvider = _setting<bool>(
  SettingsKeys.curvedPoleStripes,
);

/// The games whose NEW chip was seen, by [viewedNewGameKey].
final viewedNewGamesProvider = Provider<Set<String>>(
  (ref) => ref
      .watch(
        settingsProvider.select(
          (s) =>
              (s[SettingsKeys.viewedNewGameIds] as List<String>?) ?? const [],
        ),
      )
      .toSet(),
);

/// [game]'s entry among the viewed games: its id and when it was added, as
/// ids start again at 1 in every database file.
String viewedNewGameKey(Game game) =>
    '${game.id}:${game.dateAdded.millisecondsSinceEpoch}';

Future<void> markGameAsViewed(WidgetRef ref, Game game) async {
  final current = ref.read(viewedNewGamesProvider);
  final now = DateTime.now();
  // Only games still within their NEW day are kept, so the list stays short.
  bool isNew(String key) {
    final added = int.tryParse(key.substring(key.indexOf(':') + 1));
    return added != null &&
        now.difference(DateTime.fromMillisecondsSinceEpoch(added)) <=
            const Duration(days: 1);
  }

  final next = {...current, viewedNewGameKey(game)}.where(isNew).toSet();
  if (setEquals(next, current)) return;
  await ref
      .read(settingsProvider.notifier)
      .set(SettingsKeys.viewedNewGameIds, next.toList()..sort());
}

final legacyDefaultTagsCleanupDoneProvider = _setting<bool>(
  SettingsKeys.legacyDefaultTagsCleanupDone,
);

final activeThemeNameProvider = _setting<String>(SettingsKeys.activeTheme);

final customThemesJsonProvider = _setting<List<String>>(
  SettingsKeys.customThemes,
);

final gameListViewModeSettingProvider = _setting<GameListViewMode>(
  SettingsKeys.gameListViewMode,
);

final gameSortModeSettingProvider = _setting<GameSortMode>(
  SettingsKeys.gameSortMode,
);

// =============================================================================
// DATABASE PATH PROVIDER
// =============================================================================

/// Provider that exposes the current database path.
/// This reads from SharedPreferences and updates when the path changes.
final currentDatabasePathProvider = _setting<String>(SettingsKeys.databasePath);
