/// Animated gradient bar widget - Performance optimized
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:unikm/providers/app_providers.dart';

import 'preview_card.dart';

import '../../core/settings/settings_model.dart';
import '../../core/theme/app_theme.dart';

/// Animated gradient bar with multiple animation styles.
/// Uses [Ticker] for frame-synced updates and [RepaintBoundary] for isolation.
class const AnimatedGradientBar({
  super.key,
  final AppThemeData? theme,
  final GradientAnimation animationStyle = GradientAnimation.scroll,
  final double height = 48.0,
  final double? width,
  final List<Color>? colors,
  final bool isVertical = false,
  final bool isPlaying = true,
  final bool autoPauseWhenNotVisible = false,
  final bool optimizeForPreview = false,
  final double maxFps = 60.0,
  final bool flipWaveForLeftVertical = false,
}) extends ConsumerStatefulWidget {
  this
    : assert(
        theme != null || colors != null,
        'Either theme or colors must be provided',
      ),
      assert(maxFps > 0, 'maxFps must be > 0');

  List<Color> get gradientColors => colors ?? [theme!.accent, theme!.secondary];

  @override
  ConsumerState<AnimatedGradientBar> createState() =>
      _AnimatedGradientBarState();
}

class _AnimatedGradientBarState extends ConsumerState<AnimatedGradientBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  final _elapsed = ValueNotifier<double>(0);
  bool _foreground = true;
  Duration _lastTime = Duration.zero;
  double _frameBudgetAccumulator = 0.0;
  double _unpublishedTime = 0.0;
  bool _onScreen = true;
  bool _visibilityWatched = false;
  double _speedMultiplier = 1.0;
  late bool _playing = ref.read(gradientAnimationPlayingProvider);
  _PoleMesh? _poleMesh;

  static const _speeds = {
    GradientAnimation.solid: 0.0, // No animation
    GradientAnimation.scroll: 0.25,
    GradientAnimation.pulse: 0.6,
    GradientAnimation.scanner: 0.25,
    GradientAnimation.heart: 0.4,
    GradientAnimation.barberPole: 0.28,
    GradientAnimation.wave: 0.35,
    // Its clock counts seconds.
    GradientAnimation.blobs: 1.0,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _ticker = createTicker(_onTick);
    ref.listenManual(gradientAnimationPlayingProvider, (_, playing) {
      _playing = playing;
      _syncTickerState();
    });
  }

  // Auto-pause checks the bar against the screen and its scroll view after
  // every frame, without asking for frames itself: whatever moves the bar on
  // or off screen draws frames, from scrolling and resizing to an ancestor
  // sliding it, like the navigation panel when it changes position. It does
  // not use VisibilityDetector: that never reports a bar mounted offscreen,
  // and inside the clipped preview cards it never reported them visible
  // either, so the eight previews in Settings > All animated unseen.
  void _watchVisibility() {
    if (!widget.autoPauseWhenNotVisible || _visibilityWatched) return;
    _visibilityWatched = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _visibilityWatched = false;
      if (!mounted) return;
      _checkVisibility();
      _watchVisibility();
    });
  }

  void _checkVisibility() {
    if (!widget.autoPauseWhenNotVisible) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    Rect globalRect(RenderBox box) => MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    var visibleArea = Offset.zero & MediaQuery.sizeOf(context);
    final scrollBox = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (scrollBox is RenderBox && scrollBox.attached && scrollBox.hasSize) {
      visibleArea = visibleArea.intersect(globalRect(scrollBox));
    }
    final onScreen = globalRect(box).overlaps(visibleArea);
    if (onScreen == _onScreen) return;
    _onScreen = onScreen;
    _syncTickerState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watchVisibility();
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant AnimatedGradientBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animationStyle != GradientAnimation.barberPole) {
      _poleMesh?.dispose();
      _poleMesh = null;
    }
    if (oldWidget.animationStyle != widget.animationStyle) {
      _lastTime = Duration.zero;
      _frameBudgetAccumulator = 0.0;
      _unpublishedTime = 0.0;
    }
    if (oldWidget.autoPauseWhenNotVisible != widget.autoPauseWhenNotVisible) {
      _watchVisibility();
    }
    if (oldWidget.isPlaying != widget.isPlaying ||
        oldWidget.autoPauseWhenNotVisible != widget.autoPauseWhenNotVisible ||
        oldWidget.maxFps != widget.maxFps ||
        oldWidget.animationStyle != widget.animationStyle) {
      _syncTickerState();
    }
  }

  void _onTick(Duration elapsed) {
    if (!_canAnimate) return;
    if (_lastTime == Duration.zero) {
      _lastTime = elapsed;
      return;
    }

    final dt = ((elapsed - _lastTime).inMicroseconds / 1000000.0).clamp(
      0.0,
      0.1,
    );
    _lastTime = elapsed;

    _frameBudgetAccumulator += dt;
    _unpublishedTime += dt;
    final frameInterval = 1.0 / widget.maxFps;
    // Keep fractional budget across frames so rounded 60 Hz ticks and faster
    // displays stay regular. Vsync timestamps jitter by microseconds, so a
    // frame up to 1 ms early still counts as on time.
    const roundingTolerance = 0.001;
    if (_frameBudgetAccumulator + roundingTolerance < frameInterval) return;
    final intervals =
        ((_frameBudgetAccumulator + roundingTolerance) / frameInterval).floor();
    _frameBudgetAccumulator = math.max(
      0.0,
      _frameBudgetAccumulator - intervals * frameInterval,
    );
    // Scheduling remainder is already represented in the published elapsed
    // time; track unpublished time separately to avoid advancing it twice.
    final steppedDt = _unpublishedTime;
    _unpublishedTime = 0.0;
    final speed = _speeds[widget.animationStyle] ?? 0.5;
    _elapsed.value += steppedDt * speed * _speedMultiplier;
  }

  bool get _canAnimate {
    final speed = _speeds[widget.animationStyle] ?? 0.0;
    final visible = !widget.autoPauseWhenNotVisible || _onScreen;
    final tickerMode = TickerMode.valuesOf(context);
    // "Remove animations" and Reduce Motion leave it on its first frame.
    return _foreground &&
        !MediaQuery.disableAnimationsOf(context) &&
        speed > 0.0 &&
        widget.isPlaying &&
        _playing &&
        visible &&
        tickerMode.enabled;
  }

  void _syncTickerState() {
    if (!mounted) return;

    if (_canAnimate) {
      if (!_ticker.isActive) {
        _lastTime = Duration.zero;
        _frameBudgetAccumulator = 0.0;
        _unpublishedTime = 0.0;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncTickerState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _elapsed.dispose();
    _poleMesh?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _speedMultiplier = ref.watch(gradientAnimationSpeedProvider).multiplier;
    // Rebuilds for willChange; the listener in initState runs the ticker.
    ref.watch(gradientAnimationPlayingProvider);
    var colors = widget.gradientColors;
    final swap = ref.watch(swapGradientColorsProvider);
    final curved = ref.watch(curvedPoleStripesProvider);
    if (swap && colors.length >= 2) {
      colors = [colors[1], colors[0], ...colors.skip(2)];
    }

    final primary = colors.isNotEmpty ? colors[0] : Colors.blue;
    final accent = colors.length > 1 ? colors[1] : primary;
    final bg = widget.theme?.surface ?? Colors.black;

    final vertical = widget.isVertical;
    return RepaintBoundary(
      child: LayoutBuilder(
        // [height] is the bar's thickness: across a vertical bar, which
        // otherwise fills the height it is given.
        builder: (_, c) => SizedBox(
          width:
              widget.width ??
              (c.maxWidth.isFinite
                  ? c.maxWidth
                  : (vertical ? widget.height : null)),
          height: !vertical
              ? widget.height
              : (c.maxHeight.isFinite ? c.maxHeight : widget.height),
          child: _painter(primary, accent, bg, vertical, curved),
        ),
      ),
    );
  }

  Widget _painter(Color p, Color a, Color bg, bool v, bool curved) {
    if (widget.animationStyle == GradientAnimation.barberPole &&
        (_poleMesh == null ||
            !_poleMesh!.matches(p, a, widget.optimizeForPreview, curved))) {
      _poleMesh?.dispose();
      _poleMesh = _PoleMesh(p, a, widget.optimizeForPreview, curved);
    }
    return CustomPaint(
      painter: _GradientPainter(
        _elapsed,
        widget.animationStyle,
        p,
        a,
        bg,
        v,
        widget.optimizeForPreview,
        widget.flipWaveForLeftVertical,
        _poleMesh,
        MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
      ),
      isComplex: widget.animationStyle != GradientAnimation.solid,
      willChange:
          widget.animationStyle != GradientAnimation.solid &&
          widget.isPlaying &&
          _playing,
    );
  }
}

class _GradientPainter(
  final ValueNotifier<double> animation,
  final GradientAnimation style,
  final Color primary,
  final Color accent,
  final Color bg,
  final bool vert,
  final bool lightweight,
  final bool flipWaveForLeftVertical,
  final _PoleMesh? poleMesh,
  final double pixelRatio,
) extends CustomPainter {
  this : super(repaint: animation);

  double get progress => animation.value;
  final _paint = Paint()..isAntiAlias = false;

  // Heart and Scanner share the exact same translucent resting color.
  late final _restingColor = accent.withValues(alpha: 0.2);

  // Wave reveals the surrounding background through its gaps.
  late final _translucentBackground = Paint()
    ..color = bg.withValues(alpha: 0.52);

  // The blobs lie on the second color, which shows as a blob of its own
  // in the wide gaps left for it.
  late final _blobBase = Paint()..color = accent;

  /// A blob's colors: solid, and clear at its rim, where a physical
  /// pixel blends it into what lies under it. Blobs come in the first color
  /// and in the two mixed half and half.
  late final _blobColors = [
    for (final color in [primary, Color.lerp(primary, accent, 0.5)!])
      (color.toARGB32(), color.withValues(alpha: 0).toARGB32()),
  ];

  /// What each place along a Blobs bar holds, repeating: a blob of the first
  /// color, a mixed one, a gap (null) where the second color shows through
  /// as a blob of its own, and another mixed one.
  static const _blobRun = [0, 1, null, 1];

  /// The same number in 0 to 1 for the same three, so each blob's place, size
  /// and wobble follow from its slot alone, and so a still bar, a rebuilt
  /// painter and a resized one agree.
  static double _random(int a, int b, int salt) {
    var hash = a * 0x27d4eb2d ^ b * 0x165667b1 ^ salt * 0x7f4a7c15;
    hash = (hash ^ (hash >>> 15)) * 0x85ebca6b;
    hash = (hash ^ (hash >>> 13)) * 0xc2b2ae35;
    hash ^= hash >>> 16;
    return (hash & 0xffffff) / 0x1000000;
  }

  /// The Barber Pole's turn length along a bar [thickness] across.
  static double _polePitch(double thickness) => math.max(thickness * 2.4, 28.0);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;

    switch (style) {
      case GradientAnimation.solid:
        _solid(canvas, rect);
      case GradientAnimation.scroll:
        _scroll(canvas, rect);
      case GradientAnimation.pulse:
        _pulse(canvas, rect);
      case GradientAnimation.scanner:
        _scanner(canvas, rect);
      case GradientAnimation.heart:
        _heart(canvas, rect);
      case GradientAnimation.barberPole:
        _barberPole(canvas, rect);
      case GradientAnimation.wave:
        _wave(canvas, rect);
      case GradientAnimation.blobs:
        _blobs(canvas, rect);
    }
  }

  void _solid(Canvas c, Rect r) {
    // True solid color - just the primary color, no gradient
    _paint.shader = null;
    _paint.color = primary;
    c.drawRect(r, _paint);
  }

  void _scroll(Canvas c, Rect r) {
    final p = progress % 1.0;
    final len = vert ? r.height : r.width;
    // Remove the background bands so the scroll only transitions between
    // `primary` and `accent`. Keep TileMode.repeated so the motion remains
    // continuous.
    _paint.shader = ui.Gradient.linear(
      vert ? Offset(0, len * (-1 + p * 2)) : Offset(len * (-1 + p * 2), 0),
      vert ? Offset(0, len * (1 + p * 2)) : Offset(len * (1 + p * 2), 0),
      [primary, accent, primary],
      [0.0, 0.5, 1.0],
      TileMode.repeated,
    );
    c.drawRect(r, _paint);
  }

  void _pulse(Canvas c, Rect r) {
    // Pulse should start from a true "off" state, then rise to a peak and
    // return to off before the idle pause. Use a cosine-based hump so
    // activeT==0 maps to alpha==minAlpha.
    // Active for 1, then idle for half as long.
    const period = 1.5;
    final t = progress % period;

    // Minimum visible alpha when "off". Set to 0.0 for fully off start.
    const double minAlpha = 0.2;
    // Idle shows the resting (off) alpha. The active portion uses
    // (1 - cos(2πt)) / 2: a single symmetric hump from 0 up to 1 and back.
    final alpha = t >= 1.0
        ? minAlpha
        : minAlpha + (1.0 - math.cos(t * math.pi * 2)) / 2.0 * (1.0 - minAlpha);

    _paint.shader = ui.Gradient.linear(
      Offset.zero,
      vert ? Offset(0, r.height) : Offset(r.width, 0),
      // Flipped: ends use accent, center uses primary
      [_alpha(accent, alpha), _alpha(primary, alpha), _alpha(accent, alpha)],
      [0.0, 0.5, 1.0],
    );
    c.drawRect(r, _paint);
  }

  // Scanner effect — single integrated profile: a 20px primary front band
  // followed by a smooth trailing glow. Center travels off-screen so the
  // effect enters/exits gradually.
  void _scanner(Canvas c, Rect r) {
    _paint.shader = null;
    _paint.color = _restingColor;
    c.drawRect(r, _paint);
    // Shader colors carry their own alpha; do not multiply the beam by the
    // resting background's opacity.
    _paint.color = Colors.white;

    final len = vert ? r.height : r.width;
    if (len <= 0) return;

    // Movement timing
    const double speedMult = 1.5;
    final double cycle = (progress * speedMult) % 2.0;
    final bool movingRight = cycle < 1.0;
    final double halfCycle = movingRight ? cycle : (cycle - 1.0);

    // Per-direction phase: pause (invisible) -> move -> fade-out.
    // This adds a small delay before each outbound/return sweep.
    const pauseFrac = 0.22;
    const moveFrac = 0.62;
    const fadeFrac = 1.0 - pauseFrac - moveFrac;

    double phasePos;
    double amplitude;
    if (halfCycle < pauseFrac) {
      phasePos = 0.0;
      amplitude = 0.0;
    } else if (halfCycle < pauseFrac + moveFrac) {
      phasePos = (halfCycle - pauseFrac) / moveFrac;
      amplitude = 1.0;
    } else {
      phasePos = 1.0;
      final fadeProgress = (halfCycle - pauseFrac - moveFrac) / fadeFrac;
      amplitude = (1.0 - fadeProgress).clamp(0.0, 1.0);
    }

    if (amplitude <= 0.01) return;

    // Overshoot so center can be off-screen and enter smoothly
    const double overshoot = 0.15;
    final double extendedRange = 1.0 + 2.0 * overshoot;
    final double basePos = (phasePos * extendedRange) - overshoot;
    final double renderPos = movingRight
        ? basePos
        : (1.0 + overshoot) - (phasePos * extendedRange);

    // Compact sampled profile avoids edge clamping artifacts and keeps tail
    // correctly on the trailing side when direction flips.
    final frontBand = (20.0 / len).clamp(0.0, 0.45);
    // The head fades in over a few pixels, never a hard step: scaled or
    // filtered, a hard step shows a dark fringe ahead of the beam.
    final frontFeather = (8.0 / len).clamp(0.0, 0.2);
    final trailLen = (0.95 * (0.65 + 0.35 * amplitude)).clamp(0.10, 1.0);
    final headCore = (2.0 / len).clamp(0.002, 0.03);
    final trailCore = (trailLen - frontBand).clamp(0.001, 1.0);
    final center = renderPos;
    final dir = movingRight ? 1.0 : -1.0;

    double smooth01(double x) {
      final t = x.clamp(0.0, 1.0);
      return t * t * (3.0 - 2.0 * t);
    }

    final samples = lightweight
        ? (len.clamp(36.0, 72.0) + (amplitude > 0.7 ? 8.0 : 0.0)).round()
        : (len.clamp(96.0, 168.0) + (amplitude > 0.7 ? 20.0 : 0.0)).round();
    final stops = <double>[];
    final colors = <Color>[];
    // Even samples are several pixels apart, wider than the head, so the
    // head and its fade get stops of their own.
    final positions = <double>{
      for (int i = 0; i <= samples; i++) i / samples,
      center - dir * headCore,
      for (int i = 0; i <= 4; i++)
        center + dir * (headCore + i / 4 * frontFeather),
    }.where((t) => t >= 0.0 && t <= 1.0).toList()..sort();
    for (final t in positions) {
      final signed = (t - center) * dir; // >0 ahead, <0 behind
      final ahead = signed > 0.0 ? signed : 0.0;
      final behind = signed < 0.0 ? -signed : 0.0;

      double intensity = 0.0;
      double mix = 0.0;

      if (signed.abs() <= headCore) {
        intensity = 1.0;
        mix = 0.0;
      } else if (behind > headCore && behind <= frontBand) {
        intensity = 1.0;
        mix = 0.0;
      } else if (behind > frontBand && behind <= trailLen) {
        final u = ((behind - frontBand) / trailCore).clamp(0.0, 1.0);
        final decay = math.exp(-3.2 * u * u);
        final endFade = 1.0 - smooth01(u);
        intensity = (decay * endFade).clamp(0.0, 1.0);
        mix = math.pow(u, 0.72).toDouble();
      } else if (ahead > headCore && ahead <= headCore + frontFeather) {
        intensity = 1.0 - smooth01((ahead - headCore) / frontFeather);
      }

      final alpha = (intensity * amplitude).clamp(0.0, 1.0);
      final color = Color.lerp(primary, accent, mix) ?? primary;
      stops.add(t);
      colors.add(color.withValues(alpha: alpha));
    }

    _paint.shader = ui.Gradient.linear(
      Offset.zero,
      vert ? Offset(0, len) : Offset(len, 0),
      colors,
      stops,
    );
    c.drawRect(r, _paint);
  }

  // Heart: expands from middle, fills quickly, contracts, dissipates
  void _heart(Canvas c, Rect r) {
    // Sonnet-style heart: center glow that breathes, with dim ends.
    final len = vert ? r.height : r.width;
    if (len <= 0) return;

    // phase 0..1 where 0 is trough (dim) and 1 is peak (bright)
    final phase = progress * math.pi * 2.0;
    // Smoother wave: (sin + 1)/2 is standard 0..1 sine.
    // Pow(2.5) makes the "beat" (peak) sharper and the "rest" (trough) flatter and wider.
    final raw = (math.sin(phase) + 1.0) / 2.0;
    final p = math.pow(raw, 2.5).toDouble();

    // Middle color remains the primary
    final mid = primary;

    // Dim ends share Scanner's translucent resting color.
    final baseEndDim = _restingColor;

    // Radius grows with phase: expands at peak, contracts at rest
    final radius = (0.05 + p * 1.2).clamp(0.01, 1.5);

    final colors = <Color>[];
    final stops = <double>[];
    final samples = lightweight ? 20 : 32;
    for (int i = 0; i <= samples; i++) {
      final t = i / samples;
      final dist = (t - 0.5).abs() / 0.5; // 0..1 (0 at center, 1 at edges)

      double intensity;
      if (radius <= 0) {
        intensity = 0.0;
      } else {
        // Calculate glow falloff from center
        // 1.0 at center, drops to 0 at radius
        final rawInt = 1.0 - (dist / radius);
        intensity = rawInt.clamp(0.0, 1.0);

        // Smoothstep for softer edges
        intensity = intensity * intensity * (3 - 2 * intensity);

        // Modulate intensity by the beat pulse `p`.
        // At rest (p=0), intensity becomes 0, blending fully to baseEndDim (off color).
        intensity *= p;
      }

      // Interpolate between the dim background and the bright middle
      final col = Color.lerp(baseEndDim, mid, intensity) ?? baseEndDim;
      colors.add(col);
      stops.add(t);
    }

    _paint.shader = ui.Gradient.linear(
      vert ? Offset(0, -len) : Offset(-len, 0),
      Offset.zero,
      colors,
      stops,
      TileMode.mirror,
    );
    c.drawRect(r, _paint);
  }

  void _blobs(Canvas c, Rect r) {
    c.save();
    c.clipRect(r);
    _paintOriented(c, r, (canvas, size) {
      canvas.drawRect(Offset.zero & size, _blobBase);
      final vertices = _blobMesh(size);
      canvas.drawVertices(vertices, BlendMode.dst, _paint);
      vertices.dispose();
    });
    c.restore();
  }

  /// Every blob, as one mesh: a fan from each blob's middle through
  /// its rings.
  ui.Vertices _blobMesh(Size size) {
    final thickness = size.height;
    // Places laid end to end from the bar's start, so a longer bar shows
    // more of them rather than moving them. An effect card, short for its
    // thickness, uses narrower places so several fit on it.
    final unit = lightweight ? math.min(thickness, size.width / 5) : thickness;
    final segments = lightweight ? 32 : 56;
    final time = progress;
    // Each place's own width: a blob's, or a gap's, wide enough that the
    // second color still shows as a blob once its neighbors bulge into it.
    double widthOf(int i) =>
        unit *
        (_blobRun[i % 4] == null
            ? 1.7 + 0.7 * _random(i, 0, 1)
            : 1.3 + 0.9 * _random(i, 0, 1));
    // Out each way from the start, past both ends for blobs that spill in.
    final places = <(int, double, double)>[];
    var edge = 0.0;
    for (var i = 0; edge < size.width + unit * 3; i++) {
      places.add((i, edge, widthOf(i)));
      edge += widthOf(i);
    }
    edge = 0;
    for (var i = -1; edge > -unit * 3; i--) {
      edge -= widthOf(i);
      places.add((i, edge, widthOf(i)));
    }
    // Only the blobs, and of those only the ones that reach into the bar.
    places.removeWhere((place) {
      final (i, start, width) = place;
      final reach = width * 0.65 * _blobReach;
      return _blobRun[i % 4] == null ||
          start + width / 2 + reach < 0 ||
          start + width / 2 - reach > size.width;
    });
    // Each blob lies at its own depth, so where neighbors overlap, either may
    // be on top and their edges curve either way.
    double depth(int i) => _random(i, 0, 40);
    places.sort((a, b) => depth(a.$1).compareTo(depth(b.$1)));
    final circle = _blobCircles[segments] ??= _blobCircle(segments);
    final waves = Float64List(_blobWaves.length * 2);
    final each = 1 + segments * 2;
    final points = Float32List(places.length * each * 2);
    final colors = Int32List(places.length * each);
    final triangles = Uint16List(places.length * segments * 9);
    var point = 0;
    var color = 0;
    var triangle = 0;
    for (final (i, start, width) in places) {
      final (solid, clear) = _blobColors[_blobRun[i % 4]!];
      final x = start + width / 2;
      final y = thickness * (0.4 + 0.2 * _random(i, 0, 6));
      // Wider than its place, so neighbors overlap enough to cover the bar
      // from edge to edge; on a card, tall enough to as well.
      final across = width * 0.65;
      final tall = math.max(across, thickness * 0.62);
      // About one physical pixel across the rim, blending its edge.
      final rim = math.min(0.3, 1 / (pixelRatio * across));
      // A few slow waves around the rim, each drifting its own way, keep
      // the outline from settling into a circle. Each wave's sine at a step
      // is its sine and cosine there, weighted by its phase's.
      for (var wave = 0; wave < _blobWaves.length; wave++) {
        final (harmonic, depth) = _blobWaves[wave];
        final phase =
            _random(i, 0, 8 + harmonic) * math.pi * 2 +
            time *
                (0.5 + 0.6 * _random(i, 0, 16 + harmonic)) *
                (_random(i, 0, 24 + harmonic) < 0.5 ? -1 : 1);
        waves[wave * 2] = depth * math.cos(phase);
        waves[wave * 2 + 1] = depth * math.sin(phase);
      }
      final middle = point ~/ 2;
      points[point++] = x;
      points[point++] = y;
      colors[color++] = solid;
      for (var segment = 0; segment < segments; segment++) {
        final at = segment * circle.stride;
        var reach = 1.0;
        for (var wave = 0; wave < _blobWaves.length; wave++) {
          reach +=
              circle.table[at + 2 + wave * 2] * waves[wave * 2] +
              circle.table[at + 3 + wave * 2] * waves[wave * 2 + 1];
        }
        final dx = circle.table[at] * across * reach;
        final dy = circle.table[at + 1] * tall * reach;
        points[point++] = x + dx * (1 - rim);
        points[point++] = y + dy * (1 - rim);
        points[point++] = x + dx;
        points[point++] = y + dy;
        colors[color++] = solid;
        colors[color++] = clear;
      }
      for (var segment = 0; segment < segments; segment++) {
        final here = middle + 1 + segment * 2;
        final next = middle + 1 + (segment + 1) % segments * 2;
        triangles
          ..[triangle++] = middle
          ..[triangle++] = here
          ..[triangle++] = next
          ..[triangle++] = here
          ..[triangle++] = next
          ..[triangle++] = here + 1
          ..[triangle++] = next
          ..[triangle++] = next + 1
          ..[triangle++] = here + 1;
      }
    }
    return ui.Vertices.raw(
      ui.VertexMode.triangles,
      points,
      colors: colors,
      indices: triangles,
    );
  }

  /// The waves around each blob's rim: how often each goes round, and how
  /// far in and out it pushes the rim.
  static const _blobWaves = [(2, 0.08), (3, 0.06), (5, 0.03)];

  /// How far a blob's rim can reach, for its widest width.
  static final _blobReach =
      1 + _blobWaves.fold(0.0, (sum, wave) => sum + wave.$2);

  /// Each step around a blob: its cosine and sine, then the sine and cosine
  /// of each wave there, worked out once for each number of steps.
  static final _blobCircles = <int, ({Float64List table, int stride})>{};

  static ({Float64List table, int stride}) _blobCircle(int segments) {
    final stride = 2 + _blobWaves.length * 2;
    final table = Float64List(segments * stride);
    for (var segment = 0; segment < segments; segment++) {
      final angle = segment / segments * math.pi * 2;
      final at = segment * stride;
      table[at] = math.cos(angle);
      table[at + 1] = math.sin(angle);
      for (var wave = 0; wave < _blobWaves.length; wave++) {
        final harmonic = _blobWaves[wave].$1;
        table[at + 2 + wave * 2] = math.sin(harmonic * angle);
        table[at + 3 + wave * 2] = math.cos(harmonic * angle);
      }
    }
    return (table: table, stride: stride);
  }

  void _barberPole(Canvas c, Rect r) {
    final mesh = poleMesh;
    if (mesh == null) return;
    c.save();
    c.clipRect(r);
    _paintOriented(c, r, (canvas, size) {
      // A rotating cylindrical helix projects to a longitudinal phase shift.
      // The cached stripe edges and ridge lighting supply its 3D depth.
      final pitch = _polePitch(size.height);
      canvas.scale(pitch, size.height);
      final phase = progress % 1.0;
      canvas.translate(phase, 0);
      final vertices = mesh.verticesFor(pitch, size.height, pixelRatio);
      // Repeat the cached geometry at its original pitch, clipping overscan
      // where tiles meet so their edge shading is painted only once.
      for (
        var start = 0.0;
        start < size.width / pitch;
        start += _PoleMesh.turns
      ) {
        canvas.save();
        canvas.clipRect(
          Rect.fromLTWH(start - phase, 0, _PoleMesh.turns.toDouble(), 1),
          doAntiAlias: false,
        );
        canvas.translate(start, 0);
        canvas.drawVertices(vertices, BlendMode.dst, _paint);
        canvas.restore();
      }
    });
    c.restore();
  }

  void _wave(Canvas c, Rect r) {
    _paintOriented(c, r, (canvas, size) {
      if (vert && flipWaveForLeftVertical) {
        canvas.translate(size.width, size.height);
        canvas.rotate(math.pi);
      }

      canvas.drawRect(Offset.zero & size, _translucentBackground);

      final layerColors = <Color>[
        accent.withValues(alpha: 0.72),
        Color.lerp(primary, accent, 0.45)!.withValues(alpha: 0.62),
        primary.withValues(alpha: 0.55),
      ];
      final baseHeights = <double>[0.48, 0.62, 0.78];
      final xDrift = <double>[0.05, 0.09, 0.14];
      final yDrift = <double>[0.05, 0.07, 0.10];
      final frequencies = <double>[2.25, 1.85, 1.4];
      final secondaryFrequencies = <double>[4.3, 3.6, 2.9];
      final phases = <double>[3.4, 2.1, 0.9];

      for (var layerIndex = 0; layerIndex < layerColors.length; layerIndex++) {
        _drawWaveLayer(
          canvas,
          size,
          color: layerColors[layerIndex],
          baseHeightFactor: baseHeights[layerIndex],
          amplitude: math.max(size.height * (0.24 - (layerIndex * 0.03)), 1.0),
          secondaryAmplitude: math.max(
            size.height * (0.08 - (layerIndex * 0.01)),
            0.45,
          ),
          xDriftFactor: xDrift[layerIndex],
          yDriftFactor: yDrift[layerIndex],
          frequency: frequencies[layerIndex],
          secondaryFrequency: secondaryFrequencies[layerIndex],
          phase: phases[layerIndex],
        );
      }
    });
  }

  void _paintOriented(
    Canvas canvas,
    Rect rect,
    void Function(Canvas, Size) painter,
  ) {
    if (!vert) {
      painter(canvas, rect.size);
      return;
    }

    canvas.save();
    canvas.translate(0, rect.height);
    canvas.rotate(-math.pi / 2);
    painter(canvas, Size(rect.height, rect.width));
    canvas.restore();
  }

  void _drawWaveLayer(
    Canvas canvas,
    Size size, {
    required Color color,
    required double baseHeightFactor,
    required double amplitude,
    required double secondaryAmplitude,
    required double xDriftFactor,
    required double yDriftFactor,
    required double frequency,
    required double secondaryFrequency,
    required double phase,
  }) {
    final path = Path();
    // Keep wavelength, drift and sampling anchored to the cross axis.
    // Changing the length only adds or removes samples of the same curve.
    final span = math.max(size.height * 8, 160.0);
    final overscan = span * 0.18;
    final xDrift = math.sin((progress * 1.4) + phase) * (span * xDriftFactor);
    final yDrift =
        math.cos((progress * 1.1) + (phase * 1.7)) *
        (size.height * yDriftFactor);
    final baseY = (size.height * baseHeightFactor) + yDrift;
    final step = math.max(span / (lightweight ? 18 : 28), 6.0);

    final crestPath = Path();
    var started = false;
    path.moveTo(-overscan, size.height * 1.18);
    for (double x = -overscan; x <= size.width + overscan; x += step) {
      final t = (x + xDrift) / span;
      final wave = math.sin(
        (t * frequency * math.pi * 2) + (progress * 2.3) + phase,
      );
      final detail = math.sin(
        (t * secondaryFrequency * math.pi * 2) -
            (progress * 3.1) +
            (phase * 0.65),
      );
      final y = baseY + (wave * amplitude) + (detail * secondaryAmplitude);
      path.lineTo(x, y.clamp(-size.height * 0.35, size.height * 1.12));
      if (!started) {
        crestPath.moveTo(x, y);
        started = true;
      } else {
        crestPath.lineTo(x, y);
      }
    }
    path.lineTo(size.width + overscan, size.height * 1.18);
    path.close();

    final fillPaint = Paint()
      ..isAntiAlias = true
      ..color = color;
    canvas.drawPath(path, fillPaint);

    final crestPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = color.withValues(alpha: color.a * 0.42);
    canvas.drawPath(crestPath, crestPaint);
  }

  Color _alpha(Color c, double a) => c.withValues(alpha: a.clamp(0.0, 1.0));

  @override
  bool shouldRepaint(covariant _GradientPainter old) =>
      old.progress != progress ||
      old.style != style ||
      old.vert != vert ||
      old.primary != primary ||
      old.accent != accent ||
      old.bg != bg ||
      old.lightweight != lightweight ||
      old.pixelRatio != pixelRatio ||
      old.flipWaveForLeftVertical != flipWaveForLeftVertical;
}

/// The Barber Pole's two ribbons: fixed, shared projection geometry with a
/// palette-specific native mesh. State owns the native resource so theme
/// changes and unmounting release it.
class _PoleMesh(
  final Color primary,
  final Color accent,
  final bool lightweight,

  /// Whether the stripes curve as a turning pole shows them, or run
  /// straight.
  final bool curved,
) {
  this {
    _source = _geometries[(lightweight, curved)] ??= lightweight
        ? _PoleGeometry(12, _previewStops, curved: curved)
        : _PoleGeometry(20, _stops, curved: curved);
    _colors = Int32List(_source.shading.length);
    final seamColor = Color.lerp(primary, accent, 0.5)!;
    for (var i = 0; i < _colors.length; i++) {
      final (usePrimary, highlight, shadow, seam) = _source.shading[i];
      final base = seam ? seamColor : (usePrimary ? primary : accent);
      final lit = Color.lerp(base, Colors.white, highlight)!;
      _colors[i] = Color.lerp(lit, Colors.black, shadow)!.toARGB32();
    }
  }

  static const turns = 6;
  // Stops crowd toward each edge, where the crease between the ribbons
  // shades over a few pixels.
  static const _stops = <double>[
    0,
    0,
    .015,
    .04,
    .08,
    .15,
    .3,
    .45,
    .7,
    .85,
    .92,
    .96,
    .985,
    1,
    1,
  ];
  static const _previewStops = <double>[0, 0, .03, .1, .45, .9, .97, 1, 1];

  /// Each geometry, by lightness and stripe shape. None depends on the
  /// colors, so a theme change only recolors it.
  static final _geometries = <(bool, bool), _PoleGeometry>{};
  late final _PoleGeometry _source;
  late final Int32List _colors;
  ui.Vertices? _vertices;
  (double, double, double)? _scale;

  ui.Vertices verticesFor(double pitch, double height, double pixelRatio) {
    // About one physical pixel normal to each curved edge. Only resizing or
    // a DPI change adjusts geometry; rotation keeps the same native mesh.
    final scale = (pitch, height, pixelRatio);
    if (_vertices == null || _scale != scale) {
      final positions = Float32List.fromList(_source.positions);
      final feathers = [
        for (final slope in _source.edgeSlopes)
          (0.65 *
                  math.sqrt(1 + math.pow(slope * pitch / height, 2)) /
                  (pitch * pixelRatio))
              .clamp(0.0, 0.12),
      ];
      for (final (offset, weight, row) in _source.edgeInsets) {
        positions[offset] += weight * feathers[row];
      }
      _vertices?.dispose();
      _vertices = ui.Vertices.raw(
        ui.VertexMode.triangles,
        positions,
        colors: _colors,
        indices: _source.indices,
      );
      _scale = scale;
    }
    return _vertices!;
  }

  bool matches(Color p, Color a, bool preview, bool curve) =>
      primary == p && accent == a && lightweight == preview && curved == curve;

  void dispose() {
    _vertices?.dispose();
    _vertices = null;
  }
}

/// Two ribbons wound around a pole, [rows] high from its top to its bottom,
/// with columns across each ribbon at [ridgeStops]. [curved] edges follow
/// the projection of a helix on a cylinder; straight ones join the same
/// ends.
class _PoleGeometry(int rows, List<double> ridgeStops, {required bool curved}) {
  /// How quickly the crease fades into a ribbon, as a share of its width.
  static const _crease = .035;

  this {
    final points = <double>[];
    final triangles = <int>[];
    final shades = <(bool, double, double, bool)>[];
    final insets = <(int, double, int)>[];
    edgeSlopes = List.generate(rows + 1, (row) {
      if (!curved) return .5;
      final angle = -math.pi / 2 + row / rows * math.pi;
      final facing = math.max(math.cos(angle), math.sin(math.pi / (rows * 2)));
      return 1 / (math.pi * facing);
    }, growable: false);
    // Two leading turns cover the phase shift plus the projected helix bow.
    // One leading turn leaves the left edge uncovered near the cycle's end.
    for (var turn = -2; turn <= _PoleMesh.turns + 1; turn++) {
      for (var ribbon = 0; ribbon < 2; ribbon++) {
        final start = shades.length;
        for (var row = 0; row <= rows; row++) {
          final angle = -math.pi / 2 + row / rows * math.pi;
          final facing = math.cos(angle).clamp(0.0, 1.0);
          final y = (math.sin(angle) + 1) * 0.5;
          for (var column = 0; column < ridgeStops.length; column++) {
            final ridge = ridgeStops[column];
            if (column > 0 && column < ridgeStops.length - 1) {
              // Keep the inner ridge points ordered as the edge fringe widens
              // near the cylinder's ends, where its projected slope is steep.
              insets.add((points.length, 1 - ridge * 2, row));
            }
            // Half a turn from the top to the bottom, either way.
            final slant = curved ? angle / (math.pi * 2) : (y - .5) * .5;
            final x = turn + ribbon * .5 + ridge * .5 + slant;
            points.addAll([x, y]);
            final raised = math.sin(ridge * math.pi);
            // A soft sheen along each ribbon's crown, and a faint narrow
            // crease where the ribbons meet, which sets them apart in depth.
            final crease = math.exp(-math.min(ridge, 1 - ridge) / _crease);
            final highlight = raised * raised * facing * .12;
            final shadow = (1 - facing) * .38 + crease * .08;
            final seam = column == 0 || column == ridgeStops.length - 1;
            shades.add((ribbon == 0, highlight, shadow, seam));
          }
        }
        final columns = ridgeStops.length;
        for (var row = 0; row < rows; row++) {
          for (var column = 0; column < columns - 1; column++) {
            final a = start + row * columns + column;
            final b = a + columns;
            triangles.addAll([a, a + 1, b, a + 1, b + 1, b]);
          }
        }
      }
    }
    positions = Float32List.fromList(points);
    indices = Uint16List.fromList(triangles);
    shading = shades;
    edgeInsets = insets;
  }

  late final Float32List positions;
  late final Uint16List indices;
  late final List<(bool, double, double, bool)> shading;
  late final List<(int, double, int)> edgeInsets;
  late final List<double> edgeSlopes;
}

/// Preview widget for gradient effects in settings
class const GradientEffectPreview({
  super.key,
  required final GradientAnimation effect,
  final bool isSelected = false,
  final VoidCallback? onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PreviewCard(
    name: effect.displayName,
    isSelected: isSelected,
    onTap: onTap,
    backgroundBuilder: (context, _) => Stack(
      children: [
        // base surface and animated gradient
        Container(color: context.appTheme.surface),
        Positioned.fill(
          child: AnimatedGradientBar(
            theme: context.appTheme,
            animationStyle: effect,
            autoPauseWhenNotVisible: true,
            optimizeForPreview: true,
          ),
        ),
      ],
    ),
  );
}
