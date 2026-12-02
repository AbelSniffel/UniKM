/// Shared game-card action handlers used by both [GameTile] and [SelectionRibbon].
///
/// All methods accept an explicit [targets] list so each call site can determine
/// its own scope (single card vs. all selected games) independently.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../models/game.dart';
import '../../providers/app_providers.dart';
import '../dialogs/copy_actions_dialog.dart';
import '../dialogs/delete_games_dialog.dart';
import '../dialogs/game_editor_dialog.dart';
import '../dialogs/steam_lookup_dialog.dart';
import '../widgets/notification_system.dart';

/// Reads a provider through a widget's ref or a provider container.
typedef _Read = T Function<T>(ProviderListenable<T> provider);

abstract final class GameSelectionActions {
  static bool _syncOperationLocked(_Read read, {required String action}) {
    if (!read(deviceSyncServiceProvider).isReceiverSyncInFlight) return false;
    NotificationManager.instance.warning(
      'Cannot $action while device sync is in progress',
    );
    return true;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Details
  // ───────────────────────────────────────────────────────────────────────────

  /// Opens the Game Editor dialog for [targets], or all currently-selected
  /// games when [targets] is omitted.
  ///
  /// [initialGame] is the game to show first (defaults to [targets.first]).
  static void openDetails(
    BuildContext context,
    WidgetRef ref, {
    required List<Game> targets,
    Game? initialGame,
  }) {
    if (_syncOperationLocked(ref.read, action: 'edit games')) return;
    if (ref.read(batchFetchProvider).isActive) {
      NotificationManager.instance.info(
        'Please wait for the Steam fetch to complete before opening Game Editor',
      );
      return;
    }
    if (targets.isEmpty) {
      NotificationManager.instance.info('No games selected');
      return;
    }

    showGameEditorDialog(
      context,
      initialGame ?? targets.first,
      gameIds: [for (final game in targets) game.id],
      onViewedGame: (gameId) async {
        final game = ref.read(gamesByIdProvider)[gameId];
        if (game != null) await markGameAsViewed(ref, game);
      },
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Copy
  // ───────────────────────────────────────────────────────────────────────────

  static void showCopyDialog(
    BuildContext context,
    WidgetRef ref,
    List<Game> targets,
  ) {
    if (targets.isEmpty) {
      NotificationManager.instance.info('No games selected');
      return;
    }
    showCopyActionsDialog(context, targets);
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Steam page
  // ───────────────────────────────────────────────────────────────────────────

  static Future<void> openSteamPages(WidgetRef ref, List<Game> targets) async {
    if (targets.isEmpty) {
      NotificationManager.instance.info('No Steam games selected');
      return;
    }

    final opened = <Game>[];
    for (final game in targets) {
      final url = Uri.parse(
        steamPageUrl(appId: game.steamAppId, title: game.title),
      );

      try {
        if (await launchUrl(url, mode: LaunchMode.externalApplication)) {
          opened.add(game);
          continue;
        }
      } catch (_) {}
      NotificationManager.instance.error(
        'Failed to open Steam page for ${game.title}',
      );
    }

    if (opened.isEmpty) return;
    NotificationManager.instance.info(
      opened.length == 1
          ? 'Opened Steam page for ${opened.first.title}'
          : 'Opened Steam pages for ${opened.length} games',
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Redeem
  // ───────────────────────────────────────────────────────────────────────────

  /// Opens the store page that redeems each Steam or GOG key, then offers to
  /// mark those games as used.
  static Future<void> openRedeemPages(
    ProviderContainer container,
    List<Game> targets,
  ) async {
    final pages = [
      for (final game in targets)
        if (redeemPageUrl(game.platform, game.gameKey) case final url?)
          (game: game, url: url),
    ];
    if (pages.isEmpty) {
      NotificationManager.instance.info('No Steam or GOG keys selected');
      return;
    }

    for (final (:game, :url) in pages) {
      try {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      } catch (_) {
        NotificationManager.instance.error(
          'Failed to open the redeem page for ${game.title}',
        );
      }
    }

    final unused = [
      for (final page in pages)
        if (!page.game.isUsed) page.game,
    ];
    late final NotificationHandle notice;
    notice = NotificationManager.instance.showHandle(
      message: pages.length == 1
          ? 'Opened the redeem page for ${pages.first.game.title}'
          : 'Opened ${pages.length} redeem pages',
      actionLabel: unused.isEmpty ? null : 'Mark as Used',
      onAction: () {
        notice.dismiss();
        _setUsed(container.read, unused, true);
      },
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Steam data fetch
  // ───────────────────────────────────────────────────────────────────────────

  static Future<void> fetchSteamData(
    BuildContext context,
    WidgetRef ref,
    List<Game> targets,
  ) async {
    final steamTargets = targets.where((g) => g.platform == 'Steam').toList();

    if (steamTargets.isEmpty) {
      NotificationManager.instance.info('No Steam games selected');
      return;
    }

    if (ref.read(batchFetchProvider).isActive) {
      NotificationManager.instance.info('A fetch is already in progress');
      return;
    }

    await (steamTargets.length == 1
        ? performSingleSteamLookup(context, ref, steamTargets.first)
        : performSteamBatchLookup(context, steamTargets));
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Toggle used
  // ───────────────────────────────────────────────────────────────────────────

  static Future<void> toggleUsed(
    WidgetRef ref,
    List<Game> targets,
    bool nextValue,
  ) => _setUsed(ref.read, targets, nextValue);

  static Future<void> _setUsed(
    _Read read,
    List<Game> targets,
    bool nextValue,
  ) async {
    if (_syncOperationLocked(read, action: 'edit games')) return;
    if (read(batchFetchProvider).isActive) {
      NotificationManager.instance.warning(
        'Cannot edit games while Steam data fetch is in progress',
      );
      return;
    }

    final ok = await read(gamesProvider.notifier)
        .setGamesUsed(targets.map((g) => g.id).toList(), nextValue);

    if (!ok) {
      final error = read(gamesProvider.select((s) => s.editError));
      NotificationManager.instance.error(error ?? 'Failed to update games');
      return;
    }

    final status = nextValue ? 'used' : 'unused';
    NotificationManager.instance.info(
      targets.length == 1
          ? 'Marked as $status'
          : 'Marked ${targets.length} games as $status',
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Delete
  // ───────────────────────────────────────────────────────────────────────────

  /// Deletes [targets] once confirmed; whether they were deleted. Every way
  /// to delete (menus, the selection ribbon, the Delete key, the Game
  /// Editor) goes through here, so each waits out a sync or Steam fetch and
  /// reports a failure.
  static Future<bool> deleteGames(
    BuildContext context,
    WidgetRef ref,
    AppThemeData theme,
    List<Game> targets,
  ) async {
    if (_syncOperationLocked(ref.read, action: 'delete games')) return false;
    if (ref.read(batchFetchProvider).isActive) {
      NotificationManager.instance.warning(
        'Cannot delete games while Steam data fetch is in progress',
      );
      return false;
    }

    if (targets.isEmpty) return false;
    final confirmed = await showDeleteGamesDialog(
      context,
      theme,
      targets.length,
      gameTitle: targets.length == 1 ? targets.first.title : null,
    );
    if (!confirmed) return false;

    final ids = targets.map((g) => g.id).toList();
    final ok = await ref.read(gamesProvider.notifier).deleteGames(ids);

    if (!ok) {
      final error = ref.read(gamesProvider.select((s) => s.editError));
      NotificationManager.instance.error(error ?? 'Failed to delete games');
      return false;
    }

    NotificationManager.instance.success(
      targets.length == 1
          ? 'Deleted: ${targets.first.title}'
          : 'Deleted ${targets.length} games',
    );
    return true;
  }
}
