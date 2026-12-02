import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// A center-out notification wave that tints the surface and foreground together.
class const ButtonNotificationPulse({
  super.key,
  required final bool enabled,
  required final Color color,
  required final BorderRadius borderRadius,
  required final Widget child,
}) extends StatefulWidget {
  @override
  State<ButtonNotificationPulse> createState() =>
      _ButtonNotificationPulseState();
}

class _ButtonNotificationPulseState extends State<ButtonNotificationPulse>
    implements TickerProvider {
  AnimationController? _controller;
  Ticker? _ticker;
  bool _reducedMotion = false;

  /// The rest of each cycle, after the wave has faded: the ticker is muted,
  /// so no frames are drawn, while its clock runs on, so the next wave
  /// starts on time.
  Timer? _rest;

  @override
  Ticker createTicker(TickerCallback onTick) => _ticker = Ticker(onTick);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant ButtonNotificationPulse oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    if (widget.enabled &&
        !_reducedMotion &&
        TickerMode.valuesOf(context).enabled) {
      final controller = _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 2500),
      )..addListener(_restAfterWave);
      if (!controller.isAnimating) controller.repeat();
    } else {
      _rest?.cancel();
      _ticker?.muted = false;
      _controller?.stop();
      _controller?.value = 0;
    }
  }

  void _restAfterWave() {
    final controller = _controller!;
    if (controller.value < _PulseDecoration.visibleUntil || _ticker!.muted) {
      return;
    }
    _ticker!.muted = true;
    _rest = Timer(
      controller.duration! * (1 - controller.value),
      () => _ticker?.muted = false,
    );
  }

  @override
  void dispose() {
    _rest?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final decoration = _PulseDecoration(
      progress: _controller ?? const AlwaysStoppedAnimation(0.0),
      color: widget.color,
      borderRadius: widget.borderRadius,
      reducedMotion: _reducedMotion,
    );
    return Ink(
      decoration: decoration,
      child: _PulseContent(decoration: decoration, child: widget.child),
    );
  }
}

class const _PulseDecoration({
  required final Animation<double> progress,
  required final Color color,
  required final BorderRadius borderRadius,
  required final bool reducedMotion,
}) extends Decoration {
  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _PulsePainter(this, onChanged);

  /// The part of its cycle in which a wave shows.
  static const visibleUntil = 0.54;

  double get opacity {
    if (reducedMotion) return 1;
    if (progress.value >= visibleUntil) return 0;
    // Expand for 900 ms, fade for 450 ms, then rest until the 2.5-second repeat.
    final phase = progress.value / 0.36;
    return (phase / 0.1).clamp(0.0, 1.0) *
        (1 - Curves.easeOut.transform(((phase - 1) / 0.5).clamp(0.0, 1.0)));
  }

  void paint(Canvas canvas, Rect bounds, {bool foreground = false}) {
    final strength = opacity;
    if (strength <= 0 || bounds.isEmpty) return;
    final scale = reducedMotion
        ? 1.0
        : Curves.easeOut.transform((progress.value / 0.36).clamp(0.0, 1.0));
    final pulseBounds = Rect.fromCenter(
      center: bounds.center,
      width: bounds.width * scale,
      height: bounds.height * scale,
    );
    final alpha = foreground
        ? (reducedMotion ? 0.35 : 0.85)
        : (reducedMotion ? 0.22 : 0.32);
    canvas.save();
    canvas.clipRRect(borderRadius.toRRect(bounds));
    canvas.drawRRect(
      (borderRadius * scale).toRRect(pulseBounds),
      Paint()
        ..color = color.withValues(alpha: alpha * strength)
        ..blendMode = foreground ? BlendMode.srcATop : BlendMode.srcOver,
    );
    canvas.restore();
  }
}

class _PulsePainter(final _PulseDecoration decoration, super.onChanged)
    extends BoxPainter {
  this {
    decoration.progress.addListener(_repaint);
  }

  void _repaint() => onChanged?.call();

  @override
  void dispose() {
    decoration.progress.removeListener(_repaint);
    super.dispose();
  }

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size != null) decoration.paint(canvas, offset & size);
  }
}

class const _PulseContent({
  required final _PulseDecoration decoration,
  required super.child,
}) extends SingleChildRenderObjectWidget {
  @override
  _RenderPulseContent createRenderObject(BuildContext context) =>
      _RenderPulseContent(decoration);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPulseContent renderObject,
  ) => renderObject.decoration = decoration;
}

class _RenderPulseContent(var _PulseDecoration _decoration)
    extends RenderProxyBox {
  set decoration(_PulseDecoration value) {
    if (attached) _decoration.progress.removeListener(markNeedsPaint);
    _decoration = value;
    if (attached) _decoration.progress.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _decoration.progress.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _decoration.progress.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_decoration.opacity <= 0) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    // Isolate foreground alpha, including composited/fading labels, so the
    // color shift affects glyphs and icons without tinting empty button space.
    layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      (context, offset) {
        super.paint(context, offset);
        _decoration.paint(context.canvas, offset & size, foreground: true);
      },
      clipBehavior: Clip.antiAliasWithSaveLayer,
      oldLayer: layer as ClipRectLayer?,
    );
  }
}
