import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/color_utils.dart';
import 'preview_card.dart';
import 'theme_preview_background.dart';

/// One theme preview used at menu size or at the regular Settings card size.
class const ThemePreviewCard({
  super.key,
  required final AppThemeData data,
  required final bool selected,
  required final VoidCallback onTap,
  final VoidCallback? onDoubleTap,
  final double? height = PreviewCard.defaultHeight,
  final Key? tapKey,
}) extends StatelessWidget {
  /// How far the chosen card's icon stands out from the colours behind it,
  /// as a contrast ratio: clearly lit, without glaring.
  static const double iconContrast = 1.7;

  /// The chosen card's icon colour: [data]'s accent, lifted toward white
  /// just far enough to reach [iconContrast] against the gradient under the
  /// icon, or darkened instead where even white would not.
  static Color selectedIconColor(AppThemeData data) {
    // The icon sits in the bottom-right corner, where the gradient has
    // passed the accent on its way to the secondary color.
    final backdrop = Color.lerp(data.accent, data.secondary, 0.7)!;
    if (contrastRatio(data.accent, backdrop) >= iconContrast) {
      return data.accent;
    }
    for (final toward in [Colors.white, Colors.black]) {
      for (var step = 1; step <= 20; step++) {
        final tint = Color.lerp(data.accent, toward, step / 20)!;
        if (contrastRatio(tint, backdrop) >= iconContrast) return tint;
      }
    }
    return contrastColor(backdrop);
  }

  @override
  Widget build(BuildContext context) => PreviewCard(
    name: data.name,
    isSelected: selected,
    height: height,
    tapKey: tapKey,
    onTap: onTap,
    onDoubleTap: onDoubleTap,
    icon: data.icon,
    backgroundIconColor: data.surface.withValues(alpha: 0.25),
    selectedIconColor: selectedIconColor(data),
    backgroundBuilder: (_, _) => ThemePreviewBackground(theme: data),
  );
}
