/// Game library grid/list view with loading, error, and empty states
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/settings/settings_model.dart';
import '../../../core/shortcuts/app_shortcuts.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../dialogs/import_export_dialog.dart';
import '../../widgets/app_progress_indicator.dart';
import '../../widgets/app_scrollbar.dart';
import '../../widgets/game_tile.dart';
import '../../widgets/selection_overlay.dart' as app_selection_overlay;
import 'game_card_reveal.dart';

/// The library's scroll controller. A layout switch keeps the scroll offset,
/// which can lie past the end of a shorter layout: the library then starts
/// at that layout's end at once, instead of springing back to it over an
/// empty page.
class LibraryScrollController({super.initialScrollOffset})
    extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _LibraryScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _LibraryScrollPosition({
  required super.physics,
  required super.context,
  super.initialPixels,
  super.keepScrollOffset,
  super.oldPosition,
  super.debugLabel,
}) extends ScrollPositionWithSingleContext {
  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Past the end without scrolling there, as after a layout switch or when
    // the last games leave: lay out again at the end. A correction sends no
    // scroll notification, so the cards there reveal as for a new layout.
    if (hasPixels &&
        pixels > maxScrollExtent &&
        !(activity?.isScrolling ?? false)) {
      correctPixels(math.max(minScrollExtent, maxScrollExtent));
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

class const GameLibraryView({
  super.key,
  required final ScrollController scrollController,
  final bool animateEntries = false,
  required final FocusNode gameListFocusNode,
  required final VoidCallback onSelectAll,
  required final Future<void> Function() onDeleteSelection,
  required final Future<void> Function() onCopySelection,
}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<GameLibraryView> createState() => _GameLibraryViewState();
}

class _GameLibraryViewState extends ConsumerState<GameLibraryView>
    with WidgetsBindingObserver {
  var _revealCoordinator = GameCardRevealCoordinator();
  Object? _database;
  (GameListViewMode, bool)? _layout;

  /// Where each game is in the list, so a card a filter moves keeps its
  /// element and state.
  List<int>? _indexedIds;
  Map<int, int> _indexOf = const {};
  static const double _gridCacheExtent = kGridCardHeight + kGridCardSpacing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Heard before the frame the new size builds, which is when a card the
  // size brings into view would otherwise first be drawn unrevealed.
  @override
  void didChangeMetrics() => _revealCoordinator.onWindowResize();

  @override
  Widget build(BuildContext context) {
    final database = ref.watch(databaseProvider);
    final theme = ref.watch(themeProvider);
    // Use select to watch specific parts of state relevant to the list
    final isLoading = ref.watch(gamesProvider.select((s) => s.isLoading));
    final error = ref.watch(gamesProvider.select((s) => s.error));
    // Metadata changes are observed by each card without rebuilding the list.
    final gameIds = ref.watch(filteredGameIdsProvider);
    final viewMode = ref.watch(viewModeProvider);
    // The slim setting stays on in grid view, which it does not change.
    final slimList =
        viewMode == GameListViewMode.list &&
        ref.watch(gameCardSettingsProvider.select((s) => s.slimListView));
    // Every layout switch reveals the cards anew, even ones seen before. The
    // slim list has no covers to fade in, so only its layout reveals, not
    // scrolling: its cards are plain, as light to scroll as can be.
    final layout = (viewMode, slimList);
    if (!identical(database, _database) || _layout != layout) {
      _database = database;
      _layout = layout;
      _revealCoordinator = GameCardRevealCoordinator(scrollReveals: !slimList);
    }

    if (isLoading) return _buildLoadingState(theme);
    if (error != null) return _buildErrorState(theme, error);
    if (gameIds.isEmpty) {
      final hasActiveFilters = ref.watch(
        gamesProvider.select(
          (s) =>
              s.filter.searchQuery.isNotEmpty ||
              s.filter.platformFilter != null ||
              s.filter.tagFilters.isNotEmpty ||
              s.filter.showDeadlineOnly ||
              s.filter.showDlcOnly ||
              s.filter.showVrOnly ||
              s.filter.showUsedOnly ||
              s.filter.showNoPicturesOnly ||
              s.filter.showNoTagsOnly,
        ),
      );

      return _buildEmptyState(theme, hasActiveFilters);
    }

    // List is ready
    return FocusableActionDetector(
      focusNode: widget.gameListFocusNode,
      shortcuts: AppShortcuts.gameList,
      actions: {
        SelectAllGamesIntent: CallbackAction<SelectAllGamesIntent>(
          onInvoke: (_) {
            widget.onSelectAll();
            return null;
          },
        ),
        DeleteSelectionIntent: CallbackAction<DeleteSelectionIntent>(
          onInvoke: (_) async {
            await widget.onDeleteSelection();
            return null;
          },
        ),
        CopySelectionIntent: CallbackAction<CopySelectionIntent>(
          onInvoke: (_) async {
            await widget.onCopySelection();
            return null;
          },
        ),
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          if (!widget.gameListFocusNode.hasFocus) {
            FocusScope.of(context).requestFocus(widget.gameListFocusNode);
          }
        },
        child: _buildGameList(gameIds, viewMode, slimList),
      ),
    );
  }

  Widget _buildLoadingState(AppThemeData theme) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const AppCircularProgressIndicator(),
        const SizedBox(height: 16),
        Text('Loading games...', style: TextStyle(color: theme.textSecondary)),
      ],
    ),
  );

  Widget _buildErrorState(AppThemeData theme, String error) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.error, size: 64, color: theme.error),
        const SizedBox(height: 16),
        Text(
          'Error loading games',
          style: TextStyle(
            color: theme.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: kElementVSpacing),
        Text(
          error,
          style: TextStyle(color: theme.textSecondary),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        ElevatedButton.icon(
          onPressed: () => ref.read(gamesProvider.notifier).refresh(),
          icon: const Icon(Icons.refresh),
          label: const Text('Retry'),
        ),
      ],
    ),
  );

  Widget _buildEmptyState(AppThemeData theme, bool hasFilters) => LayoutBuilder(
    builder: (context, constraints) {
      final minHeight = constraints.hasBoundedHeight
          ? (constraints.maxHeight - 16).clamp(0.0, double.infinity)
          : 0.0;

      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  hasFilters ? Icons.filter_alt_off : Icons.videogame_asset_off,
                  size: 64,
                  color: theme.textHint,
                ),
                const SizedBox(height: 16),
                Text(
                  hasFilters ? 'No games match your filters' : 'No games yet',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: theme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: kElementVSpacing),
                Text(
                  hasFilters
                      ? 'Try adjusting your filters or search query'
                      : 'Add your first game or import an existing library',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.textSecondary),
                ),
                const SizedBox(height: 20),
                // Side by side, the main action first, wrapping on a narrow
                // screen.
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: kElementHSpacing,
                  runSpacing: kElementVSpacing,
                  children: hasFilters
                      ? [
                          ElevatedButton.icon(
                            onPressed: () => ref
                                .read(gamesProvider.notifier)
                                .clearAllFilters(),
                            icon: const Icon(Icons.filter_alt_off),
                            label: const Text('Clear Filters'),
                          ),
                        ]
                      : [
                          ElevatedButton.icon(
                            onPressed: () => ref
                                .read(currentNavProvider.notifier)
                                .set(NavItem.addGames),
                            icon: const Icon(Icons.add),
                            label: const Text('Add Game'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => showImportDialog(context),
                            icon: const Icon(Icons.download),
                            label: const Text('Import Games'),
                          ),
                        ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _buildGameList(
    List<int> gameIds,
    GameListViewMode viewMode,
    bool slimList,
  ) {
    final scrollController = widget.scrollController;
    if (!identical(gameIds, _indexedIds)) {
      _indexedIds = gameIds;
      _indexOf = {for (final (i, id) in gameIds.indexed) id: i};
    }
    final design = viewMode == GameListViewMode.grid
        ? GameTileDesign.grid
        : slimList
        ? GameTileDesign.slim
        : GameTileDesign.list;
    final listSpacing = slimList ? kSlimListCardSpacing : kListCardSpacing;
    final listItemExtent =
        (slimList ? kSlimListCardHeight : kListCardHeight) + listSpacing;
    // On desktop the scrollbar keeps to a gutter of its own beside the
    // cards instead of the scroll view's own over their padding.
    final behavior = ScrollConfiguration.of(context);
    final gutter = switch (behavior.getPlatform(context)) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
    Widget scrolling(Widget view) => gutter
        ? ScrollConfiguration(
            behavior: behavior.copyWith(scrollbars: false),
            child: view,
          )
        : view;
    // NOTE: selectedGameIds is intentionally NOT watched here.
    // The shell owns the selection ribbon, so selection changes do not
    // rebuild the grid/list.
    final library = _GameLibraryDragSelectionLayer(
      gameIds: gameIds,
      viewMode: viewMode,
      scrollController: scrollController,
      listItemExtent: listItemExtent,
      child: scrolling(
        viewMode == GameListViewMode.grid
            ? GridView.builder(
                scrollCacheExtent: ScrollCacheExtent.pixels(_gridCacheExtent),
                key: const PageStorageKey('game-library-scroll'),
                controller: scrollController,
                padding: const EdgeInsets.all(12),
                addAutomaticKeepAlives: false,
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: kGridCardWidth + kGridCardSpacing,
                  mainAxisExtent: kGridCardHeight + kGridCardSpacing,
                  crossAxisSpacing: kGridCardSpacing,
                  mainAxisSpacing: kGridCardSpacing,
                ),
                itemCount: gameIds.length,
                findChildIndexCallback: _findIndex,
                itemBuilder: (context, index) => _card(gameIds[index], design),
              )
            : ListView.builder(
                scrollCacheExtent: ScrollCacheExtent.pixels(listItemExtent * 2),
                key: const PageStorageKey('game-library-scroll'),
                controller: scrollController,
                itemExtent: listItemExtent,
                padding: const EdgeInsets.all(12),
                addAutomaticKeepAlives: false,
                itemCount: gameIds.length,
                findChildIndexCallback: _findIndex,
                itemBuilder: (context, index) => Padding(
                  key: ValueKey(gameIds[index]),
                  padding: EdgeInsets.only(bottom: listSpacing),
                  child: _card(gameIds[index], design),
                ),
              ),
      ),
    );
    final scrolled = gutter
        ? _ScrollbarGutter(controller: scrollController, child: library)
        : library;
    return widget.animateEntries
        ? NotificationListener(
            onNotification: _revealCoordinator.onNotification,
            child: SizeChangedLayoutNotifier(child: scrolled),
          )
        : scrolled;
  }

  int? _findIndex(Key key) => key is ValueKey<int> ? _indexOf[key.value] : null;

  /// The card for [gameId], keyed by it, revealed by an entry animation when
  /// enabled.
  Widget _card(int gameId, GameTileDesign design) => GameTile(
    key: ValueKey(gameId),
    gameId: gameId,
    design: design,
    coordinator: widget.animateEntries ? _revealCoordinator : null,
  );
}

class const _GameLibraryDragSelectionLayer({
  required final List<int> gameIds,
  required final GameListViewMode viewMode,
  required final ScrollController scrollController,
  required final double listItemExtent,
  required final Widget child,
}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<_GameLibraryDragSelectionLayer> createState() =>
      _GameLibraryDragSelectionLayerState();
}

class _GameLibraryDragSelectionLayerState
    extends ConsumerState<_GameLibraryDragSelectionLayer>
    with SingleTickerProviderStateMixin {
  static const double _dragStartSlop = 6.0;
  static const double _contentPadding = 12.0;

  /// The steps below are per 16 ms; ticks scale them by the real frame time.
  static const _autoScrollTickMicros = 16000;

  // Marquee tuning knobs.
  static const double _autoScrollEdgeExtent = 72.0;
  static const double _autoScrollMinStep = 4.0;
  static const double _autoScrollMaxStep = 18.0;

  int? _paintPointer;
  Offset? _paintDownGlobal;
  Offset? _paintPreviousContent;
  bool _painting = false;
  final Set<int> _paintVisited = {};

  bool get _isCtrlPressed =>
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  bool get _isShiftPressed => HardwareKeyboard.instance.isShiftPressed;

  // Sweep every row between raw pointer samples. MouseRegion.onEnter only sees
  // the row under a sampled position and can miss rows during a fast drag.
  void _paintListSelection(Offset globalPosition) {
    final local = _toLocal(globalPosition);
    final previous = _paintPreviousContent;
    final box = _renderBox;
    if (local == null || previous == null || box == null || !box.hasSize) {
      return;
    }
    final current = _toContentOffset(local);
    _paintPreviousContent = current;
    final left = _contentPadding;
    final right = box.size.width - _contentPadding;
    // Clip the swept segment horizontally to the row bounds.
    var start = 0.0;
    var end = 1.0;
    final dx = current.dx - previous.dx;
    if (dx == 0) {
      if (current.dx < left || current.dx > right) return;
    } else {
      final a = (left - previous.dx) / dx;
      final b = (right - previous.dx) / dx;
      start = (a < b ? a : b).clamp(0.0, 1.0);
      end = (a > b ? a : b).clamp(0.0, 1.0);
      if ((a < b ? a : b) > 1 || (a > b ? a : b) < 0) return;
    }
    final dy = current.dy - previous.dy;
    final startY = previous.dy + dy * start;
    final endY = previous.dy + dy * end;
    final first =
        (((startY < endY ? startY : endY) - _contentPadding) /
                widget.listItemExtent)
            .floor()
            .clamp(0, widget.gameIds.length);
    final last =
        (((startY > endY ? startY : endY) - _contentPadding) /
                widget.listItemExtent)
            .floor()
            .clamp(-1, widget.gameIds.length - 1);
    final selection = Set<int>.from(ref.read(gamesProvider).selectedGameIds);
    int? lastVisited;
    for (var index = first; index <= last; index++) {
      final id = widget.gameIds[index];
      if (!_paintVisited.add(id)) continue;
      if (!selection.add(id)) selection.remove(id);
      lastVisited = id;
    }
    if (lastVisited != null) {
      ref.read(gamesProvider.notifier).setSelection(selection);
      ref.read(lastSelectedGameIdProvider.notifier).set(lastVisited);
    }
  }

  void _clearPaintTracking() {
    _paintPointer = null;
    _paintDownGlobal = null;
    _paintPreviousContent = null;
    _painting = false;
    _paintVisited.clear();
  }

  int? _activePointer;
  Offset? _pointerDownGlobal;
  Offset? _marqueeStartContent;
  Offset? _marqueeCurrentLocal;
  bool _isShiftMarqueeActive = false;
  Set<int> _marqueeSelectedIds = const <int>{};
  // Follows the display refresh, so scrolling is even at 120 Hz and above.
  late final Ticker _autoScrollTicker = createTicker(_autoScrollTick);
  Duration _lastAutoScrollTick = Duration.zero;
  double _autoScrollStep = 0.0;

  RenderBox? get _renderBox => context.findRenderObject() as RenderBox?;

  Offset? _toLocal(Offset globalPosition) {
    final box = _renderBox;
    return box == null || !box.hasSize
        ? null
        : box.globalToLocal(globalPosition);
  }

  double get _scrollOffset =>
      widget.scrollController.hasClients ? widget.scrollController.offset : 0.0;

  Offset _toContentOffset(Offset localOffset) =>
      localOffset.translate(0, _scrollOffset);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _autoScrollTicker.dispose();
    super.dispose();
  }

  /// Releasing Shift ends a marquee like releasing the mouse button: the
  /// selection stays and the overlay goes.
  bool _handleKey(KeyEvent event) {
    if (event is KeyUpEvent && _activePointer != null && !_isShiftPressed) {
      _clearMarqueeTracking();
    }
    return false;
  }

  void _stopAutoScroll() {
    if (_autoScrollTicker.isActive) _autoScrollTicker.stop();
    _autoScrollStep = 0.0;
  }

  void _refreshMarqueeSelection(Offset currentLocal) {
    final startContent = _marqueeStartContent;
    if (startContent == null) return;
    final nextSelection = _computeMarqueeSelection(
      startContent,
      _toContentOffset(currentLocal),
    );
    ref.read(gamesProvider.notifier).setSelection(nextSelection);
    ref
        .read(lastSelectedGameIdProvider.notifier)
        .set(nextSelection.isEmpty ? null : nextSelection.last);

    setState(() {
      _isShiftMarqueeActive = true;
      _marqueeCurrentLocal = currentLocal;
      _marqueeSelectedIds = nextSelection.toSet();
    });
  }

  /// Scrolls faster the closer the pointer is to the top or bottom edge.
  double _computeAutoScrollStep(double pointerDy, double viewportHeight) {
    if (viewportHeight <= 0) return 0.0;
    final (direction, distance) = pointerDy < _autoScrollEdgeExtent
        ? (-1.0, pointerDy)
        : pointerDy > viewportHeight - _autoScrollEdgeExtent
        ? (1.0, viewportHeight - pointerDy)
        : (0.0, 0.0);
    if (direction == 0) return 0.0;
    final proximity =
        1.0 -
        (distance.clamp(0.0, _autoScrollEdgeExtent) / _autoScrollEdgeExtent);
    return direction *
        (_autoScrollMinStep +
            ((_autoScrollMaxStep - _autoScrollMinStep) *
                (proximity * proximity)));
  }

  void _updateAutoScroll(Offset currentLocal) {
    final box = _renderBox;
    final controller = widget.scrollController;
    if (box == null || !box.hasSize || !controller.hasClients) {
      _stopAutoScroll();
      return;
    }

    final nextStep = _computeAutoScrollStep(currentLocal.dy, box.size.height);
    if (nextStep.abs() < 0.01) {
      _stopAutoScroll();
      return;
    }

    _autoScrollStep = nextStep;
    if (!_autoScrollTicker.isActive) {
      _lastAutoScrollTick = Duration.zero;
      _autoScrollTicker.start();
    }
  }

  void _autoScrollTick(Duration elapsed) {
    if (!_isShiftPressed || !_isShiftMarqueeActive) {
      _stopAutoScroll();
      return;
    }

    final scrollController = widget.scrollController;
    final currentLocalPosition = _marqueeCurrentLocal;
    if (!scrollController.hasClients || currentLocalPosition == null) {
      _stopAutoScroll();
      return;
    }

    final frameMicros = (elapsed - _lastAutoScrollTick).inMicroseconds;
    _lastAutoScrollTick = elapsed;
    if (frameMicros <= 0) return;
    final position = scrollController.position;
    final currentOffset = scrollController.offset;
    final step = _autoScrollStep * frameMicros / _autoScrollTickMicros;
    final nextOffset = (currentOffset + step).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((nextOffset - currentOffset).abs() < 0.01) {
      _stopAutoScroll();
      return;
    }

    scrollController.jumpTo(nextOffset);
    _refreshMarqueeSelection(currentLocalPosition);
  }

  void _clearMarqueeTracking() {
    _activePointer = null;
    _pointerDownGlobal = null;
    _stopAutoScroll();
    final visible =
        _isShiftMarqueeActive ||
        _marqueeStartContent != null ||
        _marqueeCurrentLocal != null ||
        _marqueeSelectedIds.isNotEmpty;
    void reset() {
      _isShiftMarqueeActive = false;
      _marqueeStartContent = null;
      _marqueeCurrentLocal = null;
      _marqueeSelectedIds = const <int>{};
    }

    visible ? setState(reset) : reset();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        (event.buttons & kPrimaryMouseButton) == 0) {
      return;
    }
    if (widget.viewMode == GameListViewMode.list &&
        !_isShiftPressed &&
        (_isCtrlPressed || ref.read(selectionMultiSelectModeProvider))) {
      final local = _toLocal(event.position);
      if (local == null) return;
      _paintPointer = event.pointer;
      _paintDownGlobal = event.position;
      _paintPreviousContent = _toContentOffset(local);
      _paintVisited.clear();
      _painting = false;
      return;
    }
    if (!_isShiftPressed) return;

    _activePointer = event.pointer;
    _pointerDownGlobal = event.position;
    final startLocal = _toLocal(event.position);
    if (startLocal == null) {
      _clearMarqueeTracking();
      return;
    }

    _marqueeStartContent = _toContentOffset(startLocal);
    _marqueeCurrentLocal = startLocal;
    _isShiftMarqueeActive = false;
    _marqueeSelectedIds = const <int>{};
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    if (event.pointer == _paintPointer &&
        (event.buttons & kPrimaryMouseButton) != 0) {
      if (!_painting &&
          (event.position - _paintDownGlobal!).distance > _dragStartSlop) {
        _painting = true;
        ref.read(dragSelectionProvider.notifier).start();
      }
      if (_painting) _paintListSelection(event.position);
      return;
    }
    final downGlobal = _pointerDownGlobal;
    if (event.pointer != _activePointer ||
        !_isShiftPressed ||
        (event.buttons & kPrimaryMouseButton) == 0 ||
        downGlobal == null ||
        _marqueeStartContent == null) {
      return;
    }
    final currentLocal = _toLocal(event.position);
    if (currentLocal == null) return;
    final exceededSlop =
        (event.position - downGlobal).distance > _dragStartSlop;
    if (!exceededSlop && !_isShiftMarqueeActive) return;
    _refreshMarqueeSelection(currentLocal);
    _updateAutoScroll(currentLocal);
  }

  /// Pointer up finishes a paint sweep; cancel drops it.
  void _handlePointerEnd(PointerEvent event) {
    if (event.pointer == _paintPointer) {
      if (_painting && event is PointerUpEvent) {
        _paintListSelection(event.position);
      }
      _clearPaintTracking();
    }
    if (event.kind == PointerDeviceKind.mouse) {
      ref.read(dragSelectionProvider.notifier).stop();
    }
    if (event.pointer == _activePointer) _clearMarqueeTracking();
  }

  List<int> _computeMarqueeSelection(Offset start, Offset current) {
    final box = _renderBox;
    final rect = Rect.fromPoints(start, current);
    if (box == null || !box.hasSize || rect.width <= 0 && rect.height <= 0) {
      return const <int>[];
    }

    return switch (widget.viewMode) {
      GameListViewMode.list => _computeListSelection(rect, box.size.width),
      GameListViewMode.grid => _computeGridSelection(rect, box.size.width),
    };
  }

  List<int> _computeListSelection(Rect rect, double viewportWidth) {
    final rowWidth = viewportWidth - (_contentPadding * 2);
    if (rect.right <= _contentPadding ||
        rect.left >= _contentPadding + rowWidth) {
      return const [];
    }
    final first = ((rect.top - _contentPadding) / widget.listItemExtent)
        .floor()
        .clamp(0, widget.gameIds.length);
    final end = ((rect.bottom - _contentPadding) / widget.listItemExtent)
        .ceil()
        .clamp(0, widget.gameIds.length);

    final selectedIds = <int>[];
    for (var index = first; index < end; index++) {
      final top = _contentPadding + (index * widget.listItemExtent);
      final itemRect = Rect.fromLTWH(
        _contentPadding,
        top,
        rowWidth,
        widget.listItemExtent,
      );
      if (itemRect.overlaps(rect)) selectedIds.add(widget.gameIds[index]);
    }
    return selectedIds;
  }

  List<int> _computeGridSelection(Rect rect, double viewportWidth) {
    final availableWidth = (viewportWidth - (_contentPadding * 2)).clamp(
      1.0,
      double.infinity,
    );
    final columns =
        (availableWidth /
                ((kGridCardWidth + kGridCardSpacing) + kGridCardSpacing))
            .ceil()
            .clamp(1, 9999);
    final tileWidth =
        (availableWidth - ((columns - 1) * kGridCardSpacing)) / columns;
    final rowExtent = (kGridCardHeight + kGridCardSpacing) + kGridCardSpacing;
    final firstRow = ((rect.top - _contentPadding) / rowExtent).floor().clamp(
      0,
      widget.gameIds.length,
    );
    final endRow = ((rect.bottom - _contentPadding) / rowExtent).ceil().clamp(
      0,
      widget.gameIds.length,
    );
    final first = (firstRow * columns).clamp(0, widget.gameIds.length);
    final end = (endRow * columns).clamp(0, widget.gameIds.length);

    final selectedIds = <int>[];
    for (var index = first; index < end; index++) {
      final row = index ~/ columns;
      final column = index % columns;
      final left = _contentPadding + (column * (tileWidth + kGridCardSpacing));
      final top = _contentPadding + (row * rowExtent);
      final itemRect = Rect.fromLTWH(left, top, tileWidth, rowExtent);
      if (itemRect.overlaps(rect)) selectedIds.add(widget.gameIds[index]);
    }
    return selectedIds;
  }

  @override
  Widget build(BuildContext context) {
    final marqueeStartLocal = _marqueeStartContent?.translate(
      0,
      -_scrollOffset,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_isShiftMarqueeActive &&
              marqueeStartLocal != null &&
              _marqueeCurrentLocal != null)
            IgnorePointer(
              child: app_selection_overlay.SelectionOverlay(
                startPosition: marqueeStartLocal,
                currentPosition: _marqueeCurrentLocal!,
                selectedCount: _marqueeSelectedIds.length,
              ),
            ),
        ],
      ),
    );
  }
}

/// The library's scrollbar in a gutter of its own, [_width] wide, right of
/// the cards and their padding, so it never covers a card. It looks as every
/// other scrollbar does (the theme's margins), [_edge] in from the library's
/// edge so its track doesn't run into it: its track is 6 px from the cards,
/// as close as a hovered card, which grows 6 px, may come without touching
/// it. As wide a strip on the left keeps the cards centred, 24 px in. Its track spans the cards' height: padded,
/// not the theme's main-axis margin, which only keeps the thumb from the
/// track's ends.
class const _ScrollbarGutter({
  required final ScrollController controller,
  required final Widget child,
}) extends StatelessWidget {
  static const _width = 12.0;
  static const _edge = 4.0;

  @override
  Widget build(BuildContext context) => AppScrollbar(
    controller: controller,
    padding: const EdgeInsets.fromLTRB(0, 12, _edge, 12),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: _width),
      child: child,
    ),
  );
}
