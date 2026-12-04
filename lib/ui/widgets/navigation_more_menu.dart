/// The navigation panel's More menu: the library view, Create backup and
/// Updates.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/application/update_controller.dart';
import '../../core/services/platform_file_actions.dart';
import '../../core/settings/settings_model.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_providers.dart';
import '../dialogs/backup_dialogs.dart' show createManualBackup;
import 'app_progress_indicator.dart';
import 'popup_menu_helpers.dart';

/// Where a navigation panel menu opens: beside a side panel, and past the
/// edge of a top or bottom one.
({Alignment alignment, Offset offset}) navigationMenuPlacement(
  NavBarPosition position,
) => (
  alignment: position == NavBarPosition.left
      ? Alignment.topRight
      : Alignment.bottomLeft,
  offset: switch (position) {
    NavBarPosition.left || NavBarPosition.right => const Offset(8, 0),
    NavBarPosition.top || NavBarPosition.bottom => const Offset(0, 8),
  },
);

/// The meatball button that ends the navigation panel's last button group.
/// It carries the Updates dot.
class const NavigationMoreMenuButton({
  super.key,
  required final NavBarPosition position,
}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<NavigationMoreMenuButton> createState() =>
      _NavigationMoreMenuButtonState();
}

class _NavigationMoreMenuButtonState
    extends ConsumerState<NavigationMoreMenuButton>
    with MenuToggle {
  /// The selected view's checkmark room, kept on the other views too, so the
  /// menu keeps its width as the view changes.
  static const _checkSpace = SizedBox(width: 18);

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final grid = ref.watch(viewModeProvider) == GameListViewMode.grid;
    final density = resolveListViewDensityMode(
      slimListView: ref.watch(
        gameCardSettingsProvider.select((s) => s.slimListView),
      ),
    );
    final updateDot = ref.watch(
      pageNotificationsProvider.select((s) => s.contains(NavItem.updates)),
    );
    final placement = navigationMenuPlacement(widget.position);
    return AppMenuAnchor(
      controller: menu,
      childFocusNode: menuFocusNode,
      alignment: placement.alignment,
      alignmentOffset: placement.offset,
      menuChildren: [
        appMenuItem(
          theme,
          selected: grid,
          trailing: grid ? null : _checkSpace,
          leading: const Icon(Icons.apps, size: 18),
          onPressed: () => ref
              .read(viewModeProvider.notifier)
              .setViewMode(GameListViewMode.grid),
          child: const Text('Grid view'),
        ),
        for (final mode in [
          if (!PlatformFileActions.isMobilePlatform)
            ListViewDensityMode.regular,
          ListViewDensityMode.slim,
        ])
          appMenuItem(
            theme,
            selected: !grid && density == mode,
            trailing: !grid && density == mode ? null : _checkSpace,
            leading: Icon(
              mode == ListViewDensityMode.slim
                  ? Icons.view_headline
                  : Icons.view_list,
              size: 18,
            ),
            onPressed: () => ref.read(settingsProvider.notifier).setMany({
              ...listViewDensityModeSettings(mode),
              SettingsKeys.gameListViewMode: GameListViewMode.list,
            }),
            child: Text('${mode.displayName} list view'),
          ),
        appMenuDivider(theme),
        appMenuItem(
          theme,
          leading: const Icon(Icons.backup, size: 18),
          onPressed: ref.watch(databaseSwitchingProvider)
              ? null
              : () => createManualBackup(ref),
          child: const Text('Create backup'),
        ),
        appMenuItem(
          theme,
          leading: const _UpdateIcon(),
          onPressed: () =>
              ref.read(updateDialogOpenProvider.notifier).set(true),
          child: const Text('Updates'),
        ),
      ],
      builder: (context, controller, _) => Focus(
        focusNode: menuFocusNode,
        child: Semantics(
          expanded: controller.isOpen,
          child: AppNavigationButton(
            key: const ValueKey('nav-more-menu'),
            isSelected: false,
            isEnabled: true,
            isHorizontal:
                widget.position == NavBarPosition.top ||
                widget.position == NavBarPosition.bottom,
            onTap: toggleMenu,
            iconData: Icons.more_horiz_rounded,
            labelVisible: false,
            hasNotification: updateDot,
            tooltipMessage: 'More',
          ),
        ),
      ),
    );
  }
}

/// Updates' state: a spinner while checking or downloading, and the accent
/// while an update waits. It watches only while the menu is open.
class const _UpdateIcon() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:busy, :ready) = ref.watch(
      updateProvider.select(
        (s) => (
          busy: s.isChecking || s.isDownloading,
          ready: s.downloadedFilePath != null,
        ),
      ),
    );
    final available = ref.watch(
      pageNotificationsProvider.select((s) => s.contains(NavItem.updates)),
    );
    if (busy) return const AppCircularProgressIndicator.icon(size: 18);
    return Icon(
      ready ? Icons.file_download_done : Icons.download_rounded,
      size: 18,
      color: ready || available ? context.appTheme.accent : null,
    );
  }
}
