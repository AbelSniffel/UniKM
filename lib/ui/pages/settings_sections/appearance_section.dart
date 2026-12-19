/// Appearance settings: themes and the background pattern.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../widgets/animated_popover.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/services/platform_file_actions.dart';
import '../../../core/settings/settings_model.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../widgets/custom_theme_actions.dart';
import '../../widgets/preview_card.dart';
import '../../widgets/background_pattern.dart';
import '../../widgets/horizontal_fold.dart';
import '../../widgets/notification_system.dart';
import '../../widgets/search_highlight.dart';
import '../../widgets/section_groupbox.dart';
import '../../widgets/settings_header_actions.dart';
import '../../widgets/theme_preview_card.dart';
import '../../widgets/theme_picker_actions.dart';
import '../../widgets/tab_height_transition.dart';
import '../../widgets/app_tab_bar.dart';
import 'settings_common.dart';
import 'settings_control_cards.dart';
import 'settings_theme_editor.dart';

/// Appearance settings section
class const AppearanceSection({
  super.key,
  final String searchQuery = '',
  final bool attachesToAbove = false,
}) extends ConsumerWidget {
  static const SettingTextSpec backgroundPatternSpec = SettingTextSpec(
    label: 'Background pattern',
    description: 'Decorates the navigation panel, other panels and pages',
  );
  static const SettingTextSpec patternStrengthSpec = SettingTextSpec(
    label: 'Pattern strength',
  );
  static const SettingTextSpec patternAngleSpec = SettingTextSpec(
    label: 'Pattern angle',
  );
  static const SettingTextSpec lineShapeSpec = SettingTextSpec(
    label: 'Line shape',
  );
  static const SettingTextSpec seasonalPatternSpec = SettingTextSpec(
    label: 'Automatic Seasonal Backgrounds',
    description: 'Halloween and Christmas',
    icon: Icons.celebration_outlined,
  );
  static const SettingsSearchGroup themeSearchGroup = SettingsSearchGroup(
    title: 'Theme',
    extraTexts: [
      'Built-in themes',
      'Default themes',
      'Custom themes',
      'All themes',
      'Create Theme',
      'Edit Theme',
      'Edit current theme',
      'Modify current custom theme',
      'Import Theme',
      'Export Theme',
      'Remove Theme',
      'Delete Theme',
      'Delete current theme',
    ],
  );

  static SettingsSearchGroup get backgroundPatternSearchGroup =>
      SettingsSearchGroup(
        title: 'Background Pattern',
        settings: [
          backgroundPatternSpec,
          patternStrengthSpec,
          seasonalPatternSpec,
          patternAngleSpec,
          lineShapeSpec,
        ],
        extraTexts: [
          for (final style in NavPanelOverlayStyle.values) style.displayName,
          'Overlay',
          'Background',
          'Settings section list',
          'Selection ribbon',
          'Direction',
          'Rotation',
          'Waves',
          'Zigzag',
        ],
      );

  static List<SettingsSearchGroup> get searchGroups => [
    themeSearchGroup,
    backgroundPatternSearchGroup,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(themeProvider);
    final builtInThemes = AppThemeData.builtInThemes;
    final builtInIds = ref.watch(builtInThemeIdsProvider);
    final customThemes = ref.watch(customThemesProvider);
    final isSearching = searchQuery.trim().isNotEmpty;
    final selectedTab = ref.watch(appearanceThemeTabProvider);
    List<AppThemeData> themesForTab(int tab) =>
        tab == 0 ? builtInThemes : customThemes;
    // A name search can reveal a theme in the other collection without
    // replacing the user's remembered tab.
    final otherTab = 1 - selectedTab;
    bool named(AppThemeData t) => settingsSearchMatches(searchQuery, t.name);
    final visibleTab =
        isSearching &&
            !themesForTab(selectedTab).any(named) &&
            themesForTab(otherTab).any(named)
        ? otherTab
        : selectedTab;
    final visibleThemes = themesForTab(visibleTab);
    // Edit and Delete act on the active custom theme, on the Custom tab only.
    final canManageCurrent =
        visibleTab == 1 && !builtInIds.contains(current.id);

    // Check which sections match search
    bool themeNameMatches() =>
        builtInThemes.any(named) || customThemes.any(named);
    final showThemeSection =
        shouldShowSettingsGroup(searchQuery, themeSearchGroup) ||
        themeNameMatches();
    final showPatternSection = shouldShowSettingsGroup(
      searchQuery,
      backgroundPatternSearchGroup,
    );
    if (isSearching && !showThemeSection && !showPatternSection) {
      return const SizedBox.shrink();
    }

    return SettingsSectionGroups(
      attachesToAbove: attachesToAbove,
      entries: [
        buildSearchableSectionEntry(
          visible: showThemeSection,
          group: themeSearchGroup,
          titleIcon: Icons.color_lens,
          searchQuery: searchQuery,
          extraMatch: themeNameMatches,
          // The section's own title names it.
          showTitle: false,
          childBuilder: () => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppTabBar(
                tabs: const [AppTab('Default'), AppTab('Custom')],
                selectedIndex: visibleTab,
                onChanged: (index) => ref
                    .read(appearanceThemeTabProvider.notifier)
                    .setIndex(index),
              ),
              const SizedBox(height: 10),
              // Only the panel animates its height, so the actions below
              // move with the groupbox instead of jumping to their place.
              // Only a Default/Custom switch animates it; a resizing window
              // reflows the cards at once, as the other card panels do.
              TabHeightTransition(
                key: const ValueKey('appearance-theme-size'),
                tab: visibleTab,
                child: AppTabTransition(
                  index: visibleTab,
                  child: visibleThemes.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Center(
                            child: Text(
                              'No custom themes yet.\nCreate one from your current colors.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: context.appTheme.textSecondary,
                              ),
                            ),
                          ),
                        )
                      : PreviewCardWrap(
                          fillWhenAlone: true,
                          children: [
                            for (final themeData in visibleThemes)
                              ThemePreviewCard(
                                key: ValueKey(themeData.id),
                                data: themeData,
                                selected: current.id == themeData.id,
                                onDoubleTap: builtInIds.contains(themeData.id)
                                    ? null
                                    : () => ThemeEditorDialog.show(
                                        context,
                                        ref,
                                        existing: themeData,
                                      ),
                                onTap: () => ref
                                    .read(themeProvider.notifier)
                                    .setTheme(themeData),
                              ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 10),
              ThemePickerActions(
                onCreate: () => ThemeEditorDialog.show(context, ref),
                onEdit: canManageCurrent
                    ? () => ThemeEditorDialog.show(
                        context,
                        ref,
                        existing: current,
                      )
                    : null,
                onDelete: canManageCurrent
                    ? () => deleteCustomThemeWithConfirmation(
                        context,
                        ref,
                        current.id,
                        current.name,
                      )
                    : null,
              ),
            ],
          ),
        ),
        SectionGroupEntry(
          visible: showPatternSection,
          builder: (position, isAlternate) => _BackgroundPatternSection(
            searchQuery: searchQuery,
            groupPosition: position,
            isAlternate: isAlternate,
          ),
        ),
      ],
    );
  }
}

Future<void> _importThemes(BuildContext context, WidgetRef ref) async {
  try {
    final result = await FilePicker.pickFile(dialogTitle: 'Import Theme');

    final selectedPath = result?.path;
    if (selectedPath == null || selectedPath.isEmpty) return;
    if (!selectedPath.toLowerCase().endsWith('.json')) {
      NotificationManager.instance.error(
        'Unsupported file type. Please select a .json theme file.',
      );
      return;
    }

    final content = await File(selectedPath).readAsString();
    final importResult = await ref
        .read(themeProvider.notifier)
        .importThemesFromJsonString(content);

    if (importResult.importedCount == 0) {
      NotificationManager.instance.warning('No themes were imported from file');
      return;
    }

    final invalid = importResult.invalidCount;
    NotificationManager.instance.success(
      'Imported ${importResult.importedCount} theme(s)'
      '${invalid > 0 ? ' • $invalid invalid' : ''}',
    );
  } on FormatException catch (e) {
    NotificationManager.instance.error('Import failed: ${e.message}');
  } catch (e) {
    NotificationManager.instance.error('Import failed: $e');
  }
}

Future<void> _exportTheme(
  BuildContext context,
  WidgetRef ref,
  AppThemeData selectedTheme,
) async {
  try {
    final defaultName =
        '${selectedTheme.name.toLowerCase().replaceAll(' ', '_')}_theme.json';
    final target = await PlatformFileActions.prepareExportTarget(
      dialogTitle: 'Export Theme',
      fileName: defaultName,
      allowedExtensions: const ['json'],
    );

    if (target == null) return;

    final content = ref
        .read(themeProvider.notifier)
        .exportThemesToJson(themes: [selectedTheme]);
    await target.file.writeAsString(content);

    if (!await PlatformFileActions.completeExport(
      target,
      subject: 'UniKM theme export',
    )) {
      return;
    }

    NotificationManager.instance.success(
      'Theme "${selectedTheme.name}" exported to ${p.basename(target.file.path)}',
    );
  } catch (e) {
    NotificationManager.instance.error('Export failed: $e');
  }
}

/// Import/export actions shared by the Appearance and search-result headers.
class const ThemeHeaderActions({super.key}) extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeProvider);
    return SettingsHeaderActionRow(
      children: [
        SettingsHeaderAction(
          icon: Icons.download,
          tooltip: 'Import Theme',
          onTap: () => _importThemes(context, ref),
        ),
        SettingsHeaderAction(
          icon: Icons.upload,
          tooltip: 'Export Theme',
          onTap: theme.id.isEmpty
              ? null
              : () => _exportTheme(context, ref, theme),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Background pattern selector
// ---------------------------------------------------------------------------

class const _BackgroundPatternSection({
  required final String searchQuery,
  final SectionGroupPosition groupPosition = SectionGroupPosition.only,
  final bool isAlternate = false,
}) extends ConsumerStatefulWidget {
  @override
  ConsumerState<_BackgroundPatternSection> createState() =>
      _BackgroundPatternSectionState();
}

class _BackgroundPatternSectionState
    extends ConsumerState<_BackgroundPatternSection> {
  /// The styles an open popover changes; the other cards dim until it closes.
  Set<NavPanelOverlayStyle> _highlighted = const {};

  ValueChanged<bool> _highlightWhileOpen(
    Iterable<NavPanelOverlayStyle> styles,
  ) =>
      (open) => setState(() => _highlighted = open ? styles.toSet() : const {});

  /// The Line shape steps' names, from straight to zigzag.
  static const _lineShapes = ['Straight', 'Gentle', 'Wavy', 'Sharp', 'Zigzag'];

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final currentTheme = ref.watch(themeProvider);
    final saved = ref.watch(savedBackgroundPatternProvider);
    final seasonal = ref.watch(seasonalPatternProvider);
    // While a season's pattern stands in for the chosen one, it shows as
    // chosen and the rest can't be picked until seasonal patterns are off.
    final season = ref.watch(activeSeasonalPatternProvider);
    final showSeasonal = ref.watch(showSeasonalPatternsProvider);
    final strength = ref.watch(patternStrengthProvider);
    final angle = ref.watch(patternAngleProvider);
    final wave = ref.watch(patternWaveProvider);
    final shape = _lineShapes[(wave * 4).round()];
    final settingsNotifier = ref.read(settingsProvider.notifier);
    const seasonalSpec = AppearanceSection.seasonalPatternSpec;
    final percent = '${(strength * 100).round()}%';

    return SectionGroupBox(
      title: AppearanceSection.backgroundPatternSearchGroup.title,
      titleIcon: Icons.layers_outlined,
      headerCrossAxisAlignment: CrossAxisAlignment.center,
      searchQuery: widget.searchQuery,
      groupPosition: widget.groupPosition,
      alternateBackground: widget.isAlternate,
      // The icon buttons' own padding spaces them, so narrow headers fit.
      // Strength always shows; angle and line shape unfold only while the
      // chosen pattern uses them.
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SliderPopoverButton(
            title: AppearanceSection.patternStrengthSpec.label,
            value: percent,
            icon: CustomPaint(
              size: const Size.square(26),
              painter: _StrengthDropPainter(strength, theme.accent),
            ),
            // In quarter steps.
            slider: Slider(
              value: strength,
              min: kMinPatternStrength,
              max: kMaxPatternStrength,
              divisions: 4,
              label: percent,
              onChanged: (value) => settingsNotifier.set(
                SettingsKeys.patternStrength,
                (value * 4).round() / 4,
              ),
            ),
          ),
          // Unfolds while the chosen pattern uses it, folds away otherwise.
          HorizontalFold(
            key: const ValueKey('pattern-angle-button'),
            child: !saved.usesAngle
                ? null
                : SliderPopoverButton(
                    title: AppearanceSection.patternAngleSpec.label,
                    value: '$angle°',
                    // Points across the stripes.
                    icon: Transform.rotate(
                      angle: angle * math.pi / 180,
                      child: Icon(
                        Icons.arrow_forward_rounded,
                        color: theme.accent,
                        size: 26,
                      ),
                    ),
                    onOpenChanged: _highlightWhileOpen(
                      NavPanelOverlayStyle.values.where(
                        (style) => style.usesAngle,
                      ),
                    ),
                    action: TextButton(
                      onPressed: angle == DefaultSettings.patternAngle
                          ? null
                          : () => settingsNotifier.set(
                              SettingsKeys.patternAngle,
                              DefaultSettings.patternAngle,
                            ),
                      child: const Text('Default'),
                    ),
                    // In 15° steps.
                    slider: Slider(
                      value: angle.toDouble(),
                      max: kMaxPatternAngle.toDouble(),
                      divisions: kMaxPatternAngle ~/ 15,
                      label: '$angle°',
                      onChanged: (value) => settingsNotifier.set(
                        SettingsKeys.patternAngle,
                        value.round(),
                      ),
                    ),
                  ),
          ),
          // Unfolds while the chosen pattern uses it, folds away otherwise.
          HorizontalFold(
            key: const ValueKey('pattern-shape-button'),
            child: !saved.usesWave
                ? null
                : SliderPopoverButton(
                    title: AppearanceSection.lineShapeSpec.label,
                    value: shape,
                    icon: Icon(
                      wave == 0
                          ? Icons.horizontal_rule_rounded
                          : wave < 0.75
                          ? Icons.waves_rounded
                          : Icons.show_chart_rounded,
                      color: theme.accent,
                      size: 26,
                    ),
                    onOpenChanged: _highlightWhileOpen(
                      NavPanelOverlayStyle.values.where(
                        (style) => style.usesWave,
                      ),
                    ),
                    slider: Slider(
                      value: wave,
                      divisions: 4,
                      label: shape,
                      onChanged: (value) => settingsNotifier.set(
                        SettingsKeys.patternWave,
                        (value * 4).round() / 4,
                      ),
                    ),
                  ),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          PreviewCardWrap(
            children: [
              for (final style in NavPanelOverlayStyle.values)
                // Seasonal ones only once Dev Tools lists them, while still
                // chosen from before, or while their season shows.
                if (showSeasonal ||
                    style == saved ||
                    style == season ||
                    !kSeasonalPatterns.contains(style))
                  // While a popover highlights some styles, or a season's
                  // pattern stands in, the rest fade back.
                  AnimatedOpacity(
                    key: ValueKey(style),
                    opacity:
                        (season == null || season == style) &&
                            (_highlighted.isEmpty ||
                                _highlighted.contains(style))
                        ? 1
                        : 0.35,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                    child: PreviewCard(
                      name: style == season
                          ? '${style.displayName} (seasonal)'
                          : style.displayName,
                      isSelected: (season ?? saved) == style,
                      onTap: season != null
                          ? null
                          : () => settingsNotifier.set(
                              SettingsKeys.navPanelOverlayStyle,
                              style,
                            ),
                      backgroundBuilder: (context, _) => ColoredBox(
                        color: currentTheme.navBackground,
                        child: CustomPaint(
                          painter: BackgroundPatternPainter(
                            theme: currentTheme,
                            style: style,
                            angle: angle,
                            wave: wave,
                            strength: strength,
                            preview: true,
                          ),
                        ),
                      ),
                    ),
                  ),
            ],
          ),
          SettingsToggleCard(
            label: seasonalSpec.label,
            // Names the pattern standing in for the chosen one.
            description: season != null
                ? 'Showing ${season.displayName} this month'
                : seasonalSpec.description,
            icon: seasonalSpec.icon,
            value: seasonal,
            onChanged: settingsNotifier.setter(SettingsKeys.seasonalPattern),
          ),
        ],
      ),
    );
  }
}

/// The strength button's water drop: filled from the bottom up to 100%,
/// with a sparkle beside it beyond that.
class const _StrengthDropPainter(final double strength, final Color color)
    extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    // Material's water drop outline, from y 2 to 22 in its 24 px box.
    final drop = Path()
      ..moveTo(12, 2)
      ..cubicTo(6.67, 6.55, 4, 10.48, 4, 13.8)
      ..cubicTo(4, 18.78, 7.8, 22, 12, 22)
      ..cubicTo(16.2, 22, 20, 18.78, 20, 13.8)
      ..cubicTo(20, 10.48, 17.33, 6.55, 12, 2)
      ..close();
    final paint = Paint()..color = color;
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(0, 22 - 20 * strength.clamp(0.0, 1.0), 24, 24),
    );
    canvas.drawPath(drop, paint);
    canvas.restore();
    canvas.drawPath(
      drop,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
    if (strength > 1) {
      canvas.drawPath(
        Path()..addPolygon(const [
          Offset(20.5, 0),
          Offset(21.5, 2.5),
          Offset(24, 3.5),
          Offset(21.5, 4.5),
          Offset(20.5, 7),
          Offset(19.5, 4.5),
          Offset(17, 3.5),
          Offset(19.5, 2.5),
        ], true),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_StrengthDropPainter oldDelegate) =>
      oldDelegate.strength != strength || oldDelegate.color != color;
}
