import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';

/// A theme's gradient, from its background through its accent to its
/// secondary color, at any preview-card size. The background pattern stays
/// on the pattern cards, so the theme cards show only their colors.
class const ThemePreviewBackground({
  super.key,
  required final AppThemeData theme,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [theme.background, theme.accent, theme.secondary],
        stops: const [0.0, 0.5, 1.0],
      ),
    ),
  );
}
