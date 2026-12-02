import 'package:shared_preferences/shared_preferences.dart';

import 'settings_model.dart';

/// Reads legacy preferences, encodes values, and preserves library paths and
/// custom themes when resetting. It has no provider or presentation dependency.
class const SettingsStore(final SharedPreferences _prefs) {
  Map<String, dynamic> load() {
    // Retain old button positions; centered buttons map to the split layout.
    final legacyArrangementH = switch (_prefs.getString(
      'nav_bar_button_alignment',
    )) {
      'left' => NavButtonArrangement.start,
      'right' => NavButtonArrangement.end,
      _ =>
        _prefs.getBool('nav_bar_center_buttons') == false
            ? NavButtonArrangement.start
            : NavButtonArrangement.split,
    };
    return {
      for (final MapEntry(:key, :value) in settingDefaults.entries)
        key: _readPreference(key, value),
      for (final MapEntry(:key, value: (values, fallback))
          in enumSettingDefaults.entries)
        key: _readEnum(
          key,
          values,
          key == SettingsKeys.navButtonArrangementH
              ? legacyArrangementH
              : fallback,
        ),
      SettingsKeys.windowX: _prefs.getDouble(SettingsKeys.windowX),
      SettingsKeys.windowY: _prefs.getDouble(SettingsKeys.windowY),
    };
  }

  Object _readPreference(String key, Object fallback) => switch (fallback) {
    bool() => _prefs.getBool(key) ?? fallback,
    int() => _prefs.getInt(key) ?? fallback,
    double() => _prefs.getDouble(key) ?? fallback,
    String() => _prefs.getString(key) ?? fallback,
    List<String>() => _prefs.getStringList(key) ?? fallback,
    _ => throw ArgumentError.value(
      fallback,
      key,
      'Unsupported preference type',
    ),
  };

  Enum _readEnum(String key, List<Enum> values, Enum fallback) {
    final stored = _prefs.getString(key);
    return values.where((value) => value.name == stored).firstOrNull ??
        fallback;
  }

  Future<void> save(String key, Object? value) async {
    await switch (value) {
      final bool value => _prefs.setBool(key, value),
      final int value => _prefs.setInt(key, value),
      final double value => _prefs.setDouble(key, value),
      final String value => _prefs.setString(key, value),
      final List<String> value => _prefs.setStringList(key, value),
      final Enum value => _prefs.setString(key, value.name),
      _ => null,
    };
  }

  /// Reset all settings to defaults
  ///
  /// Removes only the settings' own preferences: the same store also holds
  /// the biometric pairing, a pending plaintext deletion and this device's
  /// sync identity. Keeps the active database choice, recent databases,
  /// custom themes and the sync state; sync itself turns off.
  Future<Map<String, dynamic>> resetToDefaults() async {
    for (final key in {
      ...settingDefaults.keys,
      ...enumSettingDefaults.keys,
      SettingsKeys.windowX,
      SettingsKeys.windowY,
      'nav_bar_button_alignment',
      'nav_bar_center_buttons',
    }.difference(_keptOnReset)) {
      await _prefs.remove(key);
    }
    return load();
  }

  static const _keptOnReset = {
    SettingsKeys.databasePath,
    SettingsKeys.recentDatabasePaths,
    SettingsKeys.customThemes,
    SettingsKeys.syncDeviceId,
    SettingsKeys.syncTrustedPeersJson,
    SettingsKeys.syncRevokedPeersJson,
    SettingsKeys.syncLastTrustedPeerId,
    SettingsKeys.syncLastSyncAtIso,
    SettingsKeys.syncDbRevisionId,
    SettingsKeys.syncDbTimestampMillis,
    SettingsKeys.syncStaticPrivateKey,
    SettingsKeys.syncStaticPublicKey,
  };
}
