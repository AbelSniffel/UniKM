/// Add Games page - add single or batch games
/// Matches the original Python AddGamesPage
library;

import 'package:material_ui/material_ui.dart';

import '../widgets/app_tab_bar.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/platform_patterns.dart';
import '../../core/utils/batch_parser.dart';
import '../../core/utils/duplicate_key_checker.dart';
import '../../core/utils/steam_tag_utils.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_providers.dart';
import '../widgets/notification_system.dart';
import '../widgets/background_pattern.dart';
import '../widgets/tinted_card.dart';
import '../widgets/tinted_tiles.dart';
import '../widgets/platform_menu_button.dart';
import '../widgets/batch_games_editor.dart';
import '../widgets/deadline_chip.dart';
import '../widgets/game_editor_layout.dart';
import '../widgets/cover_image_card.dart';
import '../widgets/game_options_row.dart';
import '../../core/services/steam_service.dart';
import '../dialogs/steam_lookup_dialog.dart';
import '../../core/utils/steam_page.dart';
import '../widgets/dialog_helpers.dart';
import '../../models/game.dart';
import '../controllers/game_editor_fields.dart';
import '../widgets/app_progress_indicator.dart';
import '../../core/constants/app_constants.dart';

/// Action to take when a duplicate key is found
enum DuplicateAction() {
  addAnyway,
  skip,
}

/// Shared duplicate-key warning with a compact, scrollable list.
Future<DuplicateAction?> showDuplicateKeyDialog(
  BuildContext context,
  AppThemeData theme,
  List<MapEntry<String, Game>> duplicates,
) => showAppDialog<DuplicateAction>(
  context: context,
  builder: (ctx) => ThemedAlertDialog(
    maxWidth: kCompactDialogWidth,
    title: DialogHeader(
      icon: Icons.warning_amber_rounded,
      iconColor: theme.error,
      iconSize: 28,
      title: 'Duplicate Keys Found',
    ),
    contentSpacing: 16,
    contentChildren: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          TintedHeading(
            title: duplicates.length == 1 ? 'Existing Key' : 'Existing Keys',
            trailing: '${duplicates.length}',
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (MediaQuery.sizeOf(ctx).height * 0.45).clamp(100, 320),
            ),
            child: ListView.separated(
              key: const ValueKey('duplicate-keys-list'),
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: duplicates.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (_, index) {
                final MapEntry(key: key, value: game) = duplicates[index];
                return TintedCard(
                  color: theme.accent,
                  icon: Icons.key,
                  title: game.title,
                  details: Text(
                    key,
                    style: TintedCard.detailStyle(theme)
                        .copyWith(fontFamily: 'monospace'),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ],
    actions: [
      OutlinedButton(
        onPressed: () => Navigator.pop(ctx, DuplicateAction.addAnyway),
        child: const Text('Add Anyway'),
      ),
      ElevatedButton(
        onPressed: () => Navigator.pop(ctx, DuplicateAction.skip),
        child: const Text('Skip'),
      ),
    ],
  ),
);

/// Add games page
class const AddGamesPage({super.key}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<AddGamesPage> createState() => _AddGamesPageState();
}

class _AddGamesPageState extends ConsumerState<AddGamesPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  /// The Multiple Games paste box's example, new each time the tab opens.
  String _batchHint = BatchGamesEditor.exampleHint();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      animationDuration: kTabTransition,
      length: 2,
      vsync: this,
      initialIndex: ref.read(addGamesSelectedTabProvider),
    );
    _tabController.addListener(_handleTabChanged);
  }

  void _handleTabChanged() {
    if (_tabController.indexIsChanging) return;
    // Picked as Multiple Games is left, out of sight, for its next opening.
    if (_tabController.index != 1) {
      setState(() => _batchHint = BatchGamesEditor.exampleHint());
    }

    final selectedTab = ref.read(addGamesSelectedTabProvider);
    if (selectedTab != _tabController.index) {
      ref.read(addGamesSelectedTabProvider.notifier).set(_tabController.index);
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_handleTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          child: AppTabBar(
            controller: _tabController,
            tabs: const [AppTab('Single Game'), AppTab('Multiple Games')],
          ),
        ),
        Expanded(
          child: AppTabView(
            controller: _tabController,
            children: [
              _SingleEntryTab(),
              _BatchAddTab(hintText: _batchHint),
            ],
          ),
        ),
      ],
    );
  }
}

/// Single entry tab
/// Warns and returns true while a device sync is receiving.
bool _syncBlocksAdding(WidgetRef ref) {
  final busy = ref.read(deviceSyncServiceProvider).isReceiverSyncInFlight;
  if (busy) {
    NotificationManager.instance.warning(
      'Cannot add games while device sync is in progress',
    );
  }
  return busy;
}

class const _SingleEntryTab() extends ConsumerStatefulWidget {
  @override
  ConsumerState<_SingleEntryTab> createState() => _SingleEntryTabState();
}

class _SingleEntryTabState extends ConsumerState<_SingleEntryTab> {
  final _formKey = GlobalKey<FormState>();
  final _fields = GameEditorFields();
  final _coverCardKey = GlobalKey();

  String _platform = kAutoDetectPlatformValue;
  bool _hasDeadline = false;
  DateTime? _deadlineDate;
  bool _isDlc = false;
  bool _isUsed = false;
  Set<int> _selectedTagIds = {};
  bool _isSubmitting = false;

  // Steam fetch state (tags, image and reviews)
  List<Tag> _fetchedSteamTags = [];
  bool _isFetchingSteamData = false;

  SteamSearchResult? _steamPreview;
  DateTime? _singleSteamCacheAt;

  @override
  void initState() {
    super.initState();
    _loadDraftFromProvider();
  }

  @override
  void dispose() {
    _fields.dispose();
    super.dispose();
  }

  void _loadDraftFromProvider() {
    final draft = ref.read(addGamesSingleEntryDraftProvider);
    _fields.load(
      title: draft.title,
      gameKey: draft.gameKey,
      notes: draft.notes,
      coverImage: draft.coverImage,
    );
    _platform = draft.platform;
    _hasDeadline = draft.hasDeadline;
    _deadlineDate = draft.deadlineDate;
    _isDlc = draft.isDlc;
    _isUsed = draft.isUsed;
    _selectedTagIds = Set<int>.from(draft.selectedTagIds);
    _fetchedSteamTags = List<Tag>.from(draft.fetchedSteamTags);
    _steamPreview = draft.steamPreview;
    _singleSteamCacheAt = draft.singleSteamCacheAt;
  }

  void _saveDraft() {
    ref
        .read(addGamesSingleEntryDraftProvider.notifier)
        .set(
          AddGamesSingleEntryDraft(
            title: _fields.title.text,
            gameKey: _fields.gameKey.text,
            notes: _fields.notes.text,
            coverImage: _fields.coverImage.text,
            platform: _platform,
            hasDeadline: _hasDeadline,
            deadlineDate: _deadlineDate,
            isDlc: _isDlc,
            isUsed: _isUsed,
            selectedTagIds: Set<int>.from(_selectedTagIds),
            fetchedSteamTags: List<Tag>.from(_fetchedSteamTags),
            steamPreview: _steamPreview,
            singleSteamCacheAt: _singleSteamCacheAt,
          ),
        );
  }

  /// Applies a form change and keeps the session draft in step.
  void _update(VoidCallback change) {
    setState(change);
    _saveDraft();
  }

  bool get _usesAutoDetectPlatform => _platform == kAutoDetectPlatformValue;

  GamePlatform get _resolvedGamePlatform => _usesAutoDetectPlatform
      ? PlatformDetector.detectPlatform(_fields.gameKey.text)
      : GamePlatform.fromDisplayName(_platform);

  String get _resolvedPlatform => _resolvedGamePlatform.displayName;

  bool get _isSteamPlatform => _resolvedGamePlatform == GamePlatform.steam;

  String get _gameKeyPlatformTooltip {
    final prefix = _usesAutoDetectPlatform
        ? 'Detected platform'
        : 'Selected platform';
    return '$prefix: $_resolvedPlatform';
  }

  void _handleKeyChanged(String _) {
    if (_usesAutoDetectPlatform) setState(() {});
    _saveDraft();
  }

  Future<void> _submit() async {
    if (_syncBlocksAdding(ref)) return;
    if (!_formKey.currentState!.validate()) return;

    final gameKey = _fields.gameKey.text.trim();
    final resolvedPlatform = _resolvedPlatform;

    final database = ref.read(databaseProvider);
    final isSteam = resolvedPlatform == GamePlatform.steam.displayName;

    // Check for duplicate key
    final existingGame = DuplicateKeyChecker.findExistingByKey(
      gameKey,
      ref.read(allGamesProvider),
    );
    if (existingGame != null) {
      final action = await showDuplicateKeyDialog(context, context.appTheme, [
        MapEntry(existingGame.gameKey, existingGame),
      ]);
      if (action != DuplicateAction.addAnyway) return;
    }

    if (!mounted || !identical(ref.read(databaseProvider), database)) return;
    setState(() => _isSubmitting = true);

    try {
      final result = await ref
          .read(gamesProvider.notifier)
          .addGame(
            title: _fields.title.text.trim(),
            gameKey: gameKey,
            platform: resolvedPlatform,
            notes: _fields.notes.text.trim(),
            coverImage: _fields.coverImage.text.trim(),
            steamAppId: isSteam ? (_steamPreview?.appId ?? '') : '',
            developer: isSteam ? (_steamPreview?.developer ?? '') : '',
            reviewScore: isSteam ? (_steamPreview?.reviewScore ?? 0) : 0,
            reviewCount: isSteam ? (_steamPreview?.reviewCount ?? 0) : 0,
            hasDeadline: _hasDeadline,
            deadlineDate: _hasDeadline ? _deadlineDate : null,
            isDlc: _isDlc,
            isUsed: _isUsed,
            tagIds: {
              ..._selectedTagIds,
              if (isSteam) ..._fetchedSteamTags.map((tag) => tag.id),
            }.toList(),
          );

      if (!mounted || !identical(ref.read(databaseProvider), database)) return;
      if (result != null) {
        NotificationManager.instance.success('Game added: ${result.title}');
        _clearForm();
      } else {
        NotificationManager.instance.error(
          ref.read(gamesProvider).editError ?? 'Failed to add the game',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _clearForm() {
    _fields.clear();
    setState(() {
      _platform = kAutoDetectPlatformValue;
      _hasDeadline = false;
      _deadlineDate = null;
      _isDlc = false;
      _isUsed = false;
      _selectedTagIds = {};
      _fetchedSteamTags = [];
      _isFetchingSteamData = false;
      _steamPreview = null;
      _singleSteamCacheAt = null;
    });
    ref.read(addGamesSingleEntryDraftProvider.notifier).reset();
  }

  /// The cached Steam data's date for the title, unless it changed again
  /// while this was read; none for an empty title.
  Future<void> _loadSingleEntryCacheAt() async {
    final title = _fields.title.text.trim();
    final cachedAt = title.isEmpty ? null : await getCachedAtForTitle(title);
    if (!mounted || _fields.title.text.trim() != title) return;
    _update(() => _singleSteamCacheAt = cachedAt);
  }

  void _applySteamPreview({
    required SteamSearchResult result,
    required List<Tag> steamTags,
    String? coverImage,
    DateTime? cacheAt,
  }) => _update(() {
    _fetchedSteamTags = steamTags;
    _steamPreview = result;
    _isDlc = result.isDlc;
    if (coverImage != null) _fields.coverImage.text = coverImage;
    if (cacheAt != null) _singleSteamCacheAt = cacheAt;
  });

  /// Fetch full Steam data (tags, image, reviews) for the current title and prepare a preview
  Future<void> _fetchSteamData() async {
    final title = _fields.title.text.trim();
    if (title.isEmpty) {
      NotificationManager.instance.info('Enter a title to fetch Steam data');
      return;
    }

    if (!_isSteamPlatform) {
      NotificationManager.instance.info(
        'Steam data is only available when platform is set to Steam',
      );
      return;
    }

    setState(() => _isFetchingSteamData = true);
    try {
      final steamService = ref.read(steamServiceProvider);
      final db = ref.read(requireDatabaseProvider);

      final choice = await showSteamLookupDialog(context, title: title);
      if (!mounted || choice == null) return;

      final result = choice.result;
      final imagePath = await steamService.downloadImage(
        result.appId,
        title: title,
        imageUrl: result.imageUrl,
      );
      final created = await SteamTagUtils.ensureSteamTags(
        db: db,
        tagNames: result.tags,
      );

      await ref.read(tagsProvider.notifier).refresh();
      await persistEncryptedDbIfNeeded(ref);

      if (!mounted) return;
      _applySteamPreview(
        result: result,
        steamTags: created,
        coverImage: imagePath,
        cacheAt: choice.cachedAt,
      );

      NotificationManager.instance.success(
        choice.usedCache
            ? 'Loaded cached Steam data for "${result.name}"'
            : 'Fetched Steam data for "${result.name}"',
      );
    } catch (e) {
      NotificationManager.instance.error('Failed to fetch Steam data: $e');
    } finally {
      if (mounted) setState(() => _isFetchingSteamData = false);
    }
  }

  Future<void> _openSteamPage() => openSteamPage(
    appId: _steamPreview?.appId ?? '',
    title: _fields.title.text.trim(),
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final steam = _isSteamPlatform;
    final preview = _steamPreview;
    final developer = preview?.developer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            child: Form(
              key: _formKey,
              // Plain, without the editor's cover art and gradient behind it.
              child: GameEditorLayout(
                theme: theme,
                cover: CoverImageCard(
                  key: _coverCardKey,
                  isDlc: _isDlc,
                  isVrOnly: [
                    for (final tag in ref.watch(customTagsProvider))
                      if (_selectedTagIds.contains(tag.id)) tag,
                    if (steam) ..._fetchedSteamTags,
                  ].any((tag) => Game.isVrOnlyTag(tag.name)),
                  isUsed: _isUsed,
                  hasDeadline: _hasDeadline,
                  deadlineDate: _deadlineDate,
                  controller: _fields.coverImage,
                  onChanged: _saveDraft,
                  showPath: false,
                ),
                heading: 'Add Game',
                actions: [
                  if (steam) ...[
                    IconButton(
                      tooltip: 'Fetch Steam data',
                      onPressed: _isFetchingSteamData ? null : _fetchSteamData,
                      color: theme.accent,
                      icon: _isFetchingSteamData
                          ? const AppCircularProgressIndicator.icon()
                          : const Icon(Icons.cloud_download_outlined),
                    ),
                    IconButton(
                      tooltip: 'Steam Page',
                      onPressed: _openSteamPage,
                      color: theme.accent,
                      icon: const Icon(Icons.open_in_new),
                    ),
                  ],
                ],
                titleController: _fields.title,
                titleValidator: (value) => value == null || value.trim().isEmpty
                    ? 'Title is required'
                    : null,
                onTitleChanged: (_) {
                  _loadSingleEntryCacheAt();
                  _saveDraft();
                },
                keyField: GameKeyField(
                  controller: _fields.gameKey,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Key is required'
                      : null,
                  onChanged: _handleKeyChanged,
                  platform: PlatformMenuButton(
                    segment: true,
                    value: _platform,
                    detectedPlatform: _resolvedGamePlatform,
                    tooltip: '$_gameKeyPlatformTooltip. Choose platform',
                    onSelected: (value) => _update(() => _platform = value),
                  ),
                ),
                options: GameOptionsRow(
                  isDlc: _isDlc,
                  onDlcChanged: (value) => _update(() => _isDlc = value),
                  deadline: DeadlineChip(
                    hasDeadline: _hasDeadline,
                    date: _deadlineDate,
                    onEnabledChanged: (value) =>
                        _update(() => _hasDeadline = value),
                    onDateChanged: (value) =>
                        _update(() => _deadlineDate = value),
                  ),
                  isUsed: _isUsed,
                  onUsedChanged: (value) => _update(() => _isUsed = value),
                ),
                notesController: _fields.notes,
                onNotesChanged: _saveDraft,
                customTags: ref.watch(customTagsProvider),
                selectedTagIds: _selectedTagIds,
                onTagToggled: (tagId) => _update(() {
                  if (!_selectedTagIds.add(tagId)) {
                    _selectedTagIds.remove(tagId);
                  }
                }),
                steamTags: steam ? _fetchedSteamTags : const [],
                // What a Steam fetch found, before the game is saved.
                stats: [
                  if (steam) ...[
                    GameStat.reviews(
                      theme: theme,
                      score: preview?.reviewScore ?? 0,
                      count: preview?.reviewCount ?? 0,
                    ),
                    if (developer != null && developer.isNotEmpty)
                      GameStat(
                        theme: theme,
                        label: 'Developer',
                        value: developer,
                      ),
                    GameStat.steamAppId(
                      theme: theme,
                      appId: preview?.appId ?? '',
                    ),
                    GameStat.date(
                      theme: theme,
                      label: 'Cached',
                      date: _singleSteamCacheAt,
                      fallback: 'Not cached',
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        _ActionRibbon(
          key: const ValueKey('single-entry-footer'),
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: kElementHSpacing,
            runSpacing: kElementVSpacing,
            children: [
              TextButton(onPressed: _clearForm, child: const Text('Clear')),
              ElevatedButton.icon(
                onPressed: _isSubmitting ? null : _submit,
                icon: _isSubmitting
                    ? const AppCircularProgressIndicator(size: 18)
                    : const Icon(Icons.save),
                label: const Text('Save Game'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Batch add tab
class const _BatchAddTab({required final String hintText})
    extends ConsumerStatefulWidget {
  @override
  ConsumerState<_BatchAddTab> createState() => _BatchAddTabState();
}

class _BatchAddTabState extends ConsumerState<_BatchAddTab> {
  final _textController = BatchGamesEditingController();
  String _platform = kAutoDetectPlatformValue;
  bool _hasDeadline = false;
  DateTime? _deadlineDate;
  List<ParsedBatchEntry> _parsedGames = [];
  bool _isImporting = false;

  // Steam fetch state for batch entries
  Map<String, SteamSearchResult?> _steamResults = {};
  Map<String, String?> _steamErrors = {};
  bool _isFetchingSteam = false;

  @override
  void initState() {
    super.initState();
    _loadDraftFromProvider();
  }

  bool get _hasSteamGames =>
      _parsedGames.any((g) => g.platform == GamePlatform.steam.displayName);

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _loadDraftFromProvider() {
    final draft = ref.read(addGamesBatchDraftProvider);
    _textController.text = draft.text;
    _platform = draft.platform;
    _hasDeadline = draft.hasDeadline;
    _deadlineDate = draft.deadlineDate;
    _parsedGames = List<ParsedBatchEntry>.from(draft.parsedGames);
    _steamResults = Map<String, SteamSearchResult?>.from(draft.steamResults);
    _steamErrors = Map<String, String?>.from(draft.steamErrors);
  }

  void _saveDraft() {
    ref
        .read(addGamesBatchDraftProvider.notifier)
        .set(
          AddGamesBatchDraft(
            text: _textController.text,
            platform: _platform,
            hasDeadline: _hasDeadline,
            deadlineDate: _deadlineDate,
            parsedGames: List<ParsedBatchEntry>.from(_parsedGames),
            steamResults: Map<String, SteamSearchResult?>.from(_steamResults),
            steamErrors: Map<String, String?>.from(_steamErrors),
          ),
        );
  }

  /// Applies a change and keeps the session draft in step.
  void _update(VoidCallback change) {
    setState(change);
    _saveDraft();
  }

  void _clearBatchInput() {
    _textController.clear();
    _update(() {
      _parsedGames = [];
      _steamResults = {};
      _steamErrors = {};
      _hasDeadline = false;
      _deadlineDate = null;
    });
  }

  void _parseInput() {
    final parsed = parseBatchText(
      _textController.text,
      defaultPlatform: _platform == kAutoDetectPlatformValue
          ? GamePlatform.other.displayName
          : _platform,
    );
    // When a specific platform is selected, override auto-detected platforms
    final games = _platform == kAutoDetectPlatformValue
        ? parsed
        : parsed
              .map(
                (g) => ParsedBatchEntry(
                  title: g.title,
                  key: g.key,
                  platform: _platform,
                  deadline: g.deadline,
                ),
              )
              .toList();
    // Lines whose key, title and platform are unchanged keep their Steam
    // data; the rest lose it.
    final kept = {
      for (final game in games)
        if (_parsedGames.any(
          (old) =>
              old.key == game.key &&
              old.title == game.title &&
              old.platform == game.platform,
        ))
          game.key,
    };
    _update(() {
      _parsedGames = games;
      _steamResults.removeWhere((key, _) => !kept.contains(key));
      _steamErrors.removeWhere((key, _) => !kept.contains(key));
    });
  }

  /// Fetch Steam data for all Steam-platform games in the parsed list
  Future<void> _fetchSteamBatch() async {
    if (_isFetchingSteam) return;
    setState(() => _isFetchingSteam = true);
    try {
      final steamService = ref.read(steamServiceProvider);
      for (final game in List<ParsedBatchEntry>.from(_parsedGames)) {
        if (game.platform != GamePlatform.steam.displayName) continue;
        SteamSearchResult? result;
        String? error;
        try {
          result = await steamService.searchGame(game.title);
          if (result == null) error = 'No Steam data found for "${game.title}"';
        } catch (e) {
          error = e.toString();
        }
        if (!mounted) return;
        // Skip entries edited away while the search ran.
        if (!_parsedGames.any(
          (entry) =>
              entry.key == game.key &&
              entry.title == game.title &&
              entry.platform == GamePlatform.steam.displayName,
        )) {
          continue;
        }
        setState(() {
          if (error == null) {
            _steamResults[game.key] = result;
            _steamErrors.remove(game.key);
          } else if (_steamResults[game.key] == null) {
            // A failed retry keeps an earlier result.
            _steamResults[game.key] = null;
            _steamErrors[game.key] = error;
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isFetchingSteam = false);
        _saveDraft();
      }
    }
  }

  Future<void> _import() async {
    if (_syncBlocksAdding(ref)) return;
    if (_parsedGames.isEmpty) return;

    final duplicates = DuplicateKeyChecker.findDuplicatesByInputKeys(
      _parsedGames.map((g) => g.key),
      ref.read(allGamesProvider),
    );
    DuplicateAction? action;

    if (duplicates.isNotEmpty) {
      action = await showDuplicateKeyDialog(
        context,
        context.appTheme,
        duplicates.entries.toList(),
      );
      if (action == null) return; // User cancelled
    }

    setState(() => _isImporting = true);

    try {
      int imported = 0;
      final steamService = ref.read(steamServiceProvider);
      final db = ref.read(requireDatabaseProvider);

      // Skip duplicates if user chose to skip
      final toAdd = [
        for (final game in _parsedGames)
          if (action != DuplicateAction.skip ||
              !duplicates.containsKey(game.key))
            game,
      ];
      final skipped = _parsedGames.length - toAdd.length;
      SteamSearchResult? steamFor(ParsedBatchEntry game) =>
          game.platform == GamePlatform.steam.displayName
          ? _steamResults[game.key]
          : null;
      // Every Steam tag the batch uses, made once rather than per game.
      final steamTagIds = {
        for (final tag in await SteamTagUtils.ensureSteamTags(
          db: db,
          tagNames: [for (final game in toAdd) ...?steamFor(game)?.tags],
        ))
          tag.name.toLowerCase(): tag.id,
      };

      for (final game in toAdd) {
        // Fetched Steam data goes in with the game, in one write.
        final steam = steamFor(game);
        String? imagePath;
        if (steam != null) {
          try {
            imagePath = await steamService.downloadImage(
              steam.appId,
              title: game.title,
              imageUrl: steam.imageUrl,
            );
          } catch (_) {}
        }
        final result = await ref
            .read(gamesProvider.notifier)
            .addGame(
              title: game.title,
              gameKey: game.key,
              platform: game.platform,
              // A date written on the line overrides the shared deadline.
              hasDeadline: game.deadline != null || _hasDeadline,
              deadlineDate:
                  game.deadline ?? (_hasDeadline ? _deadlineDate : null),
              coverImage: imagePath ?? '',
              steamAppId: steam?.appId ?? '',
              developer: steam?.developer ?? '',
              reviewScore: steam?.reviewScore ?? 0,
              reviewCount: steam?.reviewCount ?? 0,
              isDlc: steam?.isDlc ?? false,
              tagIds: [
                for (final name in steam?.tags ?? const <String>[])
                  ?steamTagIds[name.trim().toLowerCase()],
              ],
              persist: false,
            );
        if (result != null) imported++;
      }

      if (_steamResults.isNotEmpty) {
        await ref.read(tagsProvider.notifier).refresh();
      }

      final failed = toAdd.length - imported;
      if (failed > 0) {
        // The pasted lines stay, so the failed ones can be saved again.
        NotificationManager.instance.error(
          ref.read(gamesProvider).editError ?? 'Failed to add $failed games',
          title: 'Imported $imported of ${toAdd.length} games',
        );
        return;
      }
      NotificationManager.instance.success(
        'Imported $imported games${skipped > 0 ? ' ($skipped skipped)' : ''}',
      );
      _clearBatchInput();
    } finally {
      // One encrypted save for the whole batch, even after a failure.
      try {
        if (mounted) await persistEncryptedDbIfNeeded(ref);
      } finally {
        if (mounted) setState(() => _isImporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final loaded = _steamResults.values.where((result) => result != null);
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            // As Single Game: a heading, the paste box, then its options.
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The heading and its buttons, then the paste box.
                  BannerHeadingRow(
                    heading: 'Paste Games',
                    actions: [
                      if (_parsedGames.isNotEmpty && _hasSteamGames)
                        IconButton(
                          tooltip: 'Fetch Steam data',
                          onPressed: _isFetchingSteam ? null : _fetchSteamBatch,
                          color: theme.accent,
                          icon: _isFetchingSteam
                              ? const AppCircularProgressIndicator(size: 18)
                              : const Icon(Icons.cloud_download_outlined),
                        ),
                      PlatformMenuButton(
                        value: _platform,
                        tooltip: _platform == kAutoDetectPlatformValue
                            ? 'Platform Override: Disabled'
                            : 'Platform Override: $_platform',
                        onSelected: (value) {
                          setState(() => _platform = value);
                          _parseInput();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  BatchGamesEditor(
                    controller: _textController,
                    hintText: widget.hintText,
                    platformOverride: _platform == kAutoDetectPlatformValue
                        ? null
                        : GamePlatform.fromDisplayName(_platform),
                    onChanged: (_) => _parseInput(),
                  ),
                  const SizedBox(height: 12),
                  // Applied to every game pasted; compact, like Single
                  // Game's.
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: DeadlineChip(
                      hasDeadline: _hasDeadline,
                      date: _deadlineDate,
                      firstDate: DateTime.now(),
                      onEnabledChanged: (value) =>
                          _update(() => _hasDeadline = value),
                      onDateChanged: (value) =>
                          _update(() => _deadlineDate = value),
                    ),
                  ),
                  if (_steamResults.isNotEmpty || _steamErrors.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Tooltip(
                        message: _steamErrors.values.whereType<String>().join(
                          '\n',
                        ),
                        child: Text(
                          'Steam data: ${loaded.length} loaded'
                          '${_steamErrors.isEmpty ? "" : ", ${_steamErrors.length} failed"}',
                          style: TextStyle(
                            color: theme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        // Pinned Import buttons at bottom
        _ActionRibbon(
          key: const ValueKey('batch-footer'),
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: kElementHSpacing,
            runSpacing: kElementVSpacing,
            children: [
              if (_parsedGames.isNotEmpty)
                TextButton(
                  onPressed: _clearBatchInput,
                  child: const Text('Clear'),
                ),
              ElevatedButton.icon(
                onPressed: _parsedGames.isEmpty || _isImporting
                    ? null
                    : _import,
                icon: _isImporting
                    ? const AppCircularProgressIndicator(size: 18)
                    : const Icon(Icons.save),
                label: Text('Save ${_parsedGames.length} Games'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A pinned action bar styled like the settings section list: the
/// navigation panel's color and pattern, a little stronger than the page's,
/// with a top border.
class const _ActionRibbon({super.key, required final Widget child})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.border)),
      ),
      child: PanelPatternSurface(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: child,
        ),
      ),
    );
  }
}
