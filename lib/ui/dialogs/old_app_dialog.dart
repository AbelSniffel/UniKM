import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/old_android_app.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/games_providers.dart';
import '../../shared/state/session_value.dart';
import '../widgets/dialog_helpers.dart';
import '../widgets/notification_system.dart';
import 'import_export_dialog.dart';

/// Whether the move dialog is up. The app shell that shows it is mounted
/// again after each unlock and database switch, and a lock closes it, so it
/// shows again after an unlock.
final _oldAppDialogShowing = sessionValueProvider(false);

/// Shows [showOldAppDialog] while UniKM 1.3.0 is still installed under its
/// old app ID. It can't be dismissed: it closes once the old app is gone.
Future<void> showOldAppDialogIfInstalled(
  BuildContext context,
  WidgetRef ref,
) async {
  if (ref.read(_oldAppDialogShowing)) return;
  final showing = ref.read(_oldAppDialogShowing.notifier)..set(true);
  try {
    if (!await OldAndroidApp.isInstalled() || !context.mounted) return;
    await showOldAppDialog(context, closeWhenUninstalled: true);
  } finally {
    // The providers may be gone by now, as when the app closes during the
    // check.
    if (showing.mounted) showing.set(false);
  }
}

/// Moves the library from UniKM 1.3.0, which this version can't update:
/// export it there, import it here, then uninstall the old app. With
/// [closeWhenUninstalled] it can't be dismissed, and closes once the old app
/// is gone.
Future<void> showOldAppDialog(
  BuildContext context, {
  bool closeWhenUninstalled = false,
}) => showAppDialog<void>(
  context: context,
  barrierDismissible: !closeWhenUninstalled,
  builder: (_) => _OldAppDialog(closeWhenUninstalled: closeWhenUninstalled),
);

class const _OldAppDialog({required final bool closeWhenUninstalled})
    extends ConsumerStatefulWidget {
  @override
  ConsumerState<_OldAppDialog> createState() => _OldAppDialogState();
}

class _OldAppDialogState extends ConsumerState<_OldAppDialog> {
  /// How often to look for the old app after an uninstall was asked for, in
  /// case the system removes it only after this app is back.
  static const uninstallCheckInterval = Duration(seconds: 2);

  AppLifecycleListener? _lifecycle;
  Timer? _uninstallCheck;
  bool _importing = false;
  bool _imported = false;
  bool _uninstalling = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    if (widget.closeWhenUninstalled) {
      _lifecycle = AppLifecycleListener(onResume: _closeIfUninstalled);
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _uninstallCheck?.cancel();
    super.dispose();
  }

  Future<void> _open() async {
    if (!await OldAndroidApp.open()) {
      NotificationManager.instance.error('Couldn\'t open UniKM 1.3.0');
    }
  }

  Future<void> _import() async {
    setState(() => _importing = true);
    String? path;
    try {
      path = await OldAndroidApp.pickExport();
      if (path != null && mounted) {
        final imported = await importFileNow(context, path);
        if (imported && mounted) setState(() => _imported = true);
      }
    } on PlatformException {
      NotificationManager.instance.error('Couldn\'t read that file');
    } finally {
      if (mounted) setState(() => _importing = false);
      // The copy holds the keys unencrypted.
      if (path != null) unawaited(_delete(path));
    }
  }

  static Future<void> _delete(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // The cache is cleared on the next pick.
    }
  }

  Future<void> _uninstall() async {
    if (!_imported && ref.read(allGamesProvider).isEmpty) {
      final uninstall = await showConfirmDialog(
        context: context,
        theme: context.appTheme,
        titleIcon: Icons.warning_amber,
        title: 'Uninstall UniKM 1.3.0?',
        message:
            'Your games aren\'t here yet, and they\'re deleted with the '
            'old app.',
        confirmLabel: 'Uninstall',
        showCancel: true,
        destructive: true,
      );
      if (!uninstall || !mounted) return;
    }
    setState(() => _uninstalling = true);
    final gone = await OldAndroidApp.uninstall();
    if (!mounted) return;
    setState(() => _uninstalling = false);
    if (gone == null) {
      NotificationManager.instance.error('Couldn\'t open the uninstaller');
      return;
    }
    if (!widget.closeWhenUninstalled) return;
    if (gone) return _closeIfUninstalled();
    _uninstallCheck ??= Timer.periodic(
      uninstallCheckInterval,
      (_) => _closeIfUninstalled(),
    );
  }

  /// Closes the dialog once the old app is gone, which ends the move.
  Future<void> _closeIfUninstalled() async {
    if (_closed || await OldAndroidApp.isInstalled() || !mounted || _closed) {
      return;
    }
    _closed = true;
    _uninstallCheck?.cancel();
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route == null || route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
    NotificationManager.instance.success('UniKM 1.3.0 is uninstalled');
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final busy = _importing || _uninstalling;
    return PopScope(
      canPop: !widget.closeWhenUninstalled,
      child: ThemedAlertDialog(
        maxWidth: kCompactDialogWidth,
        showCloseButton: false,
        title: const DialogHeader(
          icon: Icons.drive_file_move_outline,
          title: 'Move from UniKM 1.3.0',
          wrap: true,
        ),
        contentSpacing: 16,
        contentChildren: [
          Text(
            'Your games are still in the old app. Move them here:',
            style: TextStyle(color: theme.textSecondary, height: 1.4),
          ),
          _Step(
            number: 1,
            title: 'Export them',
            hint: 'Settings › Database › Export DB, into a folder in Download',
            action: OutlinedButton(
              onPressed: busy ? null : _open,
              child: const Text('Open'),
            ),
          ),
          _Step(
            number: 2,
            done: _imported,
            title: 'Import them here',
            hint: _imported ? 'Imported' : 'Pick the file you exported',
            action: _imported
                ? OutlinedButton(
                    onPressed: busy ? null : _import,
                    child: const Text('Import'),
                  )
                : ElevatedButton(
                    onPressed: busy ? null : _import,
                    child: const Text('Import'),
                  ),
          ),
          _Step(
            number: 3,
            title: 'Uninstall UniKM 1.3.0',
            hint: 'Once your games are here',
            action: _imported
                ? ElevatedButton(
                    onPressed: busy ? null : _uninstall,
                    child: const Text('Uninstall'),
                  )
                : OutlinedButton(
                    onPressed: busy ? null : _uninstall,
                    child: const Text('Uninstall'),
                  ),
          ),
        ],
      ),
    );
  }
}

/// One step of the move: its number, or a tick once done, what to do, and
/// the button that does it.
class const _Step({
  required final int number,
  required final String title,
  required final String hint,
  required final Widget action,
  final bool done = false,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    // Grows with the text size, so the number stays inside.
    final scaler = MediaQuery.textScalerOf(context);
    return Row(
      spacing: 12,
      children: [
        Container(
          width: scaler.scale(28),
          height: scaler.scale(28),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: done ? theme.accent : theme.accent.withValues(alpha: 0.18),
            shape: BoxShape.circle,
          ),
          child: done
              ? Icon(
                  Icons.check,
                  size: scaler.scale(18),
                  color: theme.onAccentText,
                )
              : Text(
                  '$number',
                  style: TextStyle(
                    color: theme.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: theme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                hint,
                style: TextStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        action,
      ],
    );
  }
}
