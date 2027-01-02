// A show's sleeve (apps/desktop/DESIGN.md, "The Record Sleeve, Folding Into
// Glass"). At rest its artwork leads: full-bleed at the top of a phone,
// large beside the title on a wide window, on the core's ink lit by a glow
// in the artwork's own colour; a few glass controls float over it. As the
// finger pushes the page up past the title, those controls fold into a
// glass title bar, by the distance the finger moves (the Finger Rule), and
// pulling back down unfolds them; let go and the fold settles at the
// finger's own speed.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'duo.dart';
import 'free_plan.dart';
import 'library.dart';
import 'marks.dart';
import 'menu.dart';
import 'net_image.dart';
import 'shell.dart' show Shown;
import 'theme.dart' as brand;
import 'ui.dart';
import 'zoom.dart' show ZoomTarget;

// The sleeve's light.

/// What a show's artwork lends its page: the colour of its glow, and
/// whether its top is light enough that clear glass would lose its icons.
typedef Sample = ({Color glow, bool lightTop});

/// The authored violet of a lettered cover, for a show without artwork.
const _lettered = Color(0xFF6A55F0);

final _samples = <String, Sample>{};

/// [artwork]'s sample if it's been taken; a second visit opens on it.
Sample? sampled(String? artwork) => _samples[artwork ?? ''];

/// Samples [artwork] once: its most vivid hue, lifted by [brand.glow];
/// and the brightness of its top fifth, where the controls float.
Future<Sample> sample(String? artwork) async {
  if (sampled(artwork) case final s?) return s;
  final provider = _provider(artwork);
  final read = provider == null ? null : await _read(provider);
  return _samples[artwork ?? ''] = (
    glow: brand.glow(read?.vivid ?? (provider == null ? _lettered : brand.accent)),
    lightTop: (read?.topLuminance ?? 0) > 0.6,
  );
}

ImageProvider? _provider(String? url) => switch (url) {
  final u? when u.startsWith('file:') => FileImage(File.fromUri(Uri.parse(u))),
  final u? when u.isNotEmpty => netImage(u),
  _ => null,
};

/// The artwork at 20×20: the average of its most colourful hue (twelve
/// 30° buckets, each pixel weighted by its saturation away from black and
/// white), null when it's greyscale; and its top fifth's luminance.
Future<({Color? vivid, double topLuminance})?> _read(ImageProvider provider) async {
  const side = 20;
  final stream = ResizeImage(provider, width: side, height: side, policy: ResizeImagePolicy.exact)
    .resolve(ImageConfiguration.empty);
  final loaded = Completer<ui.Image?>();
  final listener = ImageStreamListener(
    (info, _) {
      if (!loaded.isCompleted) loaded.complete(info.image.clone());
      info.dispose();
    },
    onError: (_, _) {
      if (!loaded.isCompleted) loaded.complete(null);
    },
  );
  stream.addListener(listener);
  final image = await loaded.future;
  stream.removeListener(listener);
  if (image == null) return null;
  try {
    final bytes = await image.toByteData();
    if (bytes == null) return null;
    final weight = List.filled(12, 0.0);
    final r = List.filled(12, 0.0), g = List.filled(12, 0.0), b = List.filled(12, 0.0);
    var top = 0.0;
    for (var i = 0; i < side * side; i++) {
      final c = Color.fromARGB(255, bytes.getUint8(i * 4), bytes.getUint8(i * 4 + 1), bytes.getUint8(i * 4 + 2));
      if (i < side * side ~/ 5) top += c.computeLuminance();
      final hsl = HSLColor.fromColor(c);
      final w = hsl.saturation * (1 - (hsl.lightness - 0.5).abs() * 2);
      if (w <= 0.05) continue;
      final bucket = (hsl.hue ~/ 30) % 12;
      weight[bucket] += w;
      r[bucket] += c.r * w;
      g[bucket] += c.g * w;
      b[bucket] += c.b * w;
    }
    final best = List.generate(12, (i) => i).reduce((a, c) => weight[c] > weight[a] ? c : a);
    final total = weight[best];
    return (
      vivid: total < 1 ? null : Color.from(alpha: 1, red: r[best] / total, green: g[best] / total, blue: b[best] / total),
      topLuminance: top / (side * side ~/ 5),
    );
  } finally {
    image.dispose();
  }
}

/// Glass over ink, where there's no picture under the controls: a white
/// lift instead of a dark tint, or they'd read as holes.
const _glassOnInk = Color(0x1FFFFFFF);

// The page.

/// The page's width, past the sidebar and an iPhone Duo's tabs.
double _widthOf(BuildContext context) => MediaQuery.sizeOf(context).width - MediaQuery.paddingOf(context).horizontal;

/// Whether a sleeve has room for the artwork beside its title: what the
/// narrowest window with a sidebar leaves a page.
bool wideSleeve(BuildContext context) => _widthOf(context) >= 534;

/// A sleeve page: [info] (kicker, title, actions) under the hero on a
/// phone, beside the artwork on a wide window, then [children], all on ink.
/// [actions] float at the top right, beside back. A podcast of the
/// listener's own has a [field] between them, and, once something's typed
/// in it, [results] in the page's place.
final class SleevePage extends StatefulWidget {
  const SleevePage({
    super.key,
    required this.artwork,
    required this.title,
    required this.info,
    required this.children,
    this.rows,
    this.actions = const [],
    this.field,
    this.typing = false,
    this.results,
  });

  final String? artwork;

  /// Names the lettered cover, and the title bar once folded.
  final String title;
  final Widget info;
  final List<Widget> children;

  /// A sliver after [children], for what's too long to build whole.
  final Widget? rows;
  final List<Widget> actions;

  /// A text field among the floating controls, 44px tall. It gives the bar
  /// to the title as they fold, unless the listener is [typing] in it.
  final Widget? field;
  final bool typing;

  /// What [field] found, over the page until there's none.
  final Widget? results;

  @override
  State<SleevePage> createState() => _SleevePageState();
}

final class _SleevePageState extends State<SleevePage> with TickerProviderStateMixin {
  /// How far the finger has to push for the title bar to fold in whole.
  static const _travel = 48.0;
  static const _columnWidth = 960.0;
  static const _spring = SpringDescription(mass: 1, stiffness: 420, damping: 41);

  late final _fold = AnimationController(vsync: this);
  late final _light = AnimationController(vsync: this, duration: brand.toneSpeed);
  final _scroll = ScrollController();
  final _resultsScroll = ScrollController();
  final _infoKey = GlobalKey();
  final _resultsKey = GlobalKey();
  final _stackKey = GlobalKey();

  Color _glow = brand.accent;
  bool _lightTop = false;

  /// The finger's speed, in pixels a second up the page, for the settle.
  double _velocity = 0;
  Duration? _lastUpdate;

  @override
  void initState() {
    super.initState();
    _sample();
  }

  @override
  void didUpdateWidget(SleevePage old) {
    super.didUpdateWidget(old);
    if (old.artwork != widget.artwork) _sample();
    // Another page under the controls, each with nothing under them yet.
    if ((old.results == null) != (widget.results == null)) {
      _fold
        ..stop()
        ..value = 0;
    }
  }

  /// The glow fades in from its own colour at alpha 0 (the Opaque Fade
  /// Rule), at once when this artwork was sampled before.
  void _sample() {
    if (sampled(widget.artwork) case final s?) {
      _glow = s.glow;
      _lightTop = s.lightTop;
      _light.value = 1;
      return;
    }
    unawaited(sample(widget.artwork).then((s) {
      if (!mounted) return;
      setState(() {
        _glow = s.glow;
        _lightTop = s.lightTop;
      });
      unawaited(_light.forward(from: 0));
    }));
  }

  @override
  void dispose() {
    _fold.dispose();
    _light.dispose();
    _scroll.dispose();
    _resultsScroll.dispose();
    super.dispose();
  }

  double get _pageWidth => _widthOf(context);
  bool get _wide => wideSleeve(context);

  /// Where the picture and the glass start.
  double get _edge => DuoWindow.edgeOf(context);

  /// Just under the status bar, or a Mac's window buttons (shell.dart's
  /// windowInsets).
  double _controlsTop() => MediaQuery.paddingOf(context).top + (_wide ? 16 : 6);

  /// Where the controls end, from the top of the page.
  double _controlsBottom() => _controlsTop() + 44;

  /// How far [SleevePage.info], or the results, still are below the
  /// controls: negative once they're under them.
  double _infoBelowControls() {
    final info = (widget.results == null ? _infoKey : _resultsKey).currentContext?.findRenderObject() as RenderBox?;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (info == null || stack == null || !info.attached) return double.infinity;
    return info.localToGlobal(Offset.zero, ancestor: stack).dy - _controlsBottom();
  }

  /// The Finger Rule: the fold moves by the distance the content moves.
  bool _onScroll(ScrollNotification n) {
    // A text field scrolls sideways.
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    switch (n) {
      case ScrollUpdateNotification(:final scrollDelta?):
        final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        if (_lastUpdate case final last? when now > last) {
          final instant = scrollDelta / ((now - last).inMicroseconds / 1e6);
          _velocity = _velocity * 0.4 + instant * 0.6;
        }
        _lastUpdate = now;
        final below = _infoBelowControls();
        var fold = _fold.value + scrollDelta / _travel;
        // Nothing under the controls yet: the bar only folds out, and it's
        // gone once the title is a whole travel below them.
        if (below > 0) fold = math.min(fold, _fold.value);
        if (below > _travel || n.metrics.pixels <= n.metrics.minScrollExtent) fold = 0;
        _fold.stop();
        _fold.value = fold.clamp(0, 1);
      case ScrollEndNotification():
        _lastUpdate = null;
        final v = _velocity;
        _velocity = 0;
        final fold = _fold.value;
        if (fold == 0 || fold == 1) break;
        var target = v > 40 ? 1.0 : v < -40 ? 0.0 : fold.roundToDouble();
        if (_infoBelowControls() > 0) target = 0;
        unawaited(_fold.animateWith(SpringSimulation(_spring, fold, target, v / _travel)));
      default:
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Shown(
    onInk: true,
    child: brand.bars(
    brand.Palette.ink,
    child: Material(
      color: brand.ink,
      child: brand.Surface(
        palette: brand.Palette.ink,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: Stack(key: _stackKey, children: [
            _glowLayer(),
            // Kept, where it was scrolled to, under the results.
            Positioned.fill(
              child: Offstage(
                offstage: widget.results != null,
                child: ExcludeFocus(excluding: widget.results != null, child: _page()),
              ),
            ),
            if (widget.results case final results?) Positioned.fill(key: const ValueKey('results'), child: _found(results)),
            // Keyed, here and the field in it: what comes and goes beside the
            // field mustn't take its place, and its caret, from it.
            Positioned(key: const ValueKey('chrome'), left: 0, right: 0, top: 0, child: _chrome()),
          ]),
        ),
      ),
    ),
    ),
  );

  /// The artwork's light on the ink, scrolling with the page: one wide
  /// glow from behind the artwork (DESIGN.md "The Glow-Not-Border Rule"),
  /// in a box tall enough that it fades out before any edge.
  Widget _glowLayer() => AnimatedBuilder(
    animation: Listenable.merge([_scroll, _resultsScroll, _light]),
    builder: (context, _) {
      final scroll = widget.results == null ? _scroll : _resultsScroll;
      final offset = scroll.hasClients ? scroll.offset : 0.0;
      final light = brand.easeOutExpo.transform(_light.value);
      final size = MediaQuery.sizeOf(context);
      // The page runs on under the sidebar's glass, and the glow with it.
      final width = size.width - _edge;
      // Behind the artwork: the wide header's, or the foot of the hero.
      final (cx, cy, r) = _wide
        ? (MediaQuery.paddingOf(context).left + _pageWidth * 0.3, _controlsBottom() + 140, math.min(_pageWidth * 0.75, 760.0))
        : (_edge + width / 2, _heroHeight + 40, width * 0.95);
      final height = cy + r + 24;
      return Positioned(
        left: 0,
        right: 0,
        top: -offset,
        height: height,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(cx / size.width * 2 - 1, cy / height * 2 - 1),
                radius: r / math.min(size.width, height),
                colors: [
                  _glow.withValues(alpha: brand.glowAlpha * light),
                  _glow.withValues(alpha: brand.glowAlpha * light * 0.35),
                  _glow.withValues(alpha: 0),
                ],
                stops: const [0, 0.45, 1],
              ),
            ),
          ),
        ),
      );
    },
  );

  /// The page's side padding: past the sidebar and an iPhone Duo's tabs.
  (double, double) _sides() {
    final EdgeInsets(:left, :right) = MediaQuery.paddingOf(context);
    final gutter = _wide ? (_pageWidth * 0.04).clamp(16.0, 40.0) : 16.0;
    return (left + gutter, right + gutter);
  }

  /// [SleevePage.results], in the page's column under the controls.
  Widget _found(Widget results) {
    final (side, gutter) = _sides();
    return Scrollbar(
      controller: _resultsScroll,
      child: SingleChildScrollView(
        controller: _resultsScroll,
        keyboardDismissBehavior: _dismiss,
        padding: EdgeInsets.fromLTRB(side, _controlsBottom() + 24, gutter, MediaQuery.paddingOf(context).bottom + 40),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _columnWidth),
            child: KeyedSubtree(key: _resultsKey, child: results),
          ),
        ),
      ),
    );
  }

  ScrollViewKeyboardDismissBehavior get _dismiss => switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.android => ScrollViewKeyboardDismissBehavior.onDrag,
    _ => ScrollViewKeyboardDismissBehavior.manual,
  };

  Widget _page() {
    final (side, gutter) = _sides();
    final info = KeyedSubtree(key: _infoKey, child: widget.info);
    Widget column(Widget child) => Center(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: _columnWidth), child: child),
    );
    return Scrollbar(
      controller: _scroll,
      child: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: _dismiss,
        slivers: [
          if (_wide)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(side, _controlsBottom() + (widget.field == null ? 12 : 28), gutter, 0),
                child: column(_header(info)),
              ),
            )
          else ...[
            SliverToBoxAdapter(child: _hero()),
            SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.fromLTRB(side, 20, gutter, 0), child: info),
            ),
          ],
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, _wide ? 40 : 32, gutter, 0),
              child: column(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: widget.children)),
            ),
          ),
          if (widget.rows case final rows?)
            // As [column] centres a box.
            SliverLayoutBuilder(
              builder: (context, constraints) {
                final spare = math.max(0.0, constraints.crossAxisExtent - side - gutter - _columnWidth) / 2;
                return SliverPadding(
                  padding: EdgeInsets.only(left: side + spare, right: gutter + spare),
                  sliver: rows,
                );
              },
            ),
          SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 40)),
        ],
      ),
    );
  }

  /// A phone's hero: the artwork as wide as the screen, under the status
  /// bar, its lower quarter fading out, so the ink and the glow behind it
  /// carry on with no edge.
  Widget _hero() {
    final height = _heroHeight;
    return Padding(
      padding: EdgeInsets.only(left: _edge),
      child: ZoomTarget(
      child: SizedBox(
      height: height,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
          stops: [0, 0.72, 1],
        ).createShader(rect),
        child: _Picture(url: widget.artwork, title: widget.title, letter: height * 0.42),
      ),
      ),
      ),
    );
  }

  /// As tall as the page is wide, and no more than leaves room for the title.
  double get _heroHeight => math.min(_pageWidth, MediaQuery.sizeOf(context).height * 0.7);

  /// A wide window's header: the artwork large beside [info], lit from
  /// behind by its glow. It gives way before the title does: 240px with
  /// room, down to 160px.
  Widget _header(Widget info) => LayoutBuilder(
    builder: (context, constraints) {
      final art = (constraints.maxWidth * 0.3).clamp(160.0, 240.0);
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [BoxShadow(color: Color(0x80000000), offset: Offset(0, 24), blurRadius: 48, spreadRadius: -12)],
          ),
          child: ZoomTarget(child: Artwork(url: widget.artwork, title: widget.title, size: art, radius: 18)),
        ),
        const SizedBox(width: 32),
        Expanded(child: info),
      ]);
    },
  );

  /// Where [SleevePage.field] starts and ends, from the window's sides:
  /// over the page's column, clear of back and of [actions].
  (double, double) _fieldBox({required bool canPop, required int actions}) {
    final (side, gutter) = _sides();
    final spare = math.max(0.0, MediaQuery.sizeOf(context).width - side - gutter - _columnWidth) / 2;
    final edge = _wide ? 24.0 : 16.0;
    final padding = MediaQuery.paddingOf(context);
    final left = padding.left + edge + (canPop ? 44 + 8 : 0);
    final right = padding.right + edge + (actions == 0 ? 0 : 44.0 * actions + 8);
    return (math.max(side + spare, left), math.max(gutter + spare, right));
  }

  /// The floating controls, and the glass title bar they fold into.
  Widget _chrome() => AnimatedBuilder(
    animation: _fold,
    builder: (context, _) {
      final fold = _fold.value;
      final side = _wide ? 24.0 : 16.0;
      // Clear of the sidebar floating over the page's left, and of an iPhone
      // Duo's camera and clock.
      final left = MediaQuery.paddingOf(context).left + side;
      final right = MediaQuery.paddingOf(context).right + side;
      final top = _controlsTop();
      // Over the phone's hero the controls float on the picture; on a wide
      // window, on ink.
      final glass = _wide ? _glassOnInk : _lightTop ? brand.glassDark : brand.glassClear;
      final canPop = Navigator.of(context).canPop();
      final text = Theme.of(context).textTheme;
      // The field takes a phone's whole bar while it's typed in.
      final actions = widget.typing && !_wide ? const <Widget>[] : widget.actions;
      final field = widget.field == null ? null : _fieldBox(canPop: canPop, actions: actions.length);
      return SizedBox(
        height: top + 52,
        child: Stack(children: [
          // From the sidebar's edge: glass never sits on glass.
          if (fold > 0)
            Positioned(
              left: _edge,
              top: 0,
              right: 0,
              bottom: 0,
              child: Opacity(
                opacity: fold,
                child: Glass(
                  tint: brand.glassDark,
                  bottom: BorderSide(color: brand.inkLine.withValues(alpha: brand.inkLine.a * ((fold - 0.75) * 4).clamp(0, 1))),
                ),
              ),
            ),
          if (fold > 0 && !widget.typing)
            Positioned(
              left: left + 60,
              right: right + 60 + 44.0 * math.max(0, widget.actions.length - 1),
              top: top,
              height: 44,
              child: Opacity(
                opacity: fold,
                child: Center(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleMedium!.copyWith(color: brand.snow, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.34),
                  ),
                ),
              ),
            ),
          if (field case (final start, final end))
            Positioned(
              key: const ValueKey('field'),
              left: start,
              right: end,
              top: top,
              height: 44,
              child: IgnorePointer(
                ignoring: fold > 0.5 && !widget.typing,
                child: ExcludeFocus(
                  excluding: fold > 0.5 && !widget.typing,
                  child: Stack(fit: StackFit.expand, children: [
                    if (fold < 1)
                      Opacity(opacity: 1 - fold, child: Glass(tint: _wide ? _glassOnInk : brand.glassDark, shape: const StadiumBorder())),
                    // On the bar, whose glass it doesn't add to.
                    if (fold > 0 && widget.typing)
                      Opacity(
                        opacity: fold,
                        child: const DecoratedBox(
                          decoration: ShapeDecoration(color: brand.inkTile, shape: StadiumBorder(side: BorderSide(color: brand.inkLine))),
                        ),
                      ),
                    Opacity(key: const ValueKey('field'), opacity: widget.typing ? 1 : 1 - fold, child: widget.field),
                  ]),
                ),
              ),
            ),
          if (canPop)
            Positioned(
              left: left,
              top: top,
              child: _GlassControl(
                glass: 1 - fold,
                tint: glass,
                shape: const CircleBorder(),
                child: GlassIcon(icon: Glyphs.chevronLeft, tooltip: 'Back', onPressed: () => Navigator.of(context).maybePop()),
              ),
            ),
          if (actions.isNotEmpty)
            Positioned(
              right: right,
              top: top,
              child: _GlassControl(
                glass: 1 - fold,
                tint: glass,
                shape: const StadiumBorder(),
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            ),
        ]),
      );
    },
  );
}

/// The artwork filling its box, or its lettered cover.
final class _Picture extends StatelessWidget {
  const _Picture({required this.url, required this.title, required this.letter});
  final String? url;
  final String title;
  final double letter;

  @override
  Widget build(BuildContext context) {
    final lettered = ColoredBox(
      color: _lettered,
      child: Center(
        child: Text(
          title.trim().isEmpty ? '?' : title.trim().characters.first.toUpperCase(),
          style: TextStyle(color: brand.white, fontWeight: FontWeight.w700, fontSize: letter, height: 1),
        ),
      ),
    );
    final provider = _provider(url);
    if (provider == null) return lettered;
    final width = (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round();
    return Image(
      image: ResizeImage(provider, width: width, policy: ResizeImagePolicy.fit),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => lettered,
      frameBuilder: (_, child, frame, sync) => AnimatedOpacity(
        opacity: sync || frame != null ? 1 : 0,
        duration: brand.toneSpeed,
        curve: brand.easeOutExpo,
        child: child,
      ),
    );
  }
}

/// A glass surface (DESIGN.md "Glass Vocabulary"): [tint] over a 16px
/// blur at saturation 150%, with a hairline.
final class Glass extends StatelessWidget {
  const Glass({super.key, required this.tint, this.shape, this.bottom});
  final Color tint;

  /// A control's outline; null for a bar, which spans the page.
  final ShapeBorder? shape;
  final BorderSide? bottom;

  @override
  Widget build(BuildContext context) {
    final glass = BackdropFilter(
      filter: ui.ImageFilter.compose(
        outer: ui.ImageFilter.blur(sigmaX: brand.glassBlur / 2, sigmaY: brand.glassBlur / 2),
        inner: const ui.ColorFilter.matrix(_saturate150),
      ),
      child: DecoratedBox(
        decoration: shape == null
          ? BoxDecoration(color: tint, border: bottom == null ? null : Border(bottom: bottom!))
          : ShapeDecoration(color: tint, shape: _outlined(shape!)),
      ),
    );
    return shape == null ? ClipRect(child: glass) : ClipPath(clipper: ShapeBorderClipper(shape: shape!), child: glass);
  }

  static ShapeBorder _outlined(ShapeBorder shape) => switch (shape) {
    CircleBorder() => const CircleBorder(side: BorderSide(color: brand.inkLine)),
    StadiumBorder() => const StadiumBorder(side: BorderSide(color: brand.inkLine)),
    _ => shape,
  };
}

/// Saturation 150%, as the web's `backdrop-saturate-150`.
const _saturate150 = <double>[
  1.3936, -0.3576, -0.0360, 0, 0,
  -0.1064, 1.1424, -0.0360, 0, 0,
  -0.1064, -0.3576, 1.4640, 0, 0,
  0, 0, 0, 1, 0,
];

/// A floating control whose own glass fades out as it joins the title bar
/// (DESIGN.md "The One Layer of Glass Rule").
final class _GlassControl extends StatelessWidget {
  const _GlassControl({required this.glass, required this.tint, required this.shape, required this.child});
  final double glass;
  final Color tint;
  final ShapeBorder shape;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(children: [
    if (glass > 0)
      Positioned.fill(child: Opacity(opacity: glass, child: Glass(tint: tint, shape: shape))),
    child,
  ]);
}

/// A 44px icon button for glass: snow, brightening a step under the
/// pointer.
final class GlassIcon extends StatelessWidget {
  const GlassIcon({super.key, required this.icon, required this.tooltip, required this.onPressed, this.size = 24});
  final Glyph icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(foregroundColor: brand.snow, hoverColor: brand.inkTile, highlightColor: brand.inkTile),
      icon: GlyphIcon(icon, size: size),
    ),
  );
}

/// The more menu, for the glass cluster.
Widget glassMore(List<Widget> items) => Dropdown(
  tone: MenuTone.ink,
  align: MenuAlign.end,
  items: items,
  builder: (context, menu) => GlassIcon(icon: Glyphs.more, tooltip: 'More', onPressed: menu.toggle),
);

// The sleeve's actions.

/// The one primary action on a sleeve (DESIGN.md "Play pill"): periwinkle,
/// and its label says what pressing it does.
final class PlayPill extends StatefulWidget {
  const PlayPill({super.key, required this.episode, this.timed = true});
  final PodcastEpisode episode;

  /// Whether the label says how long [episode] is, or how long it has left.
  /// A show's page plays one of many episodes, so there it says Play or
  /// Resume: a time would read as the whole show's.
  final bool timed;

  @override
  State<PlayPill> createState() => _PlayPillState();
}

final class _PlayPillState extends State<PlayPill> with SingleTickerProviderStateMixin {
  late final _icon = AnimationController(vsync: this, duration: brand.quick);

  @override
  void dispose() {
    _icon.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = Services.of(context).player;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final current = player.holds(widget.episode);
        final e = current ? player.current! : widget.episode;
        final playing = current && player.playing;
        final loading = current && player.loading;
        if (playing) {
          unawaited(_icon.forward());
        } else {
          unawaited(_icon.reverse());
        }
        final position = current ? player.position : e.position;
        final duration = e.duration;
        final played = e.played && !current;
        final fraction = switch (duration) {
          final d? when !played && position > Duration.zero && d > Duration.zero =>
            (position.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0),
          _ => 0.0,
        };
        final label = played
          ? 'Played'
          : !widget.timed
            ? playing ? 'Pause' : fraction > 0 ? 'Resume' : 'Play'
            : fraction > 0 && duration != null
              ? '${spokenDuration(duration - position)} left'
              : duration != null ? spokenDuration(duration) : 'Play';
        return brand.accentShadow(
          enabled: true,
          child: Semantics(
            button: true,
            label: playing ? 'Pause' : played ? 'Play again' : widget.timed ? 'Play, $label' : label,
            excludeSemantics: true,
            child: Material(
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              color: brand.accent,
              child: Ink(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: const [brand.accentHover, brand.accentHover, brand.accent, brand.accent],
                    stops: [0, fraction, fraction, 1],
                  ),
                ),
                child: InkWell(
                  hoverColor: const Color(0x14FFFFFF),
                  onTap: () {
                    if (playing) return unawaited(player.pause());
                    doneTyping();
                    unawaited(startEpisode(context, e, oldestFirst: ShowOrder.of(context)));
                  },
                  child: SizedBox(
                    height: 48,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 20, 0),
                      child: AnimatedSize(
                        duration: brand.labelSpeed,
                        curve: brand.easeOutExpo,
                        alignment: Alignment.centerLeft,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox.square(
                            dimension: 24,
                            child: loading
                              ? const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: CircularProgressIndicator(strokeWidth: 2, color: brand.white),
                                )
                              : played
                                ? const GlyphIcon(Glyphs.check, color: brand.white)
                                : AnimatedIcon(icon: AnimatedIcons.play_pause, progress: _icon, color: brand.white),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            label,
                            style: text.labelLarge!.copyWith(
                              color: brand.white,
                              fontSize: 16,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A secondary action on a sleeve (DESIGN.md "Sleeve circles"): a 48px
/// faint circle with a light-periwinkle icon.
final class SleeveCircle extends StatelessWidget {
  const SleeveCircle({super.key, required this.icon, required this.tooltip, required this.onPressed, this.busy = false});
  final Glyph icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 48,
    child: IconButton(
      tooltip: tooltip,
      onPressed: busy ? null : onPressed,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: brand.inkTile,
        disabledBackgroundColor: brand.inkTile,
        foregroundColor: brand.accentLight,
        hoverColor: const Color(0x14FFFFFF),
        highlightColor: const Color(0x1AFFFFFF),
      ),
      icon: busy
        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: brand.accentLight))
        : GlyphIcon(icon, size: 22),
    ),
  );
}

/// The RSS pill beside following (DESIGN.md "RSS pill"): a 48px pill that
/// says RSS, tinted once the show has an RSS feed. While its first episode
/// uploads it shows how far that has got, in place of the word. [compact],
/// a 48px circle of the glyph alone, for a row too narrow for the word.
final class RssPill extends StatelessWidget {
  const RssPill({super.key, required this.has, this.uploading = false, this.fraction, this.compact = false, required this.onPressed});

  /// Below this width, a show's actions hold the pill only as a circle.
  static const compactBelow = 320.0;

  /// Whether the show has an RSS feed.
  final bool has;

  /// Whether its first episode is uploading, so its link isn't there yet;
  /// [fraction] is how far that one has got, when known.
  final bool uploading;
  final double? fraction;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final percent = uploading && fraction != null ? '${(fraction! * 100).floor()}%' : null;
    final mark = SizedBox.square(
      dimension: 20,
      child: uploading
        ? Padding(
            padding: const EdgeInsets.all(2),
            child: CircularProgressIndicator(value: fraction, strokeWidth: 2, color: brand.accentLight, backgroundColor: brand.inkLine),
          )
        : const GlyphIcon(Glyphs.feed, size: 20, color: brand.accentLight),
    );
    return Tooltip(
      message: has ? 'RSS feed' : 'Get RSS feed',
      child: Semantics(
        button: true,
        label: has ? 'RSS feed${uploading ? ', uploading the first episode' : ''}' : 'Get RSS feed',
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const StadiumBorder(),
            hoverColor: const Color(0x14FFFFFF),
            highlightColor: const Color(0x1AFFFFFF),
            onTap: onPressed,
            child: Ink(
              height: 48,
              width: compact ? 48 : null,
              padding: compact ? EdgeInsets.zero : const EdgeInsets.fromLTRB(14, 0, 18, 0),
              decoration: ShapeDecoration(
                color: has ? const Color(0x425165EE) : brand.inkTile,
                shape: StadiumBorder(side: has ? const BorderSide(color: Color(0x8C8F9CFF)) : BorderSide.none),
              ),
              child: compact ? Center(child: mark) : Row(mainAxisSize: MainAxisSize.min, children: [
                mark,
                const SizedBox(width: 8),
                AnimatedSize(
                  duration: brand.labelSpeed,
                  curve: brand.easeOutExpo,
                  child: Text(
                    percent ?? 'RSS',
                    style: text.labelLarge!.copyWith(
                      color: brand.snow,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Who makes it, over its title, where that's a page to open.
final class SleeveLink extends StatelessWidget {
  const SleeveLink({super.key, required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: brand.accentLight,
      padding: EdgeInsets.zero,
      minimumSize: const Size(44, 44),
      alignment: Alignment.centerLeft,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
      const SizedBox(width: 2),
      const GlyphIcon(Glyphs.chevronRight, size: 16),
    ]),
  );
}
