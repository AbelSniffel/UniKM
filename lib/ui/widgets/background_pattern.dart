/// The background pattern: one decorative pattern laid out across the whole
/// window, so every panel (and page) showing it lines up with the others.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/settings/settings_model.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/app_providers.dart';

/// A part of a pattern that surfaces draw from tiles of its own: its
/// [origin] in the window, the [bounds] it draws in around that origin (a
/// band, when their height is finite), what one of its tiles depends on
/// besides the pattern ([scope], with [id] telling layers apart), and how
/// it paints an area around its origin.
///
/// A layer in a single color has it as its [tint] and paints in the ink it
/// is given: white in its tiles, which take the color as they are drawn, so
/// a theme change keeps them, or the color itself when painted directly.
/// A tile it draws nothing in has [_blank] as its scope, and is skipped.
typedef _Layer = ({
  Object id,
  Offset origin,
  Rect bounds,
  Object? Function(Rect tile) scope,
  Color? tint,
  void Function(Canvas canvas, Rect area, Color ink) paint,
});

/// A [_Layer]'s scope for a tile it draws nothing in.
const _blank = #blank;

/// A part of a pattern that moves or changes while it animates: its layer
/// in each of its [phases], which one shows a time in ([phase], in
/// milliseconds animated, 0 at rest), and how far it has moved by then
/// ([at], nothing at rest), never further than [span], which surfaces
/// record it beyond so it never runs out. Surfaces move and swap these
/// without repainting anything.
typedef _Motion = ({
  List<_Layer> phases,
  Offset span,
  Offset Function(int ms) at,
  int Function(int ms) phase,
});

/// Marks the window the panel pattern is laid out across: the app's content,
/// below the title bar, so edge decorations stay in view. It wraps the
/// content once; a surface outside it is a window of its own.
class const PanelPatternWindow({super.key, required final Widget child})
    extends StatelessWidget {
  static final _link = LayerLink();

  @override
  Widget build(BuildContext context) =>
      CompositedTransformTarget(link: _link, child: child);
}

/// A panel background (the navigation panel's color and pattern) that shows
/// its part of the window-wide pattern, so panels line up wherever they sit.
/// A [page] surface paints no color: it lies on the app background, which
/// the window's Scaffold already paints, and shows a much fainter pattern
/// while pages show it. A second fill there would cost a full-area layer
/// every frame.
class const PanelPatternSurface({
  super.key,
  final bool page = false,
  required final Widget child,
}) extends ConsumerWidget {
  /// How strongly every panel (the navigation panel, the library header and
  /// filter sidebar, the settings search bar and section list, and the Add
  /// Games action bars) shows the pattern, as a share of the pattern
  /// strength setting. Under it is the theme's navBackground, opaque.
  static const double panelStrength = 0.5;

  /// How much fainter the pattern is behind pages than on panels.
  static const double pageStrength = 0.4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeProvider);
    final patternStrength = ref.watch(patternStrengthProvider);
    final showOnPage = ref.watch(pagePatternProvider);
    return _PanelPatternSurface(
      color: page ? null : theme.navBackground,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
      recolorLater: ref.read(themeProvider.notifier).isPreviewMode,
      animate: !MediaQuery.disableAnimationsOf(context),
      pattern: BackgroundPatternPainter(
        theme: theme,
        style: ref.watch(backgroundPatternProvider),
        angle: ref.watch(patternAngleProvider),
        wave: ref.watch(patternWaveProvider),
        strength: !page
            ? patternStrength * panelStrength
            : showOnPage
            ? patternStrength * pageStrength
            : 0,
      ),
      child: child,
    );
  }
}

class const _PanelPatternSurface({
  required final Color? color,
  required final BackgroundPatternPainter pattern,
  required final double pixelRatio,
  required final bool recolorLater,
  required final bool animate,
  super.child,
}) extends SingleChildRenderObjectWidget {
  @override
  _RenderPanelPatternSurface createRenderObject(BuildContext context) =>
      _RenderPanelPatternSurface(
        color,
        pattern,
        pixelRatio,
        recolorLater,
        animate,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPanelPatternSurface renderObject,
  ) => renderObject
    ..recolorLater = recolorLater
    ..color = color
    ..pattern = pattern
    ..pixelRatio = pixelRatio
    ..animate = animate;
}

/// Records the pattern around the surface once, in window coordinates, and
/// lets the compositor pin it to the window: moving the surface never
/// repaints it, and hover repaints inside the panel reuse the recording.
/// The recording draws [_PatternTiles], so a surface that grows, as in a
/// window resize, only draws the tiles it newly reaches.
///
/// While [recolorLater] (a live theme preview), a change of the pattern's
/// colors alone keeps the recording until the colors have rested for
/// [_recolorDelay]: redrawing every tile on each step of a color drag halved
/// the frame rate on a weak GPU.
///
/// The pattern's motions (Christmas's falling snow and lights) are
/// recorded apart, each phase a layer of its own. While they [animate], a
/// timer moves each one, a whole physical pixel at a time, and swaps its
/// phases: a frame for each change, at most one every [_step], with nothing
/// repainted. A motion that repeats after its span, like a flurry, goes on
/// forever. The timer stops while the app is hidden and when no surface
/// shows any.
class _RenderPanelPatternSurface(
  var Color? _color,
  var BackgroundPatternPainter _pattern,
  var double _pixelRatio,
  var bool _recolorLater,
  var bool _animate,
) extends RenderProxyBox {
  /// Extra pattern recorded around the surface, so small moves reuse it.
  static const double _margin = 64;
  static final _surfaces = <_RenderPanelPatternSurface>{};
  static bool _watchingFrames = false;

  static const _step = Duration(milliseconds: 40);

  static Timer? _ticker;

  /// Time spent animating before [_since], while nothing animates.
  static var _carried = Duration.zero;
  static DateTime? _since;

  /// Milliseconds animated, as of the last tick.
  static var _elapsed = 0;

  static void _tick(Timer timer) {
    final shown = [
      for (final surface in _surfaces)
        if (surface._animating) surface,
    ];
    if (shown.isEmpty || !SchedulerBinding.instance.framesEnabled) {
      _stopAnimating();
      return;
    }
    _elapsed = (_carried + clock.now().difference(_since!)).inMilliseconds;
    var changed = false;
    for (final surface in shown) {
      changed |= surface._showAnimation();
    }
    if (changed) SchedulerBinding.instance.scheduleFrame();
  }

  static void _stopAnimating() {
    _ticker?.cancel();
    _ticker = null;
    if (_since case final since?) _carried += clock.now().difference(since);
    _since = null;
  }

  /// Surfaces showing pattern colors a preview has since changed.
  static final _stale = <_RenderPanelPatternSurface>{};
  static Timer? _recolorTimer;
  static const _recolorDelay = Duration(milliseconds: 150);

  static void _recolorStale() {
    _recolorTimer = null;
    for (final surface in [..._stale]) {
      surface._recordAgain();
    }
  }

  /// The window height Christmas's and Halloween's scenes are sized for.
  /// While the window is dragged to new heights, frame after frame, the
  /// scene keeps the size it had, standing on the moving bottom edge, and is
  /// drawn at its new size once the drag rests for [_sceneSettle]: redrawing
  /// the scene at every step of a drag made each frame several times slower
  /// on a weak GPU. A single change, like maximizing, resizes it at once.
  static double? _sceneHeight;
  static DateTime? _heightChangedAt;
  static Timer? _sceneTimer;
  static const _sceneSettle = Duration(milliseconds: 200);

  static double _sceneHeightFor(double height) {
    final current = _sceneHeight;
    if (current == null || current == height) return _sceneHeight = height;
    final now = clock.now();
    final last = _heightChangedAt;
    _heightChangedAt = now;
    if (last == null || now.difference(last) > _sceneSettle) {
      return _sceneHeight = height;
    }
    _sceneTimer?.cancel();
    _sceneTimer = Timer(_sceneSettle, () {
      _sceneTimer = null;
      _sceneHeight = null;
      for (final surface in _surfaces) {
        if (surface._recording != null) surface._recordAgain();
      }
    });
    return current;
  }

  /// Links nothing, for a surface outside any [PanelPatternWindow].
  static final _alone = LayerLink();

  final _clip = LayerHandle<ClipRectLayer>();
  final _follower = LayerHandle<FollowerLayer>();
  ui.Picture? _recording;
  List<Record> _tiles = const [];
  Rect? _recordedArea;
  Size? _recordedWindow;

  /// The pattern's motions the recorded area reaches, back to front.
  var _animated = const <_Animated>[];

  /// The [PanelPatternWindow] this surface sits in, found when it attaches.
  RenderLeaderLayer? _window;

  /// Whether this surface's motions are on screen and animate.
  bool get _animating =>
      _animate && _animated.any((motion) => motion.layer.layer!.attached);

  /// Moves and swaps the motions to [_elapsed], or to rest while they don't
  /// animate, in place; whether anything changed.
  bool _showAnimation() {
    var changed = false;
    for (final motion in _animated) {
      changed |= motion.show(_animate ? _elapsed : null, _pixelRatio);
    }
    return changed;
  }

  set animate(bool value) {
    if (value == _animate) return;
    _animate = value;
    markNeedsPaint();
  }

  set recolorLater(bool value) {
    if (value == _recolorLater) return;
    _recolorLater = value;
    if (!value && _stale.contains(this)) _recordAgain();
  }

  // Painted under the recording, whose tiles hold only the pattern; a page
  // surface has none.
  set color(Color? value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  set pattern(BackgroundPatternPainter value) {
    if (!value.shouldRepaint(_pattern)) return;
    final wasVisible = _pattern.isVisible;
    final recolor =
        _recolorLater && _recording != null && value.sameShapes(_pattern);
    _pattern = value;
    if (recolor) {
      _stale.add(this);
      _recolorTimer?.cancel();
      _recolorTimer = Timer(_recolorDelay, _recolorStale);
      return;
    }
    if (wasVisible != value.isVisible) markNeedsCompositingBitsUpdate();
    if (value.isVisible) return _recordAgain();
    _clearRecording();
    markNeedsPaint();
  }

  set pixelRatio(double value) {
    if (value == _pixelRatio) return;
    _pixelRatio = value;
    _clearRecording();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _pattern.isVisible;

  // An opaque panel, like the colored box it replaces.
  @override
  bool hitTestSelf(Offset position) => true;

  /// This surface's bounds in window coordinates. They are not finite while
  /// it has no place in the window, like a tab kept alive off screen, whose
  /// transform is zero.
  Rect get _area => _window == null
      ? Offset.zero & size
      : MatrixUtils.transformRect(getTransformTo(_window), Offset.zero & size);

  Size get _windowSize => _window?.size ?? size;

  bool _covers(Rect area) {
    final recorded = _recordedArea;
    return recorded != null &&
        _recordedWindow == _windowSize &&
        recorded.left <= area.left &&
        recorded.top <= area.top &&
        recorded.right >= area.right &&
        recorded.bottom >= area.bottom;
  }

  /// Records again when next painted. The tiles stay held until then, so
  /// the new recording keeps those it shares with this one, like a tinted
  /// layer's across a theme change.
  void _recordAgain() {
    _recordedArea = null;
    markNeedsPaint();
  }

  void _clearRecording() {
    if (_stale.remove(this) && _stale.isEmpty) {
      _recolorTimer?.cancel();
      _recolorTimer = null;
    }
    _PatternTiles.release(_tiles);
    _tiles = const [];
    _recording?.dispose();
    _recording = null;
    for (final motion in _animated) {
      motion.dispose();
    }
    _animated = const [];
    _recordedArea = null;
    _recordedWindow = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _window = null;
    for (var node = parent; node != null; node = node.parent) {
      if (node is RenderLeaderLayer && node.link == PanelPatternWindow._link) {
        _window = node;
        break;
      }
    }
    _surfaces.add(this);
    if (_watchingFrames) return;
    _watchingFrames = true;
    // A surface moved by an ancestor's layer is not repainted, so check
    // after every frame that its recording still covers it. This runs after
    // the frame's paint, so frames with no recorded pattern skip the check.
    // Motions that came on screen, or back with the app, animate. A
    // callback added during a frame first runs in the next one, so this
    // frame, perhaps the last for a while, gets its check now.
    final scheduler = SchedulerBinding.instance;
    scheduler
      ..addPersistentFrameCallback((_) {
        if (!_surfaces.any((surface) => surface._recording != null)) return;
        scheduler.addPostFrameCallback(_checkSurfaces);
      })
      ..addPostFrameCallback(_checkSurfaces);
  }

  static void _checkSurfaces(Duration _) {
    var animating = false;
    for (final surface in _surfaces) {
      if (surface._recording == null || !surface.hasSize) continue;
      final area = surface._area;
      if (area.isFinite && !surface._covers(area)) surface.markNeedsPaint();
      animating |= surface._animating;
    }
    if (animating && _ticker == null) {
      _ticker = Timer.periodic(_step, _tick);
      _since = clock.now();
    }
  }

  @override
  void detach() {
    _surfaces.remove(this);
    if (_surfaces.isEmpty) {
      _stopAnimating();
      _carried = Duration.zero;
      _elapsed = 0;
      _sceneTimer?.cancel();
      _sceneTimer = null;
      _sceneHeight = null;
      _heightChangedAt = null;
    }
    _window = null;
    // Redrawn in its current colors if it attaches again.
    if (_stale.contains(this)) _clearRecording();
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    _follower.layer = null;
    _clearRecording();
    super.dispose();
  }

  /// Records the pattern over [area] and around it, and each of its motions
  /// it reaches, in every phase, as far beyond as the motion moves.
  void _record(Rect area) {
    final recorded = area.inflate(_margin);
    final window = _windowSize;
    final pattern = _pattern;
    final recorder = ui.PictureRecorder();
    // Hold the new tiles before letting go of the old, to keep shared ones.
    final sceneHeight = switch (pattern.style) {
      NavPanelOverlayStyle.christmas ||
      NavPanelOverlayStyle.halloween => _sceneHeightFor(window.height),
      _ => null,
    };
    final tiles = _PatternTiles.paint(
      Canvas(recorder),
      pattern,
      _pattern._layers(window, sceneHeight: sceneHeight),
      recorded,
      _pixelRatio,
    );
    final animated = <_Animated>[];
    for (final motion in _pattern._motions(window, sceneHeight: sceneHeight)) {
      final span = motion.span;
      final reach = Rect.fromLTRB(
        recorded.left - math.max(0.0, span.dx),
        recorded.top - math.max(0.0, span.dy),
        recorded.right - math.min(0.0, span.dx),
        recorded.bottom - math.min(0.0, span.dy),
      );
      if (!motion.phases.any(
        (layer) => reach.shift(-layer.origin).overlaps(layer.bounds),
      )) {
        continue;
      }
      animated.add(
        _Animated(motion, [
          for (final layer in motion.phases)
            () {
              final recorder = ui.PictureRecorder();
              tiles.addAll(
                _PatternTiles.paint(
                  Canvas(recorder),
                  pattern,
                  [layer],
                  reach,
                  _pixelRatio,
                ),
              );
              return LayerHandle(
                PictureLayer(reach)..picture = recorder.endRecording(),
              );
            }(),
        ]),
      );
    }
    _clearRecording();
    _recording = recorder.endRecording();
    _tiles = tiles;
    _animated = animated;
    _recordedArea = recorded;
    _recordedWindow = window;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_color case final color?) {
      context.canvas.drawRect(offset & size, Paint()..color = color);
    }
    if (_pattern.isVisible) {
      // Off screen, it keeps what it recorded (or records as if at the
      // window's corner) until it shows and the check above finds its place.
      final placed = _area;
      final area = placed.isFinite
          ? placed
          : _recordedArea?.deflate(_margin) ?? Offset.zero & size;
      if (!_covers(area)) _record(area);
      _clip.layer = context.pushClipRect(true, offset, Offset.zero & size, (
        context,
        offset,
      ) {
        final follower = (_follower.layer ??= FollowerLayer(link: _alone))
          ..link = _window == null ? _alone : PanelPatternWindow._link
          // Outside a window, the surface is its own window.
          ..unlinkedOffset = offset - area.topLeft;
        context.pushLayer(follower, (context, _) {
          context.canvas.drawPicture(_recording!);
          _showAnimation();
          for (final motion in _animated) {
            context.addLayer(motion.layer.layer!);
          }
        }, Offset.zero);
      }, oldLayer: _clip.layer);
    } else {
      _clip.layer = null;
      _follower.layer = null;
    }
    super.paint(context, offset);
  }
}

/// A surface's [layer] for one of its pattern's motions: moved as the
/// motion moves, holding the picture of the phase it shows, one of
/// [phases].
class _Animated(
  final _Motion motion,
  final List<LayerHandle<PictureLayer>> phases,
) {
  final layer = LayerHandle(OffsetLayer());
  var _shown = -1;

  /// Shows the motion [ms] into animating, or at rest for null, on whole
  /// physical pixels; whether anything changed.
  bool show(int? ms, double pixelRatio) {
    double snap(double value) => (value * pixelRatio).round() / pixelRatio;
    final at = ms == null ? Offset.zero : motion.at(ms);
    final offset = Offset(snap(at.dx), snap(at.dy));
    final phase = ms == null ? 0 : motion.phase(ms);
    final shown = layer.layer!;
    var changed = false;
    if (shown.offset != offset) {
      shown.offset = offset;
      changed = true;
    }
    if (phase != _shown) {
      shown
        ..removeAllChildren()
        ..append(phases[phase].layer!);
      _shown = phase;
      changed = true;
    }
    return changed;
  }

  void dispose() {
    layer.layer = null;
    for (final phase in phases) {
      phase.layer = null;
    }
  }
}

/// How many pattern tiles surfaces have drawn, to check what a change
/// redraws.
@visibleForTesting
int get debugPatternTilesDrawn => _PatternTiles._drawn;

/// Squares of a pattern, drawn once into images that every surface showing
/// them shares. A square is a whole number of physical pixels, placed on
/// physical pixels, and holds only the pattern: a surface paints its color
/// under it, so a color change keeps the tiles. A layer drawn in a band has
/// one row of tiles, as tall as the band. A tinted layer's tiles hold its
/// shapes in white and take its tint as they are drawn, so they serve every
/// theme.
abstract final class _PatternTiles {
  /// A tile's side, in physical pixels.
  static const _side = 512;

  /// Tiles no surface holds that are kept for the next one to ask.
  static const _spare = 48;

  static final _images = <Record, ui.Image>{};
  static final _holders = <Record, int>{};

  /// Unheld tiles, the longest unheld first.
  static final _unheld = <Record>{};
  static final _paint = Paint()..filterQuality = FilterQuality.none;
  static var _drawn = 0;

  /// Draws [layers] of the [pattern] over [area] of the window and returns
  /// the tiles it holds, for [release].
  static List<Record> paint(
    Canvas canvas,
    BackgroundPatternPainter pattern,
    List<_Layer> layers,
    Rect area,
    double pixelRatio,
  ) {
    final held = <Record>[];
    final extent = _side / pixelRatio;
    double snap(double value) => (value * pixelRatio).round() / pixelRatio;
    canvas
      ..save()
      ..scale(1 / pixelRatio);
    for (final layer in layers) {
      final origin = Offset(snap(layer.origin.dx), snap(layer.origin.dy));
      final bounds = layer.bounds;
      final tint = layer.tint;
      final shapes = tint == null ? pattern._key : pattern._shapes;
      // White tiles are already in their tint.
      final paint = tint == null || tint == Colors.white
          ? _paint
          : (Paint()
              ..filterQuality = FilterQuality.none
              ..colorFilter = ColorFilter.mode(
                tint.withValues(alpha: 1),
                BlendMode.srcIn,
              ));
      final local = area.shift(-origin).intersect(bounds);
      if (local.isEmpty) continue;
      final band = bounds.height.isFinite;
      final top = band ? (bounds.top * pixelRatio).floor() / pixelRatio : 0.0;
      final pixels = band ? ((bounds.bottom - top) * pixelRatio).ceil() : _side;
      final height = pixels / pixelRatio;
      for (
        var y = ((local.top - top) / height).floor();
        top + y * height < local.bottom;
        y++
      ) {
        for (
          var x = (local.left / extent).floor();
          x * extent < local.right;
          x++
        ) {
          final tile = Rect.fromLTWH(
            x * extent,
            top + y * height,
            extent,
            height,
          );
          final scope = layer.scope(tile);
          if (scope == _blank) continue;
          final key = (shapes, pixelRatio, layer.id, x, y, scope);
          _holders[key] = (_holders[key] ?? 0) + 1;
          _unheld.remove(key);
          held.add(key);
          canvas.drawImage(
            _images[key] ??= _draw(layer, tile, pixelRatio, pixels),
            (origin + tile.topLeft) * pixelRatio,
            paint,
          );
        }
      }
    }
    canvas.restore();
    return held;
  }

  static ui.Image _draw(
    _Layer layer,
    Rect tile,
    double pixelRatio,
    int height,
  ) {
    _drawn++;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(pixelRatio)
      ..translate(-tile.left, -tile.top);
    layer.paint(canvas, tile, Colors.white);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(_side, height);
    picture.dispose();
    return image;
  }

  /// Lets go of [tiles]; those no surface holds any more wait as spares.
  static void release(List<Record> tiles) {
    for (final key in tiles) {
      final holders = _holders[key]! - 1;
      if (holders > 0) {
        _holders[key] = holders;
      } else {
        _holders.remove(key);
        _unheld.add(key);
      }
    }
    while (_unheld.length > _spare) {
      final oldest = _unheld.first;
      _unheld.remove(oldest);
      _images.remove(oldest)!.dispose();
    }
  }
}

/// Paints a background pattern [style] in the theme's colors. Surfaces draw
/// their area of a window-sized pattern with [paintArea]; as a
/// [CustomPainter] it fills a preview card on its own.
class const BackgroundPatternPainter({
  required final AppThemeData theme,
  required final NavPanelOverlayStyle style,

  /// Degrees clockwise: the stripes' slant from vertical. Fixed to the
  /// pattern, so it never changes as panels resize or move.
  final int angle = DefaultSettings.patternAngle,

  /// How the Lines style sways: 0 straight, 0.5 smooth waves, 1 zigzag.
  final double wave = DefaultSettings.patternWave,

  /// Scales every color's opacity, from the pattern strength setting.
  final double strength = 1,

  /// Stronger colors for small preview cards.
  final bool preview = false,
}) extends CustomPainter {
  bool get isVisible => strength > 0 && style != NavPanelOverlayStyle.none;

  /// [color] at [alpha], scaled by [strength].
  Color _tone(Color color, double alpha) =>
      color.withValues(alpha: (alpha * strength).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) =>
      paintArea(canvas, size, Offset.zero & size);

  /// Draws the part of a [size]-sized pattern inside [area], with its
  /// motions at rest.
  void paintArea(Canvas canvas, Size size, Rect area) {
    for (final layer in [
      ..._layers(size),
      for (final motion in _motions(size)) motion.phases.first,
    ]) {
      final local = area.shift(-layer.origin).intersect(layer.bounds);
      if (local.isEmpty) continue;
      canvas
        ..save()
        ..translate(layer.origin.dx, layer.origin.dy);
      layer.paint(canvas, local, layer.tint ?? Colors.white);
      canvas.restore();
    }
  }

  static const _everywhere = Rect.fromLTRB(
    double.negativeInfinity,
    double.negativeInfinity,
    double.infinity,
    double.infinity,
  );

  /// The pattern in a [window], back to front, for surfaces to draw from
  /// tiles: Christmas's and Halloween's scenes on the bottom edge, with
  /// Halloween's webs in the top corners; other styles' one layer, fixed to
  /// the window's origin.
  /// Christmas's and Halloween's scenes are sized for a window
  /// [sceneHeight] tall, while a drag settles; the window's own height by
  /// default.
  List<_Layer> _layers(Size window, {double? sceneHeight}) => switch (style) {
    NavPanelOverlayStyle.christmas => _ground(window, sceneHeight),
    NavPanelOverlayStyle.halloween => [
      ..._graveyard(window, sceneHeight),
      ..._webs(window),
    ],
    _ => [
      (
        id: #field,
        origin: Offset.zero,
        bounds: _everywhere,
        scope: (_) => null,
        tint: null,
        paint: (canvas, area, _) => _paintField(canvas, area),
      ),
    ],
  };

  void _paintField(Canvas canvas, Rect area) {
    if (area.isEmpty) return;
    switch (style) {
      case NavPanelOverlayStyle.none ||
          NavPanelOverlayStyle.christmas ||
          NavPanelOverlayStyle.halloween:
        return;
      case NavPanelOverlayStyle.diagonalStripes:
        _paintStripes(canvas, area, sway: wave > 0 ? _sway : null);
      case NavPanelOverlayStyle.crosshatch:
        // Keeps its own slant: the angle would fold its two sets together.
        _paintStripes(canvas, area, degrees: 30, alphaScale: 0.7);
        _paintStripes(canvas, area, degrees: -30, alphaScale: 0.7);
      case NavPanelOverlayStyle.stars:
        _paintStars(canvas, area);
    }
  }

  /// The scale of Christmas's ground and Halloween's graveyard in a
  /// [window], or in one [sceneHeight] tall while a drag settles:
  /// Christmas's big tree is 10% taller.
  static double _sceneSize(Size window, [double? sceneHeight]) =>
      math.min((sceneHeight ?? window.height) * 0.55, 420.0) / 1.95;

  /// The largest [_sceneSize], in windows at least about 764 px tall.
  static const _largestScene = 420.0 / 1.95;

  /// The tallest far mountain, in units of [_sceneSize].
  static const _tallest = 2.4;

  /// Christmas's scene, standing on the middle of the window's bottom
  /// edge: tiny stars up to the window's top, behind snowy mountains, a big
  /// tree with smaller ones around it, and snow piled in front. Only its
  /// size follows the window, which stops changing once the window is tall
  /// enough, so a resize moves its tiles rather than redrawing them; only
  /// the top row, whose stars stay clear of the lights, follows its height.
  List<_Layer> _ground(Size window, [double? sceneHeight]) {
    final size = _sceneSize(window, sceneHeight);
    // Up to the topper's glow; stars stay clear of the lights.
    return _scene(
      window,
      #ground,
      size * 2.6 + 20,
      ((24 - window.height) / _snowCell).ceil(),
      (canvas, area, stars) => _paintGround(canvas, area, size, stars),
    );
  }

  /// A scene standing on the middle of the window's bottom edge, with tiny
  /// stars behind it from row [clear] of their grid down (from the top
  /// when null), as two layers. The scene's [id] band, up to the first
  /// star row clear of its [height], holds its shapes and the stars behind
  /// them, which [paint] draws from a row on, for the shapes to cover; it
  /// follows the scene's size. Above it the sky holds only stars, and
  /// follows only which rows they reach, so a resize seldom redraws it.
  List<_Layer> _scene(
    Size window,
    Object id,
    double height,
    int? clear,
    void Function(Canvas canvas, Rect area, int stars) paint,
  ) {
    const cell = _snowCell;
    final origin = Offset(window.width / 2, window.height);
    final band = (-height / cell).floor();
    final from = math.max(band, clear ?? band);
    // Room for the glow of a star in the band's first row.
    final top = band * cell - 12;
    return [
      (
        id: (id, #sky),
        origin: origin,
        bounds: Rect.fromLTRB(
          double.negativeInfinity,
          double.negativeInfinity,
          double.infinity,
          top + 24,
        ),
        scope: (tile) {
          // The rows a tile draws from reach one past its edges.
          final first = (tile.top / cell).floor() - 1;
          final last = (tile.bottom / cell).ceil() + 1;
          return (band.clamp(first, last), clear?.clamp(first, last));
        },
        tint: theme.accent,
        paint: (canvas, area, ink) =>
            _paintGlints(canvas, area, clear, band, ink),
      ),
      (
        id: id,
        origin: origin,
        bounds: Rect.fromLTRB(double.negativeInfinity, top, double.infinity, 0),
        scope: (_) => (height, from),
        tint: null,
        paint: (canvas, area, _) => paint(canvas, area, from),
      ),
    ];
  }

  /// The grid every pattern with stars scatters them over.
  static const _snowCell = 56.0;

  /// Christmas's two flurries of falling snow: small, faint flakes further
  /// back, falling slowly, and larger ones nearer, falling faster. Each
  /// scatters its flakes over a grid of [cell]s, about [fill] of them
  /// holding one, and repeats down after [rows] rows; the two repeat at
  /// different heights, so they never line up the same way twice.
  static const _flurries = [
    (cell: 76.0, size: 8.0, rows: 11, speed: 15.0, alpha: 0.6, fill: 0.32),
    (cell: 118.0, size: 16.0, rows: 9, speed: 27.0, alpha: 1.0, fill: 0.45),
  ];

  /// How often Christmas's lights trade colors, in milliseconds.
  static const _twinkleEvery = 1200;

  static Offset _unmoved(int ms) => Offset.zero;

  static int _single(int ms) => 0;

  /// The pattern's motions in a [window], back to front, in front of its
  /// [_layers]: Christmas's flurries, falling down and repeating after
  /// their own period, and its lights trading colors; Halloween's fog and
  /// bats drifting sideways, its jack-o'-lanterns flickering, its ghosts
  /// floating up and down and its spider bobbing on its thread; none for
  /// other styles.
  /// Halloween's are placed for a scene [sceneHeight] tall, as [_layers].
  List<_Motion> _motions(Size window, {double? sceneHeight}) => switch (style) {
    NavPanelOverlayStyle.christmas => [
      for (final (index, flurry) in _flurries.indexed)
        (
          phases: [
            (
              id: (#snow, index),
              origin: Offset.zero,
              bounds: _everywhere,
              scope: (_) => null,
              tint: theme.accent,
              paint: (canvas, area, ink) =>
                  _paintFlurry(canvas, area, index, ink),
            ),
          ],
          span: Offset(0, flurry.cell * flurry.rows),
          at: (ms) =>
              Offset(0, ms * flurry.speed / 1000 % (flurry.cell * flurry.rows)),
          phase: _single,
        ),
      (
        phases: [_lights(window, 0), _lights(window, 1)],
        span: Offset.zero,
        at: _unmoved,
        phase: (ms) => ms ~/ _twinkleEvery % 2,
      ),
    ],
    NavPanelOverlayStyle.halloween => [
      _fog(window, sceneHeight),
      _lanternGlow(window, sceneHeight),
      _ghosts(window, 0, sceneHeight),
      _ghosts(window, 1, sceneHeight),
      for (var swarm = 0; swarm < _swarms.length; swarm++)
        _swarm(window, swarm, sceneHeight),
      _spider(window),
    ],
    _ => const [],
  };

  /// Christmas's lights along the window's top in color [phase] 0 or 1. A
  /// tile depends only on whether the last bulb, which keeps clear of the
  /// window's right edge, is near it.
  _Layer _lights(Size window, int phase) {
    final bulbs = ((window.width - 12) / _bulbGap).ceil() - 1;
    return (
      id: #lights,
      origin: Offset.zero,
      bounds: const Rect.fromLTRB(
        double.negativeInfinity,
        0,
        double.infinity,
        44,
      ),
      scope: (tile) {
        // The bulbs whose glow reaches a tile.
        final first = (tile.left / _bulbGap).floor() - 1;
        final last = (tile.right / _bulbGap).ceil() + 1;
        return (phase, bulbs.clamp(first, last));
      },
      tint: null,
      paint: (canvas, area, _) => _paintLights(canvas, area, bulbs, phase),
    );
  }

  // ── stripes at the pattern angle, and stars ────────────────────────────────

  /// Rotates [canvas] by [degrees] around the pattern origin and returns
  /// [area]'s bounds in the rotated space, so rows and columns stay fixed to
  /// the pattern however the area changes.
  static Rect _rotate(Canvas canvas, Rect area, double degrees) {
    final radians = degrees * math.pi / 180;
    final cosine = math.cos(radians);
    final sine = math.sin(radians);
    final corners = [
      for (final point in [
        area.topLeft,
        area.topRight,
        area.bottomLeft,
        area.bottomRight,
      ])
        Offset(
          point.dx * cosine + point.dy * sine,
          -point.dx * sine + point.dy * cosine,
        ),
    ];
    canvas.clipRect(area);
    canvas.rotate(radians);
    return Rect.fromLTRB(
      corners.map((point) => point.dx).reduce(math.min),
      corners.map((point) => point.dy).reduce(math.min) - 1,
      corners.map((point) => point.dx).reduce(math.max),
      corners.map((point) => point.dy).reduce(math.max) + 1,
    );
  }

  /// The lines' sideways sway along their length: growing into smooth waves
  /// by [wave] 0.5, then sharpening into a zigzag by 1. Its corners fall on
  /// the 6 px sampling grid.
  double _sway(double y) {
    final smooth = math.sin(y * math.pi / 60);
    final sharp = 2 / math.pi * math.asin(smooth);
    final sharpness = math.max(wave * 2 - 1, 0);
    return 12 * math.min(wave * 2, 1) * (smooth + (sharp - smooth) * sharpness);
  }

  /// The stripes' accent and secondary tones.
  List<Color> _stripeColors([double alphaScale = 1]) {
    final (accent, secondary) = preview ? (0.24, 0.16) : (0.14, 0.09);
    return [
      _tone(theme.accent, accent * alphaScale),
      _tone(theme.secondary, secondary * alphaScale),
    ];
  }

  void _paintStripes(
    Canvas canvas,
    Rect area, {
    double? degrees,
    double alphaScale = 1.0,
    double Function(double y)? sway,
  }) {
    const stripeW = 36.0;
    const period = stripeW + 20;
    final paints = [
      for (final color in _stripeColors(alphaScale)) Paint()..color = color,
    ];
    canvas.save();
    final bounds = _rotate(canvas, area, degrees ?? angle.toDouble());
    // Swaying stripes move sideways along their length. Samples sit on a
    // fixed grid, so a larger area draws the same curves.
    const step = 6.0;
    final ys = [
      if (sway != null)
        for (
          var y = (bounds.top / step).floor() * step;
          y <= bounds.bottom + step;
          y += step
        )
          y,
    ];
    // Every stripe sways alike, so each sample's sway is worked out once.
    final sways = [for (final y in ys) sway!(y)];
    for (
      var index = (bounds.left / period).floor();
      index <= (bounds.right / period).ceil();
      index++
    ) {
      final paint = paints[index % paints.length];
      final left = index * period;
      if (sway == null) {
        canvas.drawRect(
          Rect.fromLTRB(left, bounds.top, left + stripeW, bounds.bottom),
          paint,
        );
        continue;
      }
      canvas.drawPath(
        Path()..addPolygon([
          for (final (i, y) in ys.indexed) Offset(left + sways[i], y),
          for (var i = ys.length - 1; i >= 0; i--)
            Offset(left + stripeW + sways[i], ys[i]),
        ], true),
        paint,
      );
    }
    canvas.restore();
  }

  /// Scatters stars over [area] on one grid shared by every pattern with
  /// stars, in its rows [from] one row [to] another (either open). Each row
  /// slides sideways by its own amount and about a third of its cells hold
  /// a star anywhere inside, so no rows or columns show. [add] gets each
  /// star's steady [size] from 0 to 1 and the radius [radiusOf] gives it,
  /// and its center. Cells reach one past each side of [area], so glows
  /// cross a surface's edge, and every surface places the same stars.
  static void _scatterStars(
    Rect area,
    int? from,
    int? to, {
    required double Function(double size) radiusOf,
    required void Function(double size, Offset center, double radius) add,
  }) {
    const cell = _snowCell;
    for (
      var row = math.max((area.top / cell).floor() - 1, from ?? -1 << 40);
      row * cell < area.bottom + cell && row < (to ?? 1 << 40);
      row++
    ) {
      final shift = _noise(row, 0, 40) * cell;
      for (
        var col = ((area.left - shift) / cell).floor() - 1;
        col * cell + shift < area.right + cell;
        col++
      ) {
        double noise(int salt) => _noise(col, row, salt);
        if (noise(41) >= 0.34) continue;
        final size = noise(42);
        final radius = radiusOf(size);
        final room = cell - 2 * (radius + 2);
        add(
          size,
          Offset(
            col * cell + shift + radius + 2 + noise(43) * room,
            row * cell + radius + 2 + noise(44) * room,
          ),
          radius,
        );
      }
    }
  }

  /// The large, medium and small shapes' strengths.
  List<double> get _tierAlphas =>
      preview ? const [0.6, 0.38, 0.24] : const [0.4, 0.24, 0.14];

  /// A soft halo of [path], blurred by [blur], for drawing under it.
  void _glow(
    Canvas canvas,
    Path path,
    Color color,
    double alpha,
    double blur,
  ) => canvas.drawPath(
    path,
    Paint()
      ..color = _tone(color, alpha)
      ..strokeCap = StrokeCap.round
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur),
  );

  /// [points] in units of [radius] around [center], turned by [turn] radians.
  static List<Offset> _shape(
    Offset center,
    double radius,
    double turn,
    List<(double, double)> points,
  ) {
    final (cosine, sine) = (math.cos(turn), math.sin(turn));
    return [
      for (final (x, y) in points)
        center + Offset(x * cosine - y * sine, x * sine + y * cosine) * radius,
    ];
  }

  void _paintStars(Canvas canvas, Rect area) {
    // Large accent, medium secondary and small faint accent four-pointed
    // stars, each one path, placed as Christmas's and Halloween's are but
    // larger: the larger glow, the largest most.
    final paths = [Path(), Path(), Path()];
    int tier(double size) => size > 0.85
        ? 0
        : size > 0.5
        ? 1
        : 2;
    _scatterStars(
      area,
      null,
      null,
      radiusOf: (size) => switch (tier(size)) {
        0 => 14 + 4 * (size - 0.85) / 0.15,
        1 => 9 + 3 * (size - 0.5) / 0.35,
        _ => 6 + 2 * size / 0.5,
      },
      add: (size, center, radius) =>
          _addStar(paths[tier(size)], center, radius),
    );
    final alphas = _tierAlphas;
    _glow(canvas, paths[0], theme.accent, alphas[0] * 1.2, 8);
    _glow(canvas, paths[1], theme.secondary, alphas[1] * 0.6, 3.5);
    _fillLayers(canvas, paths, alphas);
  }

  // ── Halloween's graveyard ──────────────────────────────────────────────────

  /// Halloween's graveyard, standing on the middle of the window's bottom
  /// edge: faint stars and a glowing moon behind rolling hills, a hill of
  /// gravestones with a big bare tree, smaller bare trees further out, an
  /// iron fence and jack-o'-lanterns in front. Like Christmas's ground, only
  /// its size follows the window.
  List<_Layer> _graveyard(Size window, [double? sceneHeight]) {
    final size = _sceneSize(window, sceneHeight);
    // Up to the moon's glow.
    return _scene(
      window,
      #graveyard,
      size * 2.8 + 8,
      null,
      (canvas, area, stars) => _paintGraveyard(canvas, area, size, stars),
    );
  }

  /// How far Halloween's large web reaches into a [window]; the small one
  /// reaches 60% as far.
  static double _webReach(Size window) =>
      math.min(280.0, window.shortestSide * 0.6);

  /// Halloween's two cobwebs, each fixed to its top corner: a large one on
  /// the right, a smaller one on the left.
  List<_Layer> _webs(Size window) {
    final reach = _webReach(window);
    return [
      for (final (corner, into, span) in [
        (Offset(window.width, 0), const Offset(-1, 1), reach),
        (Offset.zero, const Offset(1, 1), reach * 0.6),
      ])
        (
          id: (#web, into.dx),
          origin: corner,
          bounds: Rect.fromPoints(Offset.zero, into * span).inflate(4),
          scope: (_) => span,
          tint: null,
          paint: (canvas, area, _) {
            final silk = Path();
            _addWeb(silk, Offset.zero, into, span);
            canvas.drawPath(silk, _silk);
          },
        ),
    ];
  }

  Paint get _silk => Paint()
    ..color = _tone(theme.textPrimary, _tierAlphas[1] * 0.8)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2;

  /// The top of the graveyard's hill at [x], in a graveyard of [size]: a
  /// broad mound in the middle, low and rolling further out.
  static double _hill(double x, double size) {
    final t = x / (size * 1.8);
    final mound = t.abs() < 1 ? math.pow(math.cos(t * math.pi / 2), 2) : 0;
    return -size *
        (0.14 + 0.03 * math.sin(x / size * 1.9 + 0.7) + 0.58 * mound);
  }

  /// The ground in front of the hill at [x].
  static double _front(double x, double size) =>
      -size *
      (0.06 +
          0.015 * math.sin(x / size * 3.1) +
          0.01 * math.sin(x / size * 7.3 + 1));

  /// The jack-o'-lanterns whose glow reaches [area], in a graveyard of
  /// [size]: three by the hill and a few scattered further out, each its
  /// center, radius and a steady seed for its flicker.
  static List<(Offset, double, int)> _lanterns(Rect area, double size) {
    final found = <(Offset, double, int)>[];
    void add(double x, double radius, int seed) {
      final center = Offset(x, _front(x, size) - radius * 0.72);
      if (area.inflate(radius * 3).contains(center)) {
        found.add((center, radius, seed));
      }
    }

    add(-size * 0.98, size * 0.17, 0);
    add(-size * 0.7, size * 0.11, 1);
    add(size * 0.86, size * 0.14, 2);
    final slot = size * 1.1;
    for (
      var i = ((area.left - size) / slot).floor();
      i * slot < area.right + size;
      i++
    ) {
      if (_noise(i, 3, 0) > 0.3) continue;
      final x = (i + 0.2 + 0.6 * _noise(i, 3, 1)) * slot;
      if (x.abs() < size * 1.6) continue;
      add(x, size * (0.08 + 0.05 * _noise(i, 3, 2)), i * 8 + 3);
    }
    return found;
  }

  /// A jack-o'-lantern's carved eyes, nose and grin, in units of its radius.
  static const _face = [
    [(-0.5, -0.08), (-0.14, -0.08), (-0.3, -0.4)],
    [(0.5, -0.08), (0.14, -0.08), (0.3, -0.4)],
    [(-0.08, 0.12), (0.08, 0.12), (0.0, -0.02)],
    [
      (-0.6, 0.18), (-0.42, 0.32), (-0.26, 0.24), (-0.1, 0.38), //
      (0.1, 0.38), (0.26, 0.24), (0.42, 0.32), (0.6, 0.18),
      (0.36, 0.56), (0.0, 0.62), (-0.36, 0.56),
    ],
  ];

  /// Adds a pumpkin of [radius] at [center] to [body], three lobes side by
  /// side, and its stem to [stem].
  static void _addPumpkin(Path body, Path stem, Offset center, double radius) {
    for (final (x, width, height) in const [
      (-0.42, 1.15, 1.45),
      (0.42, 1.15, 1.45),
      (0.0, 1.25, 1.6),
    ]) {
      body.addOval(
        Rect.fromCenter(
          center: center.translate(x * radius, 0),
          width: width * radius,
          height: height * radius,
        ),
      );
    }
    stem.addPolygon(
      _shape(center, radius, 0, const [
        (-0.08, -0.7), (0.1, -0.7), (0.16, -0.98), (0.02, -1.0), //
      ]),
      true,
    );
  }

  /// Adds a bare, gnarled tree of [height] standing at [base] to [limbs], a
  /// path for each depth of its branches, the trunk first, grown by [seed],
  /// and its roots flaring into the ground to [roots].
  static void _addBareTree(
    List<Path> limbs,
    Path roots,
    Offset base,
    double height,
    int seed,
  ) {
    void grow(Offset from, double angle, double length, int depth, int id) {
      double noise(int salt) => _noise(seed, id, salt);
      final bend = (noise(0) - 0.5) * 0.6;
      final to = from + Offset.fromDirection(angle + bend, length);
      final mid = from + Offset.fromDirection(angle - bend * 0.5, length / 2);
      limbs[depth]
        ..moveTo(from.dx, from.dy)
        ..quadraticBezierTo(mid.dx, mid.dy, to.dx, to.dy);
      if (depth == limbs.length - 1) return;
      final forks = depth == 0 ? 3 : (noise(1) < 0.35 ? 3 : 2);
      for (var k = 0; k < forks; k++) {
        final spread = (k / (forks - 1) - 0.5) * (1.0 + 0.5 * noise(2 + k));
        grow(
          to,
          angle + bend + spread,
          length * (0.6 + 0.2 * noise(6 + k)),
          depth + 1,
          id * 4 + k + 1,
        );
      }
    }

    grow(
      base,
      -math.pi / 2 + (_noise(seed, 0, 9) - 0.5) * 0.25,
      height * 0.4,
      0,
      0,
    );
    final flare = height * 0.05;
    roots.addPolygon([
      base.translate(-flare * 1.6, flare * 0.4),
      base.translate(flare * 1.6, flare * 0.4),
      base.translate(flare * 0.3, -height * 0.12),
      base.translate(-flare * 0.3, -height * 0.12),
    ], true);
  }

  /// Adds a gravestone of [height] standing at [base] to [stones], leaning
  /// by [turn] radians: a slab rounded on top, a cross or a pointed one, by
  /// [kind] from 0 to 1.
  static void _addGrave(
    Path stones,
    Offset base,
    double height,
    double turn,
    double kind,
  ) {
    final width = height * 0.6;
    final stone = Path();
    if (kind < 0.55) {
      stone
        ..addRect(Rect.fromLTRB(-width / 2, -height + width / 2, width / 2, 0))
        ..addOval(
          Rect.fromCircle(
            center: Offset(0, -height + width / 2),
            radius: width / 2,
          ),
        );
    } else if (kind < 0.8) {
      final bar = width * 0.28;
      stone
        ..addRect(Rect.fromLTRB(-bar / 2, -height, bar / 2, 0))
        ..addRect(
          Rect.fromLTRB(
            -width * 0.55,
            -height * 0.78,
            width * 0.55,
            -height * 0.78 + bar,
          ),
        );
    } else {
      stone.addPolygon([
        Offset(-width * 0.4, 0),
        Offset(width * 0.4, 0),
        Offset(width * 0.3, -height * 0.82),
        Offset(0, -height),
        Offset(-width * 0.3, -height * 0.82),
      ], true);
    }
    stones.addPath(
      stone,
      Offset.zero,
      matrix4: (Matrix4.translationValues(
        base.dx,
        base.dy,
        0,
      )..rotateZ(turn)).storage,
    );
  }

  /// Halloween's graveyard around its origin, the middle of the window's
  /// bottom edge, at a [size]. Each shape covers the ones behind it.
  void _paintGraveyard(Canvas canvas, Rect area, double size, int stars) {
    final left = area.left - size * 2;
    final right = area.right + size * 2;
    // Sampled on a fixed grid, so any area draws the same.
    Path ground(double Function(double x) top) {
      final first = ((area.left - 8) / 4).floor() * 4.0;
      final last = ((area.right + 8) / 4).ceil() * 4.0;
      final path = Path()..moveTo(first, 2);
      for (var x = first; x <= last; x += 4) {
        path.lineTo(x, top(x));
      }
      return path
        ..lineTo(last, 2)
        ..close();
    }

    final moon = Offset(size * 0.42, -size * 1.95);
    final moonRadius = size * 0.42;
    final craters = Path();
    for (final (x, y, r) in const [
      (-0.35, -0.2, 0.2),
      (0.25, 0.3, 0.14),
      (0.4, -0.35, 0.09),
      (-0.1, 0.45, 0.08),
    ]) {
      craters.addOval(
        Rect.fromCircle(
          center: moon + Offset(x, y) * moonRadius,
          radius: r * moonRadius,
        ),
      );
    }
    final far = ground(
      (x) =>
          -size *
          (0.52 +
              0.16 * math.sin(x / size * 0.9 + 0.4) +
              0.08 * math.sin(x / size * 2.3 + 2.1)),
    );
    final hill = ground((x) => _hill(x, size));
    final front = ground((x) => _front(x, size));
    // The big tree on the hill, smaller ones further out.
    final limbs = [for (var i = 0; i < 5; i++) Path()];
    final roots = Path();
    final smallRoots = Path();
    _addBareTree(
      limbs,
      roots,
      Offset(-size * 0.48, _hill(-size * 0.48, size) + 4),
      size * 1.55,
      7,
    );
    final small = [for (var i = 0; i < 5; i++) Path()];
    void smallTree(double x, double height, int seed) {
      if (x + height < left || x - height > right) return;
      _addBareTree(
        small,
        smallRoots,
        Offset(x, _hill(x, size) + 4),
        height,
        seed,
      );
    }

    // Two either side of the graveyard, then one in about half the slots
    // further out.
    smallTree(-size * 1.95, size * 0.85, 11);
    smallTree(-size * 2.6, size * 0.6, 12);
    smallTree(size * 1.8, size * 0.7, 13);
    smallTree(size * 2.45, size * 0.95, 14);
    final slot = size * 1.2;
    for (var i = (left / slot).floor(); i * slot < right; i++) {
      double noise(int salt) => _noise(i, 4, salt);
      if (noise(0) > 0.5) continue;
      final x = (i + 0.15 + 0.7 * noise(1)) * slot;
      if (x.abs() < size * 3.1) continue;
      smallTree(x, size * (0.55 + 0.4 * noise(2)), i * 16 + 5);
    }
    // Gravestones close together on the hill, sparser further out.
    final stones = Path();
    final plot = size * 0.24;
    for (var i = (left / plot).floor(); i * plot < right; i++) {
      double noise(int salt) => _noise(i, 5, salt);
      final x = (i + 0.2 + 0.6 * noise(1)) * plot;
      if (noise(0) > (x.abs() < size * 1.5 ? 0.8 : 0.16)) continue;
      final height = size * (0.15 + 0.13 * noise(2));
      _addGrave(
        stones,
        Offset(x, _hill(x, size) + height * 0.12),
        height,
        (noise(3) - 0.5) * 0.35,
        noise(4),
      );
    }
    // An iron fence along the front of the graveyard: spear-topped posts
    // and two rails.
    final posts = Path();
    final rails = Path();
    final gap = size * 0.085;
    final postWidth = math.max(1.5, size * 0.014);
    final fence = size * 0.2;
    final ends = (size * 1.6 / gap).floor();
    for (var rail in const [0.35, 0.8]) {
      rails.moveTo(-ends * gap, _front(-ends * gap, size) - fence * rail);
      for (var i = -ends + 1; i <= ends; i++) {
        rails.lineTo(i * gap, _front(i * gap, size) - fence * rail);
      }
    }
    for (var i = -ends; i <= ends; i++) {
      final x = i * gap;
      final foot = _front(x, size) + size * 0.02;
      final top = foot - fence - size * 0.02 * (i.isEven ? 1 : 0);
      posts
        ..addRect(
          Rect.fromLTRB(x - postWidth / 2, top, x + postWidth / 2, foot),
        )
        ..addPolygon([
          Offset(x - postWidth * 1.4, top + postWidth),
          Offset(x + postWidth * 1.4, top + postWidth),
          Offset(x, top - postWidth * 2.6),
        ], true);
    }
    final pumpkins = Path();
    final stems = Path();
    for (final (center, radius, _) in _lanterns(area, size)) {
      _addPumpkin(pumpkins, stems, center, radius);
    }
    final [large, medium, _] = _tierAlphas;
    final moonColor = theme.isDark
        ? Color.lerp(theme.accent, Colors.white, 0.7)!
        : theme.accent;
    // Over a light background the faint tints that show by night all but
    // vanish, so by day every shape is a good deal stronger.
    final (moonAlpha, stoneColor, stoneAlpha, lift) = theme.isDark
        ? (large * 1.4, Colors.white, medium * 0.75, 1.0)
        : (large * 1.2, Colors.black, medium * 1.3, 2.2);
    final cover = Paint()..blendMode = BlendMode.src;
    final limb = Paint()
      ..blendMode = BlendMode.src
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.saveLayer(area, Paint());
    _paintGlints(canvas, area, stars);
    _glow(
      canvas,
      Path()..addOval(Rect.fromCircle(center: moon, radius: moonRadius)),
      moonColor,
      moonAlpha * 0.5,
      size * 0.12,
    );
    canvas
      ..drawCircle(moon, moonRadius, cover..color = _tone(moonColor, moonAlpha))
      ..drawPath(craters, cover..color = _tone(moonColor, moonAlpha * 0.72));
    Color tint(double alpha) => _tone(theme.secondary, medium * alpha * lift);
    canvas
      ..drawPath(far, cover..color = tint(0.45))
      ..drawPath(hill, cover..color = tint(0.8));
    // The trees solid silhouettes, much stronger than the hills. Each
    // group's branches overlap, so it first clears what lies behind it,
    // then draws all of them opaque into a layer laid on at their strength:
    // drawn one by one, each branch's soft edge would show as a seam.
    for (final (trees, base, color) in [
      (small, smallRoots, tint(1.8)),
      (limbs, roots, tint(2.6)),
    ]) {
      final height = trees == limbs ? size * 1.55 : size * 0.75;
      void draw(Color color) {
        canvas.drawPath(base, Paint()..color = color);
        for (final (depth, path) in trees.indexed) {
          canvas.drawPath(
            path,
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeWidth = math.max(
                1.0,
                height * const [0.06, 0.035, 0.022, 0.014, 0.009][depth],
              ),
          );
        }
      }

      canvas.saveLayer(area, Paint()..blendMode = BlendMode.dstOut);
      draw(Colors.black);
      canvas
        ..restore()
        ..saveLayer(
          area,
          Paint()..color = Colors.black.withValues(alpha: color.a),
        );
      draw(color.withValues(alpha: 1));
      canvas.restore();
    }
    canvas
      ..drawPath(stones, cover..color = _tone(stoneColor, stoneAlpha))
      ..drawPath(front, cover..color = tint(1.0))
      ..drawPath(
        rails,
        limb
          ..color = tint(1.6)
          ..strokeWidth = postWidth * 0.8,
      )
      ..drawPath(posts, cover..color = tint(1.6))
      ..drawPath(pumpkins, cover..color = _tone(theme.accent, large * 1.4))
      ..drawPath(stems, cover..color = _tone(theme.secondary, large * 1.4))
      ..restore();
  }

  /// Halloween's jack-o'-lanterns' carved faces and glow, in each of three
  /// [phase]s of flicker: all burning brightly in phase 0, each its own
  /// dimmer in the others.
  _Motion _lanternGlow(Size window, [double? sceneHeight]) {
    final size = _sceneSize(window, sceneHeight);
    return (
      phases: [
        for (var phase = 0; phase < 3; phase++)
          (
            id: (#lanterns, phase),
            origin: Offset(window.width / 2, window.height),
            // As tall as the largest scene's, so a tile with no lantern
            // follows nothing.
            bounds: const Rect.fromLTRB(
              double.negativeInfinity,
              -_largestScene * 0.75,
              double.infinity,
              0,
            ),
            scope: (tile) => _lanterns(tile, size).isEmpty ? _blank : size,
            tint: null,
            paint: (canvas, area, _) =>
                _paintLanterns(canvas, area, size, phase),
          ),
      ],
      span: Offset.zero,
      at: _unmoved,
      // A gentle, uneven flicker: mostly bright, now and then dimmer.
      phase: (ms) {
        final flicker = _noise(ms ~/ 260, 0, 61);
        return flicker < 0.6
            ? 0
            : flicker < 0.85
            ? 1
            : 2;
      },
    );
  }

  void _paintLanterns(Canvas canvas, Rect area, double size, int phase) {
    final light = theme.isDark
        ? Color.lerp(theme.accent, const Color(0xFFFFE9A8), 0.55)!
        : theme.accent;
    final large = _tierAlphas.first;
    for (final (center, radius, seed) in _lanterns(area, size)) {
      final bright = phase == 0 ? 1.0 : 0.6 + 0.3 * _noise(seed, phase, 62);
      final face = Path();
      for (final part in _face) {
        face.addPolygon(_shape(center, radius, 0, part), true);
      }
      _glow(
        canvas,
        Path()..addOval(Rect.fromCircle(center: center, radius: radius * 0.9)),
        theme.accent,
        large * 1.1 * bright,
        radius * 0.7,
      );
      canvas.drawPath(
        face,
        Paint()..color = _tone(light, large * 2.4 * bright),
      );
    }
  }

  /// How far Halloween's fog repeats sideways.
  static const _fogPeriod = 1200.0;

  /// Halloween's fog: soft banks along the ground, each fading upwards,
  /// drifting slowly left and repeating after [_fogPeriod].
  _Motion _fog(Size window, [double? sceneHeight]) {
    final size = _sceneSize(window, sceneHeight);
    return (
      phases: [
        (
          id: #fog,
          origin: Offset(0, window.height),
          bounds: Rect.fromLTRB(
            double.negativeInfinity,
            -size * 0.7,
            double.infinity,
            0,
          ),
          scope: (_) => size,
          tint: Colors.white,
          paint: (canvas, area, _) => _paintFog(canvas, area, size),
        ),
      ],
      span: const Offset(-_fogPeriod, 0),
      at: (ms) => Offset(-(ms * 7 / 1000 % _fogPeriod), 0),
      phase: _single,
    );
  }

  void _paintFog(Canvas canvas, Rect area, double size) {
    final first = ((area.left - 8) / 4).floor() * 4.0;
    final last = ((area.right + 8) / 4).ceil() * 4.0;
    final alpha = _tierAlphas[1] * (theme.isDark ? 0.9 : 0.9);
    for (var bank = 0; bank < 3; bank++) {
      // Whole waves in every period, so the fog repeats seamlessly.
      double top(double x) =>
          -size * (0.2 + 0.12 * bank) +
          size *
              0.06 *
              math.sin(2 * math.pi * x * (bank + 2) / _fogPeriod + bank * 1.7) +
          size *
              0.035 *
              math.sin(2 * math.pi * x * (bank + 5) / _fogPeriod + bank);
      final path = Path()..moveTo(first, 2);
      for (var x = first; x <= last; x += 4) {
        path.lineTo(x, top(x));
      }
      path
        ..lineTo(last, 2)
        ..close();
      final high = -size * (0.3 + 0.12 * bank);
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(Offset(0, high), Offset.zero, [
            _tone(Colors.white, 0),
            _tone(Colors.white, alpha * (1 - bank * 0.25)),
          ]),
      );
    }
  }

  /// Halloween's two swarms of bats: small, faint ones further back,
  /// drifting slowly right, and larger ones nearer, drifting faster left.
  /// Each scatters its bats over a grid of [cell]s, about [fill] of them
  /// holding one, repeating sideways after [cols] columns.
  static const _swarms = [
    (cell: 110.0, size: 12.0, cols: 13, speed: 9.0, alpha: 0.6, fill: 0.06),
    (cell: 170.0, size: 26.0, cols: 9, speed: -15.0, alpha: 1.0, fill: 0.1),
  ];

  _Motion _swarm(Size window, int swarm, [double? sceneHeight]) {
    final (:cell, :cols, :speed, size: _, alpha: _, fill: _) = _swarms[swarm];
    final period = cell * cols;
    // Down to just above the hill.
    final rows =
        ((window.height - _sceneSize(window, sceneHeight) * 0.9) / cell)
            .floor();
    return (
      phases: [
        (
          id: (#bats, swarm),
          origin: Offset.zero,
          bounds: _everywhere,
          scope: (tile) => rows.clamp(
            (tile.top / cell).floor() - 1,
            (tile.bottom / cell).ceil() + 1,
          ),
          tint: theme.secondary,
          paint: (canvas, area, ink) =>
              _paintSwarm(canvas, area, swarm, rows, ink),
        ),
      ],
      span: Offset(speed.sign * period, 0),
      at: (ms) => Offset(speed.sign * (ms * speed.abs() / 1000 % period), 0),
      phase: _single,
    );
  }

  void _paintSwarm(Canvas canvas, Rect area, int swarm, int rows, Color ink) {
    final (:cell, :size, :cols, :alpha, :fill, speed: _) = _swarms[swarm];
    final bats = Path();
    for (
      var row = math.max(0, (area.top / cell).floor() - 1);
      row < rows && row * cell < area.bottom + cell;
      row++
    ) {
      final seed = row + swarm * 64;
      final shift = _noise(seed, 8, 9) * cell;
      for (
        var col = ((area.left - shift) / cell).floor() - 1;
        col * cell + shift < area.right + cell;
        col++
      ) {
        double noise(int salt) => _noise(col % cols, seed, salt + 50);
        if (noise(0) >= fill) continue;
        final radius = size * (1 - 0.4 * noise(1));
        final room = cell - 2 * (radius + 2);
        bats.addPolygon(
          _shape(
            Offset(
              col * cell + shift + radius + 2 + noise(2) * room,
              row * cell + radius + 2 + noise(3) * room,
            ),
            radius,
            (noise(4) * 2 - 1) * 0.35,
            _bat,
          ),
          true,
        );
      }
    }
    canvas.drawPath(
      bats,
      Paint()..color = _tone(ink, _tierAlphas.first * alpha),
    );
  }

  /// How far Halloween's ghosts float up and down, and how long each of
  /// their two groups takes to, in milliseconds, so they never float in
  /// step.
  static const _hover = 6.0;
  static const _hoverEvery = [3400, 4300];

  /// The ghosts of a [group] near [area] in a graveyard of [size], each its
  /// center at rest and radius: a small one below the moon, two either side
  /// of the hill and one in about a third of the slots further out, the
  /// groups taking turns.
  static List<(Offset, double, int)> _ghostsIn(
    Rect area,
    double size,
    int group,
  ) {
    final found = <(Offset, double, int)>[];
    void add(double x, double y, double radius, int seed) {
      final center = Offset(x, y) * size;
      if (area.inflate(radius * size * 3).contains(center)) {
        found.add((center, radius * size, seed));
      }
    }

    if (group == 0) {
      add(-1.4, -1.35, 0.15, 1);
      add(1.35, -1.05, 0.12, 2);
    } else {
      add(0.62, -1.12, 0.1, 3);
      add(-2.3, -1.0, 0.12, 4);
      add(2.25, -1.45, 0.14, 5);
    }
    final slot = size * 1.6;
    for (
      var i = ((area.left - size) / slot).floor();
      i * slot < area.right + size;
      i++
    ) {
      double noise(int salt) => _noise(i, 6, salt);
      if (i % 2 != group || noise(0) > 0.35) continue;
      final x = (i + 0.2 + 0.6 * noise(1)) * slot;
      if (x.abs() < size * 2.9) continue;
      add(x / size, -0.9 - 0.7 * noise(2), 0.1 + 0.05 * noise(3), i * 8 + 9);
    }
    return found;
  }

  /// Adds a ghost of [radius] at [center] to [body], its eyes and mouth to
  /// [face], shaped by [seed]: a round head over a body of its own width
  /// and length, leaning and swept to one side, its hem scalloped three to
  /// five times, some with arms raised, each its own face.
  static void _addGhost(
    Path body,
    Path face,
    Offset center,
    double radius,
    int seed,
  ) {
    double noise(int salt) => _noise(seed, 7, salt);
    final length = 1.4 + 0.5 * noise(1);
    final sweep = (noise(2) - 0.5) * 0.8;
    final scallops = 3 + (noise(3) * 3).floor();
    var ghost = Path()
      ..moveTo(1, 0)
      ..arcTo(const Rect.fromLTRB(-1, -1, 1, 1), 0, -math.pi, false)
      ..quadraticBezierTo(-1.05, length * 0.6, -0.85 + sweep, length);
    final hem = 1.7 / scallops;
    for (var i = 0; i < scallops; i++) {
      final from = -0.85 + sweep + hem * i;
      ghost.quadraticBezierTo(
        from + hem / 2,
        length - 0.3,
        from + hem,
        i == scallops - 1 ? length - 0.1 : length,
      );
    }
    ghost
      ..quadraticBezierTo(1.05 + sweep * 0.3, length * 0.55, 1, 0)
      ..close();
    // Arms raised on both sides, on one or on neither.
    final arms = noise(4);
    for (final side in const [-1.0, 1.0]) {
      if (arms > 0.55 || (arms > 0.3 && side != (noise(5) < 0.5 ? -1 : 1))) {
        continue;
      }
      ghost = Path.combine(
        PathOperation.union,
        ghost,
        Path()..addPolygon([
          Offset(side * 0.8, 0.35),
          Offset(side * 1.5, -0.05),
          Offset(side * 1.62, 0.12),
          Offset(side * 0.9, 0.8),
        ], true),
      );
    }
    // Eyes of their own size and spacing, and an O, a gasp, a wide grin or
    // no mouth at all.
    final eyes = Path();
    final apart = 0.28 + 0.12 * noise(6);
    final eyeWidth = 0.2 + 0.1 * noise(7);
    final eyeHeight = 0.26 + 0.16 * noise(8);
    for (final side in const [-1.0, 1.0]) {
      eyes.addOval(
        Rect.fromCenter(
          center: Offset(side * apart, -0.08),
          width: eyeWidth,
          height: eyeHeight,
        ),
      );
    }
    final mouth = noise(9);
    if (mouth < 0.85) {
      final (width, height) = mouth < 0.35
          ? (0.24, 0.3)
          : mouth < 0.6
          ? (0.32, 0.5)
          : (0.5, 0.18);
      eyes.addOval(
        Rect.fromCenter(
          center: Offset(0, 0.45 + height / 2 - 0.1),
          width: width,
          height: height,
        ),
      );
    }
    final place =
        (Matrix4.translationValues(center.dx, center.dy, 0)
              ..rotateZ((noise(10) - 0.5) * 0.3)
              ..scaleByDouble(radius * (0.85 + 0.3 * noise(11)), radius, 1, 1))
            .storage;
    body.addPath(ghost, Offset.zero, matrix4: place);
    face.addPath(eyes, Offset.zero, matrix4: place);
  }

  /// One [group] of Halloween's ghosts, floating up and down by [_hover].
  _Motion _ghosts(Size window, int group, [double? sceneHeight]) {
    final size = _sceneSize(window, sceneHeight);
    final every = _hoverEvery[group];
    return (
      phases: [
        (
          id: (#ghosts, group),
          origin: Offset(window.width / 2, window.height),
          // As tall as the largest scene's, so a tile with no ghost
          // follows nothing.
          bounds: const Rect.fromLTRB(
            double.negativeInfinity,
            -_largestScene * 2.0,
            double.infinity,
            0,
          ),
          scope: (tile) => _ghostsIn(tile, size, group).isEmpty ? _blank : size,
          tint: null,
          paint: (canvas, area, _) => _paintGhosts(canvas, area, size, group),
        ),
      ],
      span: const Offset(0, _hover),
      at: (ms) =>
          Offset(0, _hover * (1 - math.cos(ms / every * 2 * math.pi)) / 2),
      phase: _single,
    );
  }

  void _paintGhosts(Canvas canvas, Rect area, double size, int group) {
    final ghosts = Path();
    final faces = Path();
    for (final (center, radius, seed) in _ghostsIn(area, size, group)) {
      _addGhost(ghosts, faces, center, radius, seed);
    }
    final [large, medium, _] = _tierAlphas;
    canvas.saveLayer(area, Paint());
    if (theme.isDark) {
      // Pale and glowing by night.
      _glow(canvas, ghosts, Colors.white, large * 0.6, size * 0.05);
      canvas.drawPath(
        ghosts,
        Paint()..color = _tone(Colors.white, large * 1.1),
      );
    } else {
      // Over a light background only near-opaque white shows, so by day
      // they are outlined and shadowed too.
      _glow(canvas, ghosts, theme.secondary, large * 1.2, size * 0.04);
      canvas
        ..drawPath(ghosts, Paint()..color = _tone(Colors.white, 1.6))
        ..drawPath(
          ghosts,
          Paint()
            ..color = _tone(theme.secondary, medium * 1.6)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
    }
    canvas
      ..drawPath(
        faces,
        theme.isDark
            // The eyes and mouth hollow, so the dark background shows
            // through.
            ? (Paint()..blendMode = BlendMode.dstOut)
            // A light one would hide them: drawn dark instead.
            : (Paint()
                ..color = _tone(
                  Color.lerp(theme.secondary, Colors.black, 0.5)!,
                  large * 1.6,
                )),
      )
      ..restore();
  }

  /// How long Halloween's spider takes to lower and climb back, in
  /// milliseconds.
  static const _swing = 9000;

  /// Halloween's spider, hanging on its thread from the window's top edge
  /// just below the large web, lowering and climbing back slowly.
  _Motion _spider(Size window) {
    final reach = _webReach(window);
    final radius = (window.shortestSide * 0.05).clamp(4.0, 8.0);
    final drop = reach * 0.35;
    final hang = Offset(-reach * 0.62, reach * 0.8 + radius * 2);
    return (
      phases: [
        (
          id: #spider,
          origin: Offset(window.width, 0),
          bounds: Rect.fromLTRB(
            hang.dx - radius * 3,
            -drop - 2,
            hang.dx + radius * 3,
            hang.dy + radius * 3,
          ),
          scope: (_) => (reach, radius),
          tint: null,
          paint: (canvas, area, _) {
            // From the window's top edge, however far it has lowered.
            final top = math.max(-drop, area.top);
            final body = Path();
            final legs = Path();
            _addSpider(body, legs, hang, radius);
            final dark = _tone(theme.secondary, _tierAlphas.first);
            canvas
              ..drawLine(
                Offset(hang.dx, top),
                hang.translate(0, -radius * 1.6),
                _silk,
              )
              ..drawPath(
                legs,
                Paint()
                  ..color = dark
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 1
                  ..strokeCap = StrokeCap.round,
              )
              ..drawPath(body, Paint()..color = dark);
          },
        ),
      ],
      span: Offset(0, drop),
      at: (ms) =>
          Offset(0, drop * (1 - math.cos(ms / _swing * 2 * math.pi)) / 2),
      phase: _single,
    );
  }

  /// A cobweb from [corner], reaching [reach] into the window towards
  /// [into]: spokes fanning across the corner, joined by rings that sag
  /// towards it between them.
  static void _addWeb(Path silk, Offset corner, Offset into, double reach) {
    const spokes = 7;
    const rings = 7;
    Offset at(int spoke, double distance) {
      final angle = spoke / (spokes - 1) * math.pi / 2;
      return corner +
          Offset(into.dx * math.cos(angle), into.dy * math.sin(angle)) *
              distance;
    }

    for (var spoke = 0; spoke < spokes; spoke++) {
      final end = at(spoke, reach);
      silk
        ..moveTo(corner.dx, corner.dy)
        ..lineTo(end.dx, end.dy);
    }
    for (var ring = 1; ring <= rings; ring++) {
      final distance = reach * ring / rings;
      final start = at(0, distance);
      silk.moveTo(start.dx, start.dy);
      for (var spoke = 1; spoke < spokes; spoke++) {
        final from = at(spoke - 1, distance);
        final to = at(spoke, distance);
        final sag = corner + ((from + to) / 2 - corner) * 0.88;
        silk.quadraticBezierTo(sag.dx, sag.dy, to.dx, to.dy);
      }
    }
  }

  /// A spider of [radius] at [center]: a round body with its head above in
  /// [body], and four bent legs a side in [legs].
  static void _addSpider(Path body, Path legs, Offset center, double radius) {
    body
      ..addOval(Rect.fromCircle(center: center, radius: radius))
      ..addOval(
        Rect.fromCircle(
          center: center.translate(0, -radius * 1.25),
          radius: radius * 0.6,
        ),
      );
    for (final side in const [-1.0, 1.0]) {
      for (var leg = 0; leg < 4; leg++) {
        final root = center.translate(
          side * radius * 0.6,
          (leg - 2) * radius * 0.55,
        );
        final knee = root.translate(
          side * radius * 1.1,
          -radius * (0.7 - leg * 0.35),
        );
        final foot = knee.translate(side * radius * 0.5, radius * 0.9);
        legs
          ..moveTo(root.dx, root.dy)
          ..lineTo(knee.dx, knee.dy)
          ..lineTo(foot.dx, foot.dy);
      }
    }
  }

  /// Christmas's ground around its origin, the middle of the window's
  /// bottom edge, at a tree [size]: tiny stars below the window's [top] and
  /// the lights, at the back, then a far and a near range of snowy
  /// mountains, the big tree with a glowing star on top, two smaller trees
  /// just behind it, one a side, still smaller ones scattered further out,
  /// and snow along the ground in a gentle wave. Each shape covers the ones
  /// behind it.
  void _paintGround(Canvas canvas, Rect area, double size, int stars) {
    // A tree of [height] standing on the ground at [x], or sunk [buried]
    // of its height into the snow.
    Path tree(double x, double height, [double buried = 0]) {
      final path = Path();
      final center = Offset(x, -height * (0.95 - buried));
      for (final part in _tree) {
        path.addPolygon(_shape(center, height, 0, part), true);
      }
      return path;
    }

    // The side trees' lowest tiers just tucked behind the big tree's.
    final big = size * 1.1;
    final side = big * 0.72;
    final apart = (0.82 + 0.82 * 0.72 - 0.3) * big;
    final sideTrees = tree(-apart, side)
      ..addPath(tree(apart, side), Offset.zero);
    // Smaller trees further out, alone or in clumps and sunk to their
    // branches in the snow: one just outside each side tree, then one in
    // most slots along the ground, each placed by its index so any area
    // draws the same.
    final flank = apart + side * 0.7;
    final grove = tree(-flank, side * 0.68, 0.25)
      ..addPath(tree(flank, side * 0.68, 0.25), Offset.zero);
    final slot = size * 0.62;
    for (
      var i = ((area.left - size) / slot).floor();
      i * slot < area.right + size;
      i++
    ) {
      double noise(int salt) => _noise(i, 2, salt);
      if (noise(0) > 0.7) continue;
      final x = (i + 0.1 + 0.8 * noise(1)) * slot;
      if (x.abs() < flank) continue;
      grove.addPath(tree(x, size * (0.3 + 0.36 * noise(2)), 0.3), Offset.zero);
    }
    final [far, farSnow, near, nearSnow] = [for (var i = 0; i < 4; i++) Path()];
    // Peaks of many heights, the tallest far ones above the big tree.
    _addRange(far, farSnow, area, size * 1.7, size * 0.7, size * _tallest, 0);
    _addRange(near, nearSnow, area, size * 1.3, size * 0.3, size * 1.3, 1);
    // Snow along the ground in a gentle wave, piled a little higher
    // against the trunks, sampled on a fixed grid so any area draws the
    // same.
    final first = ((area.left - 8) / 4).floor() * 4.0;
    final last = ((area.right + 8) / 4).ceil() * 4.0;
    final drifts = Path()..moveTo(first, 2);
    for (var x = first; x <= last; x += 4) {
      var depth =
          size *
          (0.09 +
              0.025 * math.sin(x / size * 2.7) +
              0.02 * math.sin(x / size * 6.1 + 1));
      for (final (at, height, reach) in [
        (0.0, 0.17, 0.75),
        (-apart, 0.13, 0.55),
        (apart, 0.13, 0.55),
      ]) {
        final t = (x - at) / (reach * size);
        if (t.abs() < 1) {
          depth += height * size * math.pow(math.cos(t * math.pi / 2), 2);
        }
      }
      drifts.lineTo(x, -depth);
    }
    drifts
      ..lineTo(last, 2)
      ..close();
    final topper = Path();
    _addStar(topper, Offset(0, -big * 1.95), big * 0.16);
    final [large, medium, _] = _tierAlphas;
    // White snow, lighter than the rock: by day, over a light background,
    // only near-opaque white shows at all.
    final (caps, snow) = theme.isDark ? (large * 0.8, large) : (1.6, 1.6);
    final cover = Paint()..blendMode = BlendMode.src;
    canvas.saveLayer(area, Paint());
    _paintGlints(canvas, area, stars);
    for (final (path, color) in [
      // The far range darker, further back.
      (far, _tone(Color.lerp(theme.secondary, Colors.black, 0.6)!, medium)),
      (farSnow, _tone(Colors.white, caps)),
      (near, _tone(theme.secondary, medium * 0.5)),
      (nearSnow, _tone(Colors.white, caps)),
      (grove, _tone(theme.secondary, medium * 0.8)),
      (sideTrees, _tone(theme.secondary, medium * 1.05)),
      (tree(0, big), _tone(theme.secondary, medium * 1.4)),
      (drifts, _tone(Colors.white, snow)),
    ]) {
      canvas.drawPath(path, cover..color = color);
    }
    // A little brighter than the brightest star in the sky, as nearer, and
    // in place of the tree's tip, which would show through it.
    _glow(canvas, topper, theme.accent, medium * 1.9, 4 + big * 0.06);
    canvas
      ..drawPath(topper, cover..color = _tone(theme.accent, medium * 2.75))
      ..restore();
  }

  /// Adds a mountain range standing on the ground to [rock], with snow on
  /// its peaks to [snow]: a peak about every [spacing], from [low] to [high]
  /// tall, with a shoulder down each flank. Each peak is placed by its
  /// index, so any [area] draws the same range.
  static void _addRange(
    Path rock,
    Path snow,
    Rect area,
    double spacing,
    double low,
    double high,
    int range,
  ) {
    final widest = high * 1.25;
    for (
      var i = ((area.left - widest) / spacing).floor();
      i * spacing < area.right + widest;
      i++
    ) {
      double noise(int salt) => _noise(i, range, salt);
      final height = low + (high - low) * noise(6);
      _addPeak(
        rock,
        snow,
        Offset((i + 0.3 + 0.4 * noise(8)) * spacing, -height),
        height * (0.75 + 0.5 * noise(7)),
        [
          for (final side in const [-1, 1])
            (0.4 + 0.2 * noise(10 + side), 0.35 + 0.2 * noise(13 + side)),
        ],
        noise,
      );
    }
  }

  /// Adds a mountain to [rock] with its [peak] above the ground, as wide
  /// as twice [half] at its foot, with a shoulder down each flank (left,
  /// then right) placed as shares of [half] across and of its height down,
  /// and to [snow] a cap, shaped by [noise]: down each flank by its own
  /// depth, to a ragged line of two to five teeth of their own sizes.
  static void _addPeak(
    Path rock,
    Path snow,
    Offset peak,
    double half,
    List<(double, double)> shoulders,
    double Function(int salt) noise,
  ) {
    final height = -peak.dy;
    final [left, right] = [
      for (final (index, (across, down)) in shoulders.indexed)
        peak.translate((index * 2 - 1) * half * across, height * down),
    ];
    rock.addPolygon([
      Offset(peak.dx - half, 2),
      left,
      peak,
      right,
      Offset(peak.dx + half, 2),
    ], true);
    final depth = height * (0.22 + 0.12 * noise(15));
    final [capLeft, capRight] = [
      for (final (side, shoulder) in [left, right].indexed)
        Offset.lerp(
          peak,
          shoulder,
          math.min(
            depth * (0.7 + 0.6 * noise(16 + side)) / (shoulder.dy - peak.dy),
            0.95,
          ),
        )!,
    ];
    final teeth = 2 + (noise(18) * 4).floor();
    snow.addPolygon([
      peak,
      capLeft,
      for (var k = 1; k < teeth; k++)
        Offset.lerp(
          capLeft,
          capRight,
          (k + (noise(20 + k) - 0.5) * 0.6) / teeth,
        )!.translate(
          0,
          depth *
              (k.isOdd
                  ? 0.08 + 0.3 * noise(30 + k)
                  : -0.04 - 0.14 * noise(30 + k)),
        ),
      capRight,
    ], true);
  }

  /// A [flurry] of Christmas's snowflakes over [area]. Each row slides
  /// sideways by its own amount and each flake sits anywhere in its cell,
  /// at its own size and turn, so neither rows nor columns show; rows
  /// repeat after the flurry's period.
  void _paintFlurry(Canvas canvas, Rect area, int flurry, Color ink) {
    final (:cell, :size, :rows, :alpha, :fill, speed: _) = _flurries[flurry];
    final flakes = Path();
    for (
      var row = (area.top / cell).floor() - 1;
      row * cell < area.bottom + cell;
      row++
    ) {
      final seed = row % rows + flurry * 64;
      final shift = _noise(seed, 7, 9) * cell;
      for (
        var col = ((area.left - shift) / cell).floor() - 1;
        col * cell + shift < area.right + cell;
        col++
      ) {
        double noise(int salt) => _noise(col, seed, salt);
        if (noise(0) >= fill) continue;
        final radius = size * (1 - 0.45 * noise(1));
        final room = cell - 2 * (radius + 2);
        _addFlake(
          flakes,
          Offset(
            col * cell + shift + radius + 2 + noise(2) * room,
            row * cell + radius + 2 + noise(3) * room,
          ),
          radius,
          noise(4) * 2 - 1,
        );
      }
    }
    canvas.drawPath(
      flakes,
      Paint()
        ..color = _tone(ink, _tierAlphas.first * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = size < 10 ? 1.2 : 1.6
        ..strokeCap = StrokeCap.round,
    );
  }

  /// Adds a snowflake of [radius] at [center] to [flakes]: six arms, each
  /// forked partway out, at a [turn] from -1 to 1.
  static void _addFlake(
    Path flakes,
    Offset center,
    double radius,
    double turn,
  ) {
    for (var arm = 0; arm < 6; arm++) {
      final angle = (turn + arm * 2) * math.pi / 6;
      final tip = center + Offset.fromDirection(angle, radius);
      final fork = center + Offset.fromDirection(angle, radius * 0.55);
      flakes
        ..moveTo(center.dx, center.dy)
        ..lineTo(tip.dx, tip.dy);
      for (final side in const [-1, 1]) {
        final end =
            fork +
            Offset.fromDirection(angle + side * math.pi / 4, radius * 0.32);
        flakes
          ..moveTo(fork.dx, fork.dy)
          ..lineTo(end.dx, end.dy);
      }
    }
  }

  /// Tiny stars over [area] in the rows of their grid [from] one row [to]
  /// another (either open): mostly small and faint, a few larger ones
  /// glowing. In [ink], the accent unless given.
  void _paintGlints(
    Canvas canvas,
    Rect area,
    int? from, [
    int? to,
    Color? ink,
  ]) {
    final color = ink ?? theme.accent;
    final [bright, faint] = [Path(), Path()];
    _scatterStars(
      area,
      from,
      to,
      radiusOf: (size) => 2 + 3.5 * size * size,
      add: (size, center, radius) =>
          _addStar(size > 0.6 ? bright : faint, center, radius),
    );
    final medium = _tierAlphas[1];
    _glow(canvas, bright, color, medium * 1.4, 3);
    canvas
      ..drawPath(bright, Paint()..color = _tone(color, medium * 1.3))
      ..drawPath(faint, Paint()..color = _tone(color, medium * 0.8));
  }

  /// Half the span between the lights' hooks: a bulb hangs at every hook
  /// and every dip between them.
  static const _bulbGap = 37.0;

  /// String lights along the window's top edge over [area]: a wire sagging
  /// between hooks, sampled on a fixed grid, with the first [bulbs] glowing
  /// bulbs hanging from it, alternately accent and secondary, the other way
  /// round in [phase] 1.
  void _paintLights(Canvas canvas, Rect area, int bulbs, int phase) {
    const span = _bulbGap * 2;

    const sag = 9.0;
    Offset at(double x) =>
        Offset(x, 2 + sag * math.sin(math.pi * (x % span) / span));
    final start = math.max(0.0, ((area.left - 4) / 4).floor() * 4.0);
    final wire = Path()..moveTo(at(start).dx, at(start).dy);
    for (var x = start + 4; x < area.right + 8; x += 4) {
      wire.lineTo(at(x).dx, at(x).dy);
    }
    // The bulbs whose glow reaches the area, after the first gap.
    final sockets = Path();
    final lamps = [Path(), Path()];
    for (
      var bulb = math.max(1, ((area.left - 20) / _bulbGap).floor());
      bulb <= bulbs && bulb * _bulbGap < area.right + 20;
      bulb++
    ) {
      final hook = at(bulb * _bulbGap);
      sockets.addRect(
        Rect.fromCenter(center: hook.translate(0, 2), width: 4, height: 3),
      );
      lamps[(bulb + phase) % 2].addOval(
        Rect.fromCenter(center: hook.translate(0, 7), width: 6, height: 9),
      );
    }
    final [large, _, small] = _tierAlphas;
    canvas.drawPath(
      wire,
      Paint()
        ..color = _tone(theme.textPrimary, small * 2)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    canvas.drawPath(
      sockets,
      Paint()..color = _tone(theme.textPrimary, small * 3),
    );
    for (final (index, color) in [theme.accent, theme.secondary].indexed) {
      _glow(canvas, lamps[index], color, large * 1.4, 5);
      canvas.drawPath(lamps[index], Paint()..color = _tone(color, large * 2));
    }
  }

  // Shapes in units of their radius, y down.

  /// A bat with its wings spread, their lower edges scalloped.
  static const _bat = [
    (0.12, -0.28), (0.35, -0.39), (0.65, -0.59), (1.0, -0.39), //
    (0.86, 0.0), (0.74, -0.11), (0.6, 0.14), (0.46, 0.0), (0.3, 0.25),
    (0.14, 0.17), (0.0, 0.42), (-0.14, 0.17), (-0.3, 0.25), (-0.46, 0.0),
    (-0.6, 0.14), (-0.74, -0.11), (-0.86, 0.0), (-1.0, -0.39), //
    (-0.65, -0.59), (-0.35, -0.39), (-0.12, -0.28), (-0.1, -0.59),
    (-0.04, -0.36), (0.04, -0.36), (0.1, -0.59),
  ];

  /// A Christmas tree's three tiers and trunk, wound alike so they join.
  static const _tree = [
    [(0.0, -1.0), (0.42, -0.38), (-0.42, -0.38)],
    [(0.0, -0.66), (0.62, 0.12), (-0.62, 0.12)],
    [(0.0, -0.3), (0.82, 0.62), (-0.82, 0.62)],
    [(-0.14, 0.62), (0.14, 0.62), (0.14, 0.95), (-0.14, 0.95)],
  ];

  /// Adds a four-pointed star of [radius] at [center], its sides curving in.
  static void _addStar(Path path, Offset center, double radius) {
    final pinch = radius * 0.16;
    final tips = [
      center.translate(0, -radius),
      center.translate(radius, 0),
      center.translate(0, radius),
      center.translate(-radius, 0),
    ];
    final bends = [
      center.translate(pinch, -pinch),
      center.translate(pinch, pinch),
      center.translate(-pinch, pinch),
      center.translate(-pinch, -pinch),
    ];
    path.moveTo(tips[0].dx, tips[0].dy);
    for (var i = 0; i < 4; i++) {
      final tip = tips[(i + 1) % 4];
      path.quadraticBezierTo(bends[i].dx, bends[i].dy, tip.dx, tip.dy);
    }
    path.close();
  }

  /// A steady value in [0, 1) for grid cell ([x], [y]), one per [salt]: the
  /// same wherever and however much of the pattern an area draws.
  static double _noise(int x, int y, int salt) {
    var hash =
        (x * 0x27d4eb2d + y * 0x165667b1 + salt * 0x9e3779b1) & 0xffffffff;
    hash = ((hash ^ (hash >> 15)) * 0x85ebca6b) & 0xffffffff;
    hash = ((hash ^ (hash >> 13)) * 0xc2b2ae35) & 0xffffffff;
    return (hash ^ (hash >> 16)) / 0x100000000;
  }

  /// Fills each of [paths] with its accent, secondary or faint accent tone,
  /// so a page-sized area stays three draw calls.
  void _fillLayers(Canvas canvas, List<Path> paths, List<double> alphas) {
    final colors = [theme.accent, theme.secondary, theme.accent];
    for (var i = 0; i < 3; i++) {
      canvas.drawPath(paths[i], Paint()..color = _tone(colors[i], alphas[i]));
    }
  }

  /// Everything the drawing depends on.
  Record get _key => (
    preview,
    strength,
    angle,
    wave,
    theme.accent,
    theme.secondary,
    // Halloween's silk and glow and Christmas's wire follow it.
    theme.isDark,
    style,
  );

  /// What this draws, but not in which colors: what tinted layers' tiles
  /// depend on.
  Record get _shapes => (preview, strength, angle, wave, style);

  /// Whether this draws the same shapes as [other], only in other colors.
  bool sameShapes(BackgroundPatternPainter other) => _shapes == other._shapes;

  @override
  bool shouldRepaint(covariant BackgroundPatternPainter oldDelegate) =>
      oldDelegate._key != _key;
}
