// What shows the picture (watch.dart): its frame in Now Playing and the mini
// player, the Video and Audio tabs in Now Playing's bar, and the whole screen
// of it; over the frame and the whole screen, the transcript's captions
// (transcript_view.dart), while the listener has them on.
import 'dart:async';
import 'dart:math';
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'browser.dart' if (dart.library.js_interop) 'browser_web.dart';
import 'duo.dart' show foldOf;
import 'fullscreen.dart' if (dart.library.js_interop) 'fullscreen_web.dart';
import 'jump_pill.dart';
import 'keys.dart';
import 'marks.dart';
import 'menu.dart';
import 'now_playing.dart';
import 'os.dart';
import 'player.dart' show Jump, Player, speeds;
import 'theme.dart' as brand;
import 'transcript_view.dart' show Captions;
import 'ui.dart';
import 'wakelock.dart' if (dart.library.js_interop) 'wakelock_web.dart';
import 'watch.dart';
import 'human_check.dart';
import 'youtube.dart' show wantsYouTube;

/// Video or Audio, for the show of the episode playing: each an icon and a
/// label, or the icon alone where the bar it's in has no room for labels.
final class WatchTabs extends StatelessWidget {
  const WatchTabs({super.key, required this.watching, required this.onChanged, this.labels = true});
  final bool watching;
  final ValueChanged<bool> onChanged;
  final bool labels;

  static const _pad = 10.0;
  static const _icon = 18.0;
  static const _gap = 8.0;

  /// A tab without its label: a finger's width.
  static const _bare = 44.0;

  static TextStyle _label(BuildContext context) => Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14);

  /// How wide the tabs are, [labels] or not, at the listener's text size.
  static double width(BuildContext context, {bool labels = true}) {
    if (!labels) return 8 + 2 * _bare;
    double text(String label) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: _label(context)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }
    return 8 + 2 * (2 * _pad + _icon + _gap + max(text('Video'), text('Audio'))).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    Widget segment(bool video, Glyph icon, String label) {
      final on = watching == video;
      final glyph = GlyphIcon(icon, size: _icon, color: on ? brand.accentLight : brand.snowSoft);
      final button = TextButton(
        onPressed: () => onChanged(video),
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(labels ? 0 : _bare, 36)),
          padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: labels ? _pad : 0)),
          backgroundColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
          overlayColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
          foregroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: brand.snow, WidgetState.any: on ? brand.snow : brand.snowSoft}),
          textStyle: WidgetStatePropertyAll(_label(context)),
          shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: labels
          ? Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
              glyph,
              const SizedBox(width: _gap),
              Text(label, maxLines: 1, softWrap: false),
            ])
          : glyph,
      );
      return Semantics(
        selected: on,
        label: labels ? null : label,
        child: labels ? button : Tooltip(message: label, child: button),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(color: brand.inkTile, borderRadius: BorderRadius.circular(999)),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: IntrinsicWidth(
          child: Stack(children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: still ? Duration.zero : const Duration(milliseconds: 300),
                curve: brand.easeOutExpo,
                alignment: watching ? Alignment.centerLeft : Alignment.centerRight,
                child: FractionallySizedBox(
                  widthFactor: 0.5,
                  heightFactor: 1,
                  child: DecoratedBox(decoration: BoxDecoration(color: const Color(0x1FFFFFFF), borderRadius: BorderRadius.circular(999))),
                ),
              ),
            ),
            Row(children: [
              Expanded(child: segment(true, Glyphs.video, 'Video')),
              Expanded(child: segment(false, Glyphs.headphones, 'Audio')),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// The picture where there's one, over [cover]. While it's on screen it's
/// one of the picture's viewers, as sharp as its largest needs.
final class WatchPicture extends StatefulWidget {
  const WatchPicture({
    super.key,
    required this.cover,
    this.opens = true,
    this.fit = BoxFit.contain,
    this.hidden = false,
    this.priority = 0,
  });
  final Widget cover;

  /// Watching has begun: the mini player shows the picture from now on.
  final bool opens;
  final BoxFit fit;

  /// Shown elsewhere for now: [cover] stands in, and it stays a viewer.
  final bool hidden;

  /// Stacking order when several viewers are mounted at once: mini player (0),
  /// Now Playing (1), full screen (2).
  final int priority;

  @override
  State<WatchPicture> createState() => _WatchPictureState();
}

final class _WatchPictureState extends State<WatchPicture> {
  static int _nextOrder = 0;
  final int _order = ++_nextOrder;
  Watch? _watch;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watch = Services.of(context).watch;
  }

  @override
  void dispose() {
    _watch?.hide(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final watch = _watch!;
    return LayoutBuilder(builder: (context, box) {
      final pixels = box.biggest * MediaQuery.devicePixelRatioOf(context);
      // Its size is known only while the page builds, when nothing may hear.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) watch.show(this, pixels, opens: widget.opens);
      });
      return ListenableBuilder(
        listenable: watch,
        builder: (context, _) {
          final picture = watch.picture;
          return Stack(fit: StackFit.expand, children: [
            if (picture == null || widget.fit == BoxFit.contain || widget.hidden) widget.cover,
            Opacity(
              opacity: widget.hidden ? 0 : 1,
              child: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
                layoutBuilder: (child, before) => Stack(fit: StackFit.expand, children: [...before, ?child]),
                child: picture == null
                  ? const SizedBox.shrink()
                  : ColoredBox(
                      key: const ValueKey('picture'),
                      color: const Color(0xFF000000),
                      child: RepaintBoundary(
                        child: picture.view(priority: widget.priority, order: _order, active: !widget.hidden),
                      ),
                    ),
              ),
            ),
          ]);
        },
      );
    });
  }
}

/// Now Playing's picture: click it to play or pause, twice for the whole
/// screen; the pointer or a tap brings up its sharpness and the whole screen.
final class WatchFrame extends StatefulWidget {
  const WatchFrame({super.key, required this.cover, this.radius = 18});
  final Widget cover;
  final double radius;

  @override
  State<WatchFrame> createState() => _WatchFrameState();
}

final class _WatchFrameState extends State<WatchFrame> {
  bool _over = false;
  bool _menu = false;
  Timer? _hide;
  DateTime? _clicked;

  @override
  void initState() {
    super.initState();
    _home = this;
  }

  @override
  void dispose() {
    if (identical(_home, this)) _home = null;
    _hide?.cancel();
    super.dispose();
  }

  void _peek() {
    setState(() => _over = !_over);
    _hide?.cancel();
    if (_over) _hide = Timer(const Duration(seconds: 3), () => setState(() => _over = false));
  }

  void _click() {
    final player = Services.of(context).player;
    unawaited(player.toggle());
    final now = DateTime.now();
    final twice = _clicked != null && now.difference(_clicked!) < _doubleClick;
    _clicked = twice ? null : now;
    if (twice) unawaited(showWatchFullscreen(context));
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: MouseRegion(
        onEnter: (_) => setState(() => _over = true),
        onExit: (_) => setState(() => _over = false),
        child: Stack(fit: StackFit.expand, children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _mouseTap(d.kind) ? _click() : _peek(),
            child: Semantics(
              label: 'Video',
              child: ValueListenableBuilder(
                valueListenable: _away,
                builder: (context, away, _) => WatchPicture(cover: widget.cover, hidden: away, priority: 1),
              ),
            ),
          ),
          _captions(s, size: 15, bottom: _over || _menu ? 62 : 12),
          const WatchNotice(compact: true),
          Positioned(
            right: 10,
            bottom: 10,
            child: ListenableBuilder(
              listenable: s.watch,
              builder: (context, child) => AnimatedOpacity(
                opacity: _over || _menu ? 1 : 0,
                duration: still ? Duration.zero : brand.quick,
                child: IgnorePointer(ignoring: !_over && !_menu, child: child),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(color: brand.glassDark, borderRadius: BorderRadius.circular(999)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    _captionsButton(s, size: 20),
                    QualityButton(onOpen: (open) => setState(() => _menu = open)),
                    inkIcon(Glyphs.expand, 'Full screen (F)', () => showWatchFullscreen(context), size: 20),
                  ]),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Captions on or off.
void toggleCaptions(Services s) {
  if (s.transcripts.available) s.library.captions = !s.library.captions;
}

/// The transcript's captions over the picture, [bottom] up from its foot,
/// while they're on and the episode has a transcript.
Widget _captions(Services s, {required double size, required double bottom}) => ListenableBuilder(
  listenable: Listenable.merge([s.library, s.transcripts]),
  builder: (context, _) => s.library.captions && s.transcripts.available ? Captions(size: size, bottom: bottom) : const SizedBox.shrink(),
);

/// Captions on or off, for an episode with a transcript: periwinkle while
/// they're on. 44 points, as everything over the picture.
Widget _captionsButton(Services s, {required double size}) => ListenableBuilder(
  listenable: Listenable.merge([s.library, s.transcripts]),
  builder: (context, _) {
    if (!s.transcripts.available) return const SizedBox.shrink();
    final on = s.library.captions;
    return Semantics(
      toggled: on,
      child: IconButton(
        tooltip: on ? 'Hide captions (C)' : 'Show captions (C)',
        onPressed: () => toggleCaptions(s),
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        style: IconButton.styleFrom(foregroundColor: on ? brand.accentLight : brand.snow, hoverColor: brand.inkTile),
        icon: GlyphIcon(Glyphs.captions, size: size),
      ),
    );
  },
);

/// On the picture: that it's on its way, or why there's none.
final class WatchNotice extends StatelessWidget {
  const WatchNotice({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.watch, s.player]),
      builder: (context, _) {
        final problem = s.watch.problem;
        if (problem == null) {
          final waiting = s.player.playing && s.watch.offered && s.watch.picture == null && s.player.problem == null;
          return IgnorePointer(
            child: Center(
              child: AnimatedOpacity(
                opacity: waiting ? 1 : 0,
                // Not for a wait nobody notices.
                duration: const Duration(milliseconds: 250),
                curve: waiting ? const Interval(0.9, 1) : Curves.linear,
                child: waiting
                  ? const SizedBox.square(dimension: 30, child: CircularProgressIndicator(strokeWidth: 2.4, color: brand.snow))
                  : null,
              ),
            ),
          );
        }
        final text = Theme.of(context).textTheme;
        final action = notAPerson(s.watch.failure)
          ? signInInstead(context, onInk: true)
          : s.watch.failureWantsApp
            ? getTheApp(context)
            : wantsYouTube(s.watch.failure)
              ? youTubeSignInButton(context, onInk: true, then: s.watch.retry)
              : null;
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.all(compact ? 10 : 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: brand.glassDark,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: brand.inkLine),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.center,
                    children: [
                      Text(problem, style: text.bodySmall!.copyWith(color: brand.snow)),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        TextButton(
                          onPressed: s.watch.retry,
                          style: TextButton.styleFrom(
                            foregroundColor: brand.accentLight,
                            minimumSize: const Size(0, 44),
                            visualDensity: VisualDensity.standard,
                          ),
                          child: const Text('Try again'),
                        ),
                        if (action != null) ...[const SizedBox(width: 6), action],
                      ]),
                    ],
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

/// How sharp the picture is: as the window and the network allow, or as
/// sharp as chosen.
final class QualityButton extends StatelessWidget {
  const QualityButton({super.key, this.onOpen});
  final ValueChanged<bool>? onOpen;

  @override
  Widget build(BuildContext context) {
    final watch = Services.of(context).watch;
    return ListenableBuilder(
      listenable: watch,
      builder: (context, _) {
        final choices = watch.choices;
        if (choices.length < 2) return const SizedBox.shrink();
        final shown = watch.rendition;
        final pinned = watch.pinned;
        return Dropdown(
          tone: MenuTone.ink,
          align: MenuAlign.end,
          items: [
            MenuEntry(
              pinned == null && shown != null ? 'Auto · ${shown.name}' : 'Auto',
              checked: pinned == null,
              tabular: true,
              onPressed: () => watch.pin(null),
            ),
            for (final c in choices)
              MenuEntry(
                c.lines >= 2160 ? '${c.name} · 4K' : c.name,
                checked: pinned == c.lines,
                tabular: true,
                onPressed: () => watch.pin(c.lines),
              ),
          ],
          builder: (context, menu) => _Open(
            open: menu.isOpen,
            onChanged: onOpen,
            child: Tooltip(
              message: 'Video quality',
              child: TextButton(
                onPressed: menu.toggle,
                style: TextButton.styleFrom(
                  foregroundColor: brand.snow,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                child: Text(pinned == null ? 'Auto' : shown?.name ?? '${pinned}p'),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Says when [open] changes, after the frame it does in.
final class _Open extends StatefulWidget {
  const _Open({required this.open, required this.onChanged, required this.child});
  final bool open;
  final ValueChanged<bool>? onChanged;
  final Widget child;

  @override
  State<_Open> createState() => _OpenState();
}

final class _OpenState extends State<_Open> {
  @override
  void didUpdateWidget(_Open old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onChanged?.call(widget.open));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// The whole screen.

bool _full = false;

/// A swipe down has the picture on its way to Now Playing's frame, which
/// shows the cover meanwhile, so the picture comes home to an empty frame.
final _away = ValueNotifier(false);

/// Now Playing's frame, where a picture swiped down goes home to.
_WatchFrameState? _home;

/// How close two clicks on the picture must be to toggle full screen.
const _doubleClick = Duration(milliseconds: 400);

/// A computer's window or browser fills the display; a phone or tablet is the
/// screen, and turns.
bool get _computer => Platform.isMacOS || Platform.isWindows || Platform.isLinux || (kIsWeb && browserDevice == null);

/// Whether a tap of [kind] should behave like a mouse click (play/pause, and
/// twice for full screen) rather than a finger tap. Semantics taps on desktop
/// web report [PointerDeviceKind.unknown].
bool _mouseTap(PointerDeviceKind kind) => kind == PointerDeviceKind.mouse || (kind == PointerDeviceKind.unknown && _computer);

/// The picture on the whole screen, until Esc, F, back or, upright on a
/// touch screen, a swipe down.
Future<void> showWatchFullscreen(BuildContext context) async {
  if (_full || !Services.of(context).watch.offered) return;
  doneTyping();
  _full = true;
  final navigator = Navigator.of(context, rootNavigator: true);
  var leaving = false;
  late final VoidCallback leaveDisplay;
  late final PageRouteBuilder<void> route;
  void leave() {
    if (leaving) return;
    leaving = true;
    leaveDisplay();
    if (route.isCurrent) {
      navigator.maybePop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }
  // Called synchronously inside the click, double-click or key press so
  // browsers grant Fullscreen API user activation.
  leaveDisplay = enterDisplayFullscreen(onExited: leave);
  route = PageRouteBuilder<void>(
    // A swipe down shows Now Playing through it.
    opaque: _computer,
    transitionDuration: const Duration(milliseconds: 200),
    reverseTransitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (_, _, _) => _Fullscreen(onLeave: leave),
    transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
  );
  try {
    await navigator.push(route);
  } finally {
    leaving = true;
    leaveDisplay();
    _full = false;
    _away.value = false;
  }
}

/// Speed or sharpness, choosing on a touch screen.
enum _Choosing { speed, quality }

/// Where a swipe down has the picture: moved by [offset] and scaled by
/// [scale] about its middle, its corners [radius] round on screen, over
/// black at [backdrop].
typedef _Pose = ({Offset offset, double scale, double radius, double backdrop});

const _Pose _still = (offset: Offset.zero, scale: 1, radius: 0, backdrop: 1);

_Pose _between(_Pose a, _Pose b, double t) => (
  offset: Offset.lerp(a.offset, b.offset, t)!,
  scale: lerpDouble(a.scale, b.scale, t)!,
  radius: max(0, lerpDouble(a.radius, b.radius, t)!),
  backdrop: lerpDouble(a.backdrop, b.backdrop, t)!.clamp(0.0, 1.0),
);

/// The springs a swiped picture settles on once the finger lets go: no
/// overshoot home, a little on the way back.
const _homeSpring = SpringDescription(mass: 1, stiffness: 320, damping: 36);
const _backSpring = SpringDescription(mass: 1, stiffness: 420, damping: 36);

/// A chosen choice, or a button held while its choices are open.
const _held = Color(0x1FFFFFFF);

Widget _shade(AlignmentGeometry from, AlignmentGeometry to, Widget child) => DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(begin: from, end: to, colors: const [Color(0xCC000000), Color(0x00000000)]),
  ),
  child: child,
);

final class _Fullscreen extends StatefulWidget {
  const _Fullscreen({required this.onLeave});
  final VoidCallback onLeave;

  @override
  State<_Fullscreen> createState() => _FullscreenState();
}

final class _FullscreenState extends State<_Fullscreen> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _rest = Duration(seconds: 3);
  bool _shown = true;
  bool _controlsMounted = true;
  bool _menu = false;
  _Choosing? _choosing;
  Timer? _hide;
  DateTime? _clicked;

  /// The player and the picture, which say when the screen stays on.
  late final Listenable _playback;

  /// The screen is kept on (wakelock.dart).
  bool _screenOn = false;

  _Pose _pose = _still;

  /// Where the finger holds the picture, less where the picture was then.
  Offset? _grip;
  late final AnimationController _settle = AnimationController.unbounded(vsync: this);
  _Pose? _from;
  _Pose? _to;
  double _cap = double.infinity;

  bool get _swiping => _grip != null || _settle.isAnimating;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settle.addListener(() {
      final from = _from;
      final to = _to;
      if (from != null && to != null) setState(() => _pose = _between(from, to, min(_settle.value, _cap)));
    });
    final s = Services.of(context);
    _playback = Listenable.merge([s.player, s.watch])..addListener(_keepScreen);
    _keepScreen();
    _wake();
  }

  /// A device turned under a finger lets the picture go.
  @override
  void didChangeMetrics() {
    if (_grip != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _let(Velocity.zero);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _keepScreen();

  /// The screen stays on while the picture plays here, in sight: not
  /// paused, not on the Audio tab, not with the app hidden. Let go as the
  /// app hides and asked for again as it comes back, so an Android activity
  /// made meanwhile has it too.
  void _keepScreen() {
    if (!mounted) return;
    final s = Services.of(context);
    final inSight = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => false,
      _ => true,
    };
    final on = inSight && s.player.playing && s.watch.offered;
    if (on == _screenOn) return;
    _screenOn = on;
    unawaited(keepScreenOn(on));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _playback.removeListener(_keepScreen);
    if (_screenOn) unawaited(keepScreenOn(false));
    _hide?.cancel();
    _settle.dispose();
    super.dispose();
  }

  void _wake() {
    if (_swiping) return;
    if (!_shown || !_controlsMounted) {
      setState(() {
        _shown = true;
        _controlsMounted = true;
      });
    }
    _hide?.cancel();
    _hide = Timer(_rest, () {
      if (!mounted || _swiping) return;
      // Paused or choosing, they stay.
      if (_menu || _choosing != null || !Services.of(context).player.playing) return _wake();
      setState(() => _shown = false);
    });
  }

  void _leave() => widget.onLeave();

  void _click(PointerDeviceKind kind) {
    if (!_mouseTap(kind)) {
      if (_choosing != null) {
        setState(() => _choosing = null);
        _wake();
      } else if (_shown) {
        _hide?.cancel();
        setState(() => _shown = false);
      } else {
        _wake();
      }
      return;
    }
    unawaited(Services.of(context).player.toggle());
    final now = DateTime.now();
    final twice = _clicked != null && now.difference(_clicked!) < _doubleClick;
    _clicked = twice ? null : now;
    if (twice) {
      _leave();
    } else {
      _wake();
    }
  }

  // Swiping down, upright on a touch screen.

  /// The half of the screen that stands, of a phone half closed as a laptop:
  /// the picture's, with the controls on the half that lies, where they stay.
  Rect? _standing(Size screen) => switch (foldOf(context)) {
    (:final at, upright: false, bent: true) when !_computer => Rect.fromLTRB(0, 0, screen.width, at.top),
    _ => null,
  };

  /// Where the picture rests: as large as fits, in the middle, or down by the
  /// controls, clear of the camera.
  Rect _resting(Size screen) {
    final standing = _standing(screen);
    final room = standing ?? Offset.zero & screen;
    final fitted = applyBoxFit(BoxFit.contain, Size(Services.of(context).watch.aspect, 1), room.size).destination;
    return (standing == null ? Alignment.center : Alignment.bottomCenter).inscribe(fitted, room);
  }

  /// Now Playing's frame on the screen, if it's there.
  Rect? _frame() {
    final home = _home;
    if (home == null || !home.mounted) return null;
    final box = home.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  double get _homeRadius => _home?.widget.radius ?? 18;

  void _grab(DragStartDetails d) {
    _settle.stop();
    _hide?.cancel();
    _away.value = true;
    setState(() {
      _grip = d.globalPosition - _pose.offset;
      _shown = false;
      _choosing = null;
    });
  }

  /// The picture goes where the finger takes it, shrinking as it goes down,
  /// its corners rounding and the black thinning to Now Playing.
  void _drag(DragUpdateDetails d) {
    final grip = _grip;
    if (grip == null) return;
    final height = MediaQuery.sizeOf(context).height;
    final moved = d.globalPosition - grip;
    final down = max(0.0, moved.dy);
    setState(() => _pose = (
      offset: Offset(moved.dx, down),
      scale: 1 - 0.4 * (down / height).clamp(0.0, 1.0),
      radius: (down / 4).clamp(0.0, _homeRadius),
      backdrop: 1 - (down / (height * 0.4)).clamp(0.0, 1.0),
    ));
  }

  /// A flick goes its way; a finger that stopped goes the nearer way: home
  /// past a fifth of the screen, else back.
  void _let(Velocity velocity) {
    if (_grip == null) return;
    _grip = null;
    final v = velocity.pixelsPerSecond;
    final screen = MediaQuery.sizeOf(context);
    final home = v.dy > 400 || (v.dy > -400 && _pose.offset.dy > screen.height * 0.2);
    if (!home) return _settleTo(_still, v, _backSpring, leave: false);
    final rest = _resting(screen);
    final frame = _frame();
    final _Pose to = frame == null || rest.isEmpty || !frame.overlaps(Offset.zero & screen)
      // No frame in sight: down and away.
      ? (offset: Offset(_pose.offset.dx, screen.height), scale: _pose.scale, radius: _pose.radius, backdrop: 0)
      : (offset: frame.center - rest.center, scale: frame.width / rest.width, radius: _homeRadius, backdrop: 0);
    _settleTo(to, v, _homeSpring, leave: true);
  }

  void _settleTo(_Pose to, Offset velocity, SpringDescription spring, {required bool leave}) {
    void done() {
      if (leave) {
        _leave();
      } else {
        _away.value = false;
        setState(() => _pose = _still);
      }
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _pose = to);
      return done();
    }
    final from = _pose;
    final way = to.offset - from.offset;
    // The finger's speed along the way the picture goes, in ways a second.
    final speed = way.distanceSquared < 1 ? 0.0 : (velocity.dx * way.dx + velocity.dy * way.dy) / way.distanceSquared;
    _from = from;
    _to = to;
    // The frame is where it lands, not past it.
    _cap = leave ? 1 : double.infinity;
    _settle.value = 0;
    unawaited(_settle.animateWith(SpringSimulation(spring, 0, 1, speed)).then((_) {
      if (mounted) done();
    }));
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final screen = MediaQuery.sizeOf(context);
    final swipes = !_computer && MediaQuery.orientationOf(context) == Orientation.portrait;
    final standing = _standing(screen);
    final shown = _shown || standing != null;
    // On the picture, wherever it has the screen.
    Widget over(Widget child) =>
      standing == null ? child : Positioned.fromRect(rect: standing, child: Stack(fit: StackFit.expand, children: [child]));
    return Keys(
      bindings: [
        (on: const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false), run: _leave, typing: true),
        (on: const SingleActivator(LogicalKeyboardKey.keyF, includeRepeats: false), run: _leave, typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.keyC), run: () => toggleCaptions(s), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowLeft), run: () => unawaited(s.player.rewind()), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowRight), run: () => unawaited(s.player.fastForward()), typing: false),
        ...tenthKeys(s.player),
      ],
      child: brand.bars(
        brand.Palette.ink,
        child: Material(
          type: MaterialType.transparency,
          child: ColoredBox(
            color: const Color(0xFF000000).withValues(alpha: _pose.backdrop),
            child: ListenableBuilder(
              listenable: Listenable.merge([s.player, s.watch, s.player.jumped]),
              builder: (context, _) {
                final e = s.player.current;
                // Another episode, without a picture; or nothing.
                if (e == null || !s.watch.offered) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (context.mounted && (ModalRoute.of(context)?.isCurrent ?? false)) _leave();
                  });
                }
                final picture = Semantics(label: 'Video', child: const WatchPicture(cover: SizedBox.expand(), priority: 2));
                final pose = _pose;
                final scale = max(pose.scale, 0.01);
                return MouseRegion(
                  cursor: _shown ? MouseCursor.defer : SystemMouseCursors.none,
                  onHover: (_) => _wake(),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _click(d.kind),
                    onVerticalDragStart: swipes ? _grab : null,
                    onVerticalDragUpdate: swipes ? _drag : null,
                    onVerticalDragEnd: swipes ? (d) => _let(d.velocity) : null,
                    onVerticalDragCancel: swipes ? () => _let(Velocity.zero) : null,
                    child: Stack(fit: StackFit.expand, children: [
                      if (_computer)
                        picture
                      else
                        // Its own shape, so a swipe moves the picture and
                        // not black around it.
                        Positioned.fromRect(
                          rect: _resting(screen),
                          child: Transform(
                            alignment: Alignment.center,
                            transform: Matrix4.translationValues(pose.offset.dx, pose.offset.dy, 0)..multiply(Matrix4.diagonal3Values(scale, scale, 1)),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(pose.radius / scale),
                              clipBehavior: pose.radius > 0 ? Clip.antiAlias : Clip.none,
                              child: picture,
                            ),
                          ),
                        ),
                      if (!_swiping)
                        over(_captions(
                          s,
                          size: _computer ? 26 : 19,
                          bottom: standing != null ? 16 : shown || s.player.jumped.value != null ? (_computer ? 150 : 120) : 40,
                        )),
                      if (!_swiping) over(const WatchNotice()),
                      if (e != null && !shown && !_swiping) _jumpBar(s.player),
                      // With animations off they go at once: a fade of no
                      // length would end inside this build, where its onEnd
                      // can't set state.
                      if (e != null && standing != null && !_swiping)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: foldOf(context)!.at.bottom,
                          bottom: 0,
                          child: MediaQuery.removePadding(context: context, removeTop: true, child: _touchControls(context, s, onPicture: false)),
                        )
                      else if (e != null && (_shown || (_controlsMounted && !still)))
                        AnimatedOpacity(
                          opacity: _shown ? 1 : 0,
                          duration: still ? Duration.zero : const Duration(milliseconds: 200),
                          onEnd: () {
                            if (!_shown && _controlsMounted && mounted) setState(() => _controlsMounted = false);
                          },
                          child: IgnorePointer(
                            ignoring: !_shown,
                            child: Listener(
                              onPointerDown: (_) => _wake(),
                              child: _computer ? _controls(context, s) : _touchControls(context, s),
                            ),
                          ),
                        ),
                    ]),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// With the controls away, a jump by a key or headphones brings up the
  /// scrubber alone, where it is among them, until the listener rests.
  Widget _jumpBar(Player player) => IgnorePointer(
    child: ExcludeSemantics(
      child: Jumps<Jump>(
        player: player,
        builder: (context, _, shown) => Opacity(
          opacity: shown,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _shade(
              Alignment.bottomCenter,
              Alignment.topCenter,
              SafeArea(
                top: false,
                child: _computer
                  ? Padding(
                      padding: _computerBar + const EdgeInsets.only(bottom: _computerGap + _computerPlay),
                      child: Scrubber(player: player),
                    )
                  : Padding(padding: _touchBar, child: Scrubber(player: player, actions: const [])),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// Around the scrubber and what's with it, at the bottom of the screen.
  static const _computerBar = EdgeInsets.fromLTRB(24, 48, 24, 16);
  static const _touchBar = EdgeInsets.fromLTRB(12, 24, 12, 0);

  /// Between a computer's scrubber and the row under it, as tall as play.
  static const _computerGap = 4.0;
  static const _computerPlay = 56.0;

  /// A computer's: the title at the top; the scrubber and one row of speed,
  /// transport, sharpness and leaving at the bottom.
  Widget _controls(BuildContext context, Services s) {
    final text = Theme.of(context).textTheme;
    final settings = s.library.settings;
    final player = s.player;
    final e = player.current!;
    return Column(children: [
      _shade(
        Alignment.topCenter,
        Alignment.bottomCenter,
        Padding(
          // A full window has no title bar to keep clear of.
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: Row(children: [
            inkIcon(Glyphs.chevronDown, 'Leave full screen (Esc)', () async => _leave(), size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(color: brand.snow)),
                Text(e.from, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall!.copyWith(color: brand.snowSoft)),
              ]),
            ),
          ]),
        ),
      ),
      const Spacer(),
      _shade(
        Alignment.bottomCenter,
        Alignment.topCenter,
        SafeArea(
          top: false,
          child: Padding(
            padding: _computerBar,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Scrubber(player: player),
              const SizedBox(height: _computerGap),
              Row(children: [
                Expanded(child: Align(alignment: Alignment.centerLeft, child: SpeedButton(player: player, inline: true))),
                inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind, size: 30),
                const SizedBox(width: 10),
                InkPlay(player: player, size: _computerPlay),
                const SizedBox(width: 10),
                inkIcon(skipIcon(settings.skipForward, forward: true), 'Forward ${settings.skipForward.inSeconds} seconds', player.fastForward, size: 30),
                Expanded(
                  // Smaller, rather than past the edge, in a browser window
                  // narrower than a computer's can be (MainFlutterWindow.swift).
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      _captionsButton(s, size: 24),
                      QualityButton(onOpen: (open) {
                        _menu = open;
                        _wake();
                      }),
                      inkIcon(Glyphs.collapse, 'Leave full screen (F)', () async => _leave(), size: 22),
                    ]),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    ]);
  }

  /// A phone's or tablet's: the title at the top, the transport in the
  /// middle of the dimmed picture, and at the very bottom the bar under one
  /// row of the time, speed, sharpness and leaving. Every target is 44
  /// points at least. Not [onPicture], they have the half of the phone under
  /// it ([_standing]).
  Widget _touchControls(BuildContext context, Services s, {bool onPicture = true}) {
    final text = Theme.of(context).textTheme;
    final settings = s.library.settings;
    final player = s.player;
    final watch = s.watch;
    final e = player.current!;
    final choosing = _choosing;
    final still = MediaQuery.disableAnimationsOf(context);
    return Stack(fit: StackFit.expand, children: [
      // Enough to read the transport over any picture.
      if (onPicture) const IgnorePointer(child: ColoredBox(color: Color(0x59000000))),
      Column(children: [
        _shade(
          Alignment.topCenter,
          Alignment.bottomCenter,
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 24),
              child: Row(children: [
                inkIcon(Glyphs.chevronDown, 'Leave full screen', () async => _leave(), size: 28),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(color: brand.snow)),
                    Text(e.from, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall!.copyWith(color: brand.snowSoft)),
                  ]),
                ),
              ]),
            ),
          ),
        ),
        const Spacer(),
        _shade(
          Alignment.bottomCenter,
          Alignment.topCenter,
          SafeArea(
            top: false,
            child: Padding(
              padding: _touchBar,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (choosing != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Align(alignment: AlignmentDirectional.centerEnd, child: IntrinsicWidth(child: _choices(context, s, choosing))),
                  ),
                Scrubber(player: player, actions: [
                  _captionsButton(s, size: 24),
                  _flat(speedLabel(player.speed), 'Playback speed', _Choosing.speed),
                  if (watch.choices.length > 1)
                    _flat(watch.pinned == null ? 'Auto' : watch.rendition?.name ?? '${watch.pinned}p', 'Video quality', _Choosing.quality),
                  inkIcon(Glyphs.collapse, 'Leave full screen', () async => _leave(), size: 22),
                ]),
              ]),
            ),
          ),
        ),
      ]),
      // Out of the way of the choices, on a phone held sideways.
      AnimatedOpacity(
        opacity: choosing == null ? 1 : 0,
        duration: still ? Duration.zero : brand.quick,
        child: IgnorePointer(
          ignoring: choosing != null,
          child: Center(
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind, size: 36),
              const SizedBox(width: 36),
              InkPlay(player: player, size: 68),
              const SizedBox(width: 36),
              inkIcon(skipIcon(settings.skipForward, forward: true), 'Forward ${settings.skipForward.inSeconds} seconds', player.fastForward, size: 36),
            ]),
          ),
        ),
      ),
    ]);
  }

  /// Speed or sharpness in the bottom row: plain words, held while their
  /// choices are open.
  Widget _flat(String label, String tip, _Choosing which) {
    final open = _choosing == which;
    return Semantics(
      label: tip,
      expanded: open,
      child: TextButton(
        onPressed: () {
          setState(() => _choosing = open ? null : which);
          _wake();
        },
        style: TextButton.styleFrom(
          foregroundColor: brand.snow,
          // The Opaque Fade Rule: the held fill fades from itself at alpha 0.
          backgroundColor: open ? _held : _held.withAlpha(0),
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: const StadiumBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        child: Text(label),
      ),
    );
  }

  /// The choices of [which] as one strip of 44-point chips, wrapping where
  /// the screen is narrow: a menu of them wouldn't fit a phone held sideways.
  Widget _choices(BuildContext context, Services s, _Choosing which) {
    final player = s.player;
    final watch = s.watch;
    final style = Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]);
    Widget chip(String label, bool on, VoidCallback pick) => Semantics(
      selected: on,
      child: TextButton(
        onPressed: () {
          pick();
          setState(() => _choosing = null);
          _wake();
        },
        style: TextButton.styleFrom(
          foregroundColor: on ? brand.snow : brand.snowSoft,
          backgroundColor: on ? _held : _held.withAlpha(0),
          minimumSize: const Size(52, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: const StadiumBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: style,
        ),
        child: Text(label),
      ),
    );
    final (title, chips) = switch (which) {
      _Choosing.speed => ('Playback speed', [
        for (final v in speeds) chip(speedLabel(v), (v - player.speed).abs() < 0.01, () => unawaited(player.setSpeed(v))),
      ]),
      _Choosing.quality => ('Video quality', [
        chip(
          watch.pinned == null && watch.rendition != null ? 'Auto · ${watch.rendition!.name}' : 'Auto',
          watch.pinned == null,
          () => watch.pin(null),
        ),
        for (final c in watch.choices) chip(c.name, watch.pinned == c.lines, () => watch.pin(c.lines)),
      ]),
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: brand.inkFloat, borderRadius: BorderRadius.circular(14), border: Border.all(color: brand.inkLine)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(title, style: Theme.of(context).textTheme.labelSmall!.copyWith(color: brand.snowSoft, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 4),
          // No spacing: a wrap's natural width leaves it out.
          Wrap(children: chips),
        ]),
      ),
    );
  }
}
