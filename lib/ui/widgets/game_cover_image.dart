library;

import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';

/// Hears when the covers below a [CoverLoadScope] start and finish loading,
/// so a card can hold back its entry reveal until its picture is ready.
abstract interface class CoverLoadListener {
  void coverLoading(Object cover);

  /// The cover has its first frame, failed, or left the tree.
  void coverSettled(Object cover);
}

class const CoverLoadScope({
  super.key,
  required final CoverLoadListener listener,
  required super.child,
}) extends InheritedWidget {
  @override
  bool updateShouldNotify(CoverLoadScope oldWidget) =>
      listener != oldWidget.listener;
}

class const GameCoverImage({
  super.key,
  required final String? coverImage,

  /// Called once if the image fails to load (URL 404, missing file, etc.).
  final VoidCallback? onError,

  /// Covers this one may show next, as when the Game Editor moves to the
  /// game before or after: decoded ahead at this cover's size, so the
  /// switch finds them ready instead of showing the placeholder until they
  /// decode.
  final List<String> prefetch = const [],
}) extends StatefulWidget {
  @override
  State<GameCoverImage> createState() => _GameCoverImageState();

  static final RegExp _windowsPathPattern = RegExp(r'^[a-zA-Z]:[\\/]');

  /// The decode width for a cover [width] logical pixels wide: device pixels
  /// rounded up to steps of 128, so small size changes reuse a decode.
  static int decodeWidth(double width, double pixelRatio) =>
      ((width * pixelRatio / 128).ceil() * 128).clamp(128, 2048);

  /// The provider of the cover at [raw], a URL, an asset or a file, decoded
  /// [cacheWidth] pixels wide, as a [GameCoverImage] shows it.
  static ImageProvider provider(String raw, int cacheWidth) => isWeb(raw)
      ? ResizeImage.resizeIfNeeded(
          cacheWidth,
          null,
          CachedNetworkImageProvider(raw),
        )
      : localProvider(raw, cacheWidth);

  /// The provider of the local cover at [raw], an asset or a file, decoded
  /// [cacheWidth] pixels wide.
  static ImageProvider localProvider(String raw, int cacheWidth) {
    if (raw.startsWith('assets/')) {
      return ResizeImage.resizeIfNeeded(cacheWidth, null, AssetImage(raw));
    }
    final uri = Uri.tryParse(raw);
    File file;
    try {
      file = uri != null && uri.hasScheme && !_windowsPathPattern.hasMatch(raw)
          ? File.fromUri(uri)
          : File(raw);
    } on UnsupportedError {
      // A URI that names no local file, such as file://host/…: it fails to
      // load and shows as no cover.
      file = File(raw);
    }
    return ResizeImage.resizeIfNeeded(cacheWidth, null, FileImage(file));
  }

  /// Whether [raw] is a web address, in any letter case.
  static bool isWeb(String raw) => raw.toLowerCase().startsWith('http');
}

class _GameCoverImageState extends State<GameCoverImage> {
  /// The image built last and what it depends on: a resize that keeps the
  /// decode size returns the same widget, so its subtree is not rebuilt.
  Widget? _image;
  Object? _imageKey;

  /// The decode width in use. While the size changes, as when the window
  /// resizes, it is held, so covers do not decode again at every step, and
  /// the new one is taken once the size settles. Never more than one step
  /// too small.
  int? _cacheWidth;
  Timer? _settle;

  AppThemeData get theme => context.appTheme;

  int _heldCacheWidth(int needed) {
    _settle?.cancel();
    final held = _cacheWidth;
    if (held == null || needed == held || needed > held + 128) {
      return _cacheWidth = needed;
    }
    _settle = Timer(const Duration(milliseconds: 150), () {
      if (mounted) setState(() => _cacheWidth = null);
    });
    return held;
  }

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  /// The [GameCoverImage.prefetch] covers asked for, by path and width.
  final _prefetched = <(String, int)>{};

  /// Decodes the [GameCoverImage.prefetch] covers after this frame, so the
  /// shown cover decodes first. The image cache keeps them, within its
  /// limits, as it keeps any cover shown.
  void _prefetch(int cacheWidth) {
    for (final raw in widget.prefetch) {
      final path = raw.trim();
      if (path.isEmpty || !_prefetched.add((path, cacheWidth))) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        precacheImage(
          GameCoverImage.provider(path, cacheWidth),
          context,
          onError: (_, _) {},
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite
          ? constraints.maxWidth
          : 640.0;
      // Reuse decodes across small window size changes. Keep the previous
      // frame visible while a larger decode is loading.
      final cacheWidth = _heldCacheWidth(
        GameCoverImage.decodeWidth(
          width,
          MediaQuery.devicePixelRatioOf(context),
        ),
      );
      final key = (
        cacheWidth,
        widget.coverImage,
        theme,
        widget.onError == null,
      );
      if (key != _imageKey) {
        _imageKey = key;
        _image = _buildImage(cacheWidth);
      }
      _prefetch(cacheWidth);
      return _image!;
    },
  );

  Widget _buildImage(int cacheWidth) {
    final raw = widget.coverImage?.trim() ?? '';
    if (raw.isEmpty) return _buildPlaceholder();

    if (GameCoverImage.isWeb(raw)) {
      return CachedNetworkImage(
        key: ValueKey(raw),
        imageUrl: raw,
        useOldImageOnUrlChange: true,
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        memCacheWidth: cacheWidth,
        fit: BoxFit.cover,
        // The placeholder shows only while loading: once the image has its
        // first frame (no fade-out) or fails, it leaves the tree.
        placeholder: (context, url) =>
            _CoverLoadReport(loading: true, child: _buildPlaceholder()),
        errorWidget: (context, url, error) => _imageError(),
      );
    }

    return _localImage(GameCoverImage.localProvider(raw, cacheWidth), raw);
  }

  Widget _localImage(ImageProvider provider, String raw) => Image(
    image: provider,
    key: ValueKey(raw),
    gaplessPlayback: true,
    fit: BoxFit.cover,
    // The loading tone shows under the picture until its first frame; a
    // picture kept while a larger one loads stays on top of it.
    frameBuilder: (context, child, frame, _) => _CoverLoadReport(
      loading: frame == null,
      child: frame == null
          ? Stack(
              fit: StackFit.passthrough,
              alignment: Alignment.center,
              children: [_buildPlaceholder(), child],
            )
          : child,
    ),
    errorBuilder: (context, error, stackTrace) => _imageError(),
  );

  Widget _imageError() {
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onError?.call());
    return _buildPlaceholder();
  }

  // The faint fill of an empty field, so a banner's colour shows through
  // rather than a grey block.
  Widget _buildPlaceholder() => ColoredBox(
    color: InputDecorationTheme.of(context).fillColor ?? theme.inputBackground,
    child: Center(
      child: Icon(
        Icons.videogame_asset_outlined,
        size: 48,
        color: theme.textHint,
      ),
    ),
  );
}

/// Tells the nearest [CoverLoadScope] whether its cover is still loading.
/// The listener is looked up without a dependency: covers never rebuild for it.
class const _CoverLoadReport({
  required final bool loading,
  required final Widget child,
}) extends StatefulWidget {
  @override
  State<_CoverLoadReport> createState() => _CoverLoadReportState();
}

class _CoverLoadReportState extends State<_CoverLoadReport> {
  CoverLoadListener? _listener;

  @override
  void initState() {
    super.initState();
    _listener = context
        .getInheritedWidgetOfExactType<CoverLoadScope>()
        ?.listener;
    if (widget.loading) _listener?.coverLoading(this);
  }

  @override
  void didUpdateWidget(_CoverLoadReport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.loading == oldWidget.loading) return;
    widget.loading
        ? _listener?.coverLoading(this)
        : _listener?.coverSettled(this);
  }

  @override
  void dispose() {
    if (widget.loading) _listener?.coverSettled(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
