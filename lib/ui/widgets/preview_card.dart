library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import 'settings_card_indicator.dart';
import 'settings_card_layout.dart';

/// Uses settings-card row sizing with equal widths, retaining state when
/// resizing changes the number of columns. Card content is built outside the
/// layout callback; only inexpensive sizing wrappers change on resize.
class const PreviewCardWrap({
  super.key,
  required final List<Widget> children,
  final double spacing = 8,
  final double runSpacing = 8,

  /// A lone card takes the whole row, rather than the capped width it would
  /// share with others, so a collection of one leaves no empty space.
  final bool fillWhenAlone = false,
}) extends StatelessWidget {
  this : assert(spacing >= 0), assert(runSpacing >= 0);

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        final width = !availableWidth.isFinite
            ? kInteractionCardMaxWidth
            : fillWhenAlone && children.length == 1
            ? availableWidth
            : settingsCardWidth(
                availableWidth: availableWidth,
                cardCount: children.length,
                spacing: spacing,
              );
        final cards = [
          for (final child in children)
            SizedBox(
              key: child.key,
              width: width,
              child: RepaintBoundary(child: child),
            ),
        ];
        // Keep a flat child list rather than reparenting cards into new Rows:
        // Ink state and running preview animations survive column changes.
        return Wrap(spacing: spacing, runSpacing: runSpacing, children: cards);
      },
    );
  }
}

/// The compact preview surface shared by the theme menu and Settings cards.
class const PreviewCard({
  super.key,
  required final String name,
  required final bool isSelected,
  required final Widget Function(BuildContext context, double backgroundRadius)
  backgroundBuilder,
  final VoidCallback? onTap,
  final VoidCallback? onDoubleTap,

  /// A large icon in the bottom-right corner, which lights up to show the
  /// card is selected, in place of the corner dot: it turns
  /// [selectedIconColor] and glows in the same colour.
  final IconData? icon,

  /// Null lets a menu grid provide the height.
  final double? height = defaultHeight,
  final Color? backgroundIconColor,

  /// The [icon]'s colour while the card is selected; the accent by default.
  final Color? selectedIconColor,

  /// Interactive preview content above the card ink (for example a switch).
  final Widget? foreground,
  final Key? tapKey,
}) extends StatefulWidget {
  /// A card's height in Settings.
  static const double defaultHeight = 68;

  /// How strongly a selected card's [icon] glows.
  static const double iconGlow = 0.45;

  @override
  State<PreviewCard> createState() => _PreviewCardState();
}

class _PreviewCardState extends State<PreviewCard> {
  Timer? _minimumTimer;
  Timer? _timeoutTimer;
  TapUpDetails? _lastTap;
  bool _doubleTapReady = false;
  bool _tapUpReceived = false;
  bool _doubleTapPending = false;

  void _resetTapHistory() {
    _minimumTimer?.cancel();
    _timeoutTimer?.cancel();
    _lastTap = null;
    _doubleTapReady = false;
  }

  void _onTapUp(TapUpDetails details) {
    _tapUpReceived = true;
    final previous = _lastTap;
    _doubleTapPending =
        _doubleTapReady &&
        previous != null &&
        previous.kind == details.kind &&
        (previous.globalPosition - details.globalPosition).distance <=
            kDoubleTapSlop;
    _resetTapHistory();
    if (!_doubleTapPending) {
      _lastTap = details;
      _minimumTimer = Timer(kDoubleTapMinTime, () => _doubleTapReady = true);
      _timeoutTimer = Timer(kDoubleTapTimeout, _resetTapHistory);
    }
  }

  void _onTap() {
    // Keep InkWell's single-tap recognizer: selection and ink never wait for
    // a double-tap recognizer. Only two completed pointer taps can edit.
    final edit = _tapUpReceived && _doubleTapPending
        ? widget.onDoubleTap
        : null;
    if (!_tapUpReceived) _resetTapHistory(); // Keyboard activation is one tap.
    _tapUpReceived = false;
    _doubleTapPending = false;
    widget.onTap?.call();
    edit?.call();
  }

  @override
  void dispose() {
    _resetTapHistory();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme;
    final outerRadius = BorderRadius.circular(theme.cornerRadius);
    final selected = widget.isSelected;
    // The ring, dot and name chip share one selection motion. Each animates
    // only its own small subtree, and only while the selection changes, so
    // resizing or rebuilding a card never runs it.
    Widget onSelection(Widget Function(double t) builder) =>
        TweenAnimationBuilder<double>(
          tween: Tween(end: selected ? 1 : 0),
          duration: context.motion(kMediumAnimation),
          curve: Curves.easeOutCubic,
          builder: (_, t, _) => builder(t),
        );
    // On a preview the name and the selection dot sit in opposite corners.
    // The chip sits flush in the bottom-left corner, so the card's own clip
    // rounds that corner in line with the border and only its top-right
    // corner is its own.
    final scrim = theme.background.withValues(alpha: 0.6);
    // A selected icon's colour, and its glow's.
    final litIcon = widget.selectedIconColor ?? theme.accent;
    final label = onSelection(
      (t) => Container(
        key: const ValueKey('preview-card-label'),
        // The selection ring covers the chip's bottom edge, so a selected
        // chip adds room below its text; otherwise it is even.
        padding: EdgeInsets.fromLTRB(12, 3, 9, 3 + 3 * t),
        decoration: BoxDecoration(
          color: scrim,
          borderRadius: BorderRadius.only(topRight: outerRadius.topRight),
        ),
        child: ExcludeSemantics(
          child: Text(
            widget.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Color.lerp(theme.textPrimary, theme.accent, t),
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
    final selection = onSelection(
      (t) => t == 0 ? const SizedBox.shrink() : _SelectionRing(t: t),
    );
    final background = widget.backgroundBuilder(context, theme.cornerRadius);
    return Semantics(
      label: widget.name,
      button: widget.onTap != null,
      onTap: widget.onTap,
      selected: selected,
      child: SizedBox(
        width: 170,
        height: widget.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // A full-size background also covers the border's inner AA
            // edge. No saveLayer: every card would need its own offscreen
            // pass each frame, and the border already hides the clip's edge.
            // The icon and name chip share this clip and reach under the
            // border, so no background shows between them and the border at
            // any display scale.
            ClipRRect(
              borderRadius: outerRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  background,
                  if (widget.icon != null)
                    Positioned(
                      right: 2,
                      bottom: 0,
                      child: onSelection(
                        (t) => Icon(
                          widget.icon,
                          key: const ValueKey('preview-card-icon'),
                          size: widget.height == null ? 32 : 45,
                          color: Color.lerp(
                            widget.backgroundIconColor ??
                                theme.surface.withValues(alpha: 0.25),
                            litIcon,
                            t,
                          ),
                          shadows: t == 0
                              ? null
                              : [
                                  Shadow(
                                    color: litIcon.withValues(
                                      alpha: PreviewCard.iconGlow * t,
                                    ),
                                    blurRadius: 10,
                                  ),
                                ],
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 27,
                    bottom: 0,
                    child: Align(alignment: Alignment.bottomLeft, child: label),
                  ),
                ],
              ),
            ),
            ClipRRect(
              borderRadius: outerRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // The live clip above controls every splash, including one
                  // already running when a selected theme changes the corners.
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: widget.tapKey,
                      excludeFromSemantics: true,
                      onTap: widget.onTap == null ? null : _onTap,
                      onTapUp: widget.onDoubleTap == null ? null : _onTapUp,
                      onTapCancel: widget.onDoubleTap == null
                          ? null
                          : _resetTapHistory,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  ?widget.foreground,
                ],
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: outerRadius,
                    // A hairline: the thinnest edge the display can draw.
                    border: Border.all(color: theme.border, width: 0),
                  ),
                ),
              ),
            ),
            // The settings cards' mini dot, inset from the corner, pops in
            // on the selected card, unless its icon lights up instead. Its
            // outline matches the ring's inner gap.
            if (widget.icon == null)
              Positioned(
                top: 0,
                right: 0,
                child: IgnorePointer(
                  child: onSelection(
                    (t) => t == 0
                        ? const SizedBox.shrink()
                        : Opacity(
                            opacity: t,
                            child: Transform.scale(
                              scale: 0.4 + 0.6 * t,
                              child: SettingsCardMiniDot(
                                key: const ValueKey('preview-selection-check'),
                                value: true,
                                enabled: true,
                                outlineColor: theme.surface,
                                glow: false,
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            Positioned.fill(child: IgnorePointer(child: selection)),
          ],
        ),
      ),
    );
  }
}

/// The selected look: an accent ring over the card's edge, with the preview
/// keeping its own colours behind a thin gap in the panel colour.
class const _SelectionRing({required final double t}) extends StatelessWidget {
  static const double width = 2;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('preview-selection-overlay'),
    decoration: BoxDecoration(
      border: Border.all(
        color: context.appTheme.accent.withValues(alpha: t),
        width: width,
      ),
      borderRadius: BorderRadius.circular(context.appTheme.cornerRadius),
    ),
    child: Padding(
      padding: const EdgeInsets.all(width),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(
            color: context.appTheme.surface.withValues(alpha: t),
            width: width,
          ),
          borderRadius: BorderRadius.circular(
            math.max(0.0, context.appTheme.cornerRadius - width),
          ),
        ),
      ),
    ),
  );
}
