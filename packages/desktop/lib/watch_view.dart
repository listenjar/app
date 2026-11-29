// What shows the picture (watch.dart): its frame in Now Playing and the mini
// player, the Video and Audio tabs over it, and the whole screen of it.
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show Application, Window, WindowManager;

import 'keys.dart';
import 'marks.dart';
import 'menu.dart';
import 'now_playing.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'watch.dart';

/// Video or Audio, for the show of the episode playing.
final class WatchTabs extends StatelessWidget {
  const WatchTabs({super.key, required this.watching, required this.onChanged});
  final bool watching;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    Widget segment(bool video, Glyph icon, String label) {
      final on = watching == video;
      return Semantics(
        selected: on,
        child: TextButton(
          onPressed: () => onChanged(video),
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
            backgroundColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
            overlayColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
            foregroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: brand.snow, WidgetState.any: on ? brand.snow : brand.snowSoft}),
            textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14)),
            shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
            GlyphIcon(icon, size: 18, color: on ? brand.accentLight : brand.snowSoft),
            const SizedBox(width: 8),
            Text(label),
          ]),
        ),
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
  const WatchPicture({super.key, required this.cover, this.opens = true, this.fit = BoxFit.contain});
  final Widget cover;

  /// Watching has begun: the mini player shows the picture from now on.
  final bool opens;
  final BoxFit fit;

  @override
  State<WatchPicture> createState() => _WatchPictureState();
}

final class _WatchPictureState extends State<WatchPicture> {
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
            if (picture == null || widget.fit == BoxFit.contain) widget.cover,
            AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
              layoutBuilder: (child, before) => Stack(fit: StackFit.expand, children: [...before, ?child]),
              child: picture == null
                ? const SizedBox.shrink()
                : ColoredBox(
                    key: const ValueKey('picture'),
                    color: const Color(0xFF000000),
                    child: picture.view(),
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
  void dispose() {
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
    final twice = _clicked != null && now.difference(_clicked!) < const Duration(milliseconds: 320);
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
            onTapUp: (d) => d.kind == PointerDeviceKind.mouse ? _click() : _peek(),
            child: Semantics(label: 'Video', child: WatchPicture(cover: widget.cover)),
          ),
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
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.all(compact ? 10 : 24),
            child: DecoratedBox(
              decoration: BoxDecoration(color: brand.glassDark, borderRadius: BorderRadius.circular(14)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(problem, style: text.bodySmall!.copyWith(color: brand.snow))),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: s.watch.retry,
                    style: TextButton.styleFrom(foregroundColor: brand.accentLight),
                    child: const Text('Try again'),
                  ),
                ]),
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

/// The picture on the whole screen, until Esc, F or back.
Future<void> showWatchFullscreen(BuildContext context) async {
  if (_full || !Services.of(context).watch.offered) return;
  _full = true;
  try {
    await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, _, _) => const _Fullscreen(),
      transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
    ));
  } finally {
    _full = false;
  }
}

final class _Fullscreen extends StatefulWidget {
  const _Fullscreen();

  @override
  State<_Fullscreen> createState() => _FullscreenState();
}

final class _FullscreenState extends State<_Fullscreen> with WidgetsBindingObserver {
  static const _rest = Duration(seconds: 3);
  bool _shown = true;
  bool _menu = false;
  Timer? _hide;
  DateTime? _clicked;
  Window? _window;
  Timer? _resized;
  bool _entered = false;
  bool _turned = false;
  bool _upright = false;

  /// The one that turned the device last: it alone lets it go.
  static _FullscreenState? _last;

  bool get _computer => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wake();
    // Not from here: the window resizes, and tells Flutter so, before the
    // call returns, and Flutter is building.
    unawaited(Future(_enter));
  }

  /// The window left full screen by its own button or menu: so does this.
  @override
  void didChangeMetrics() {
    final window = _window;
    if (window == null) return;
    _resized?.cancel();
    _resized = Timer(const Duration(seconds: 1), () {
      if (!mounted) return;
      if (window.isFullScreen) {
        _entered = true;
      } else if (_entered) {
        _leave();
      }
    });
  }

  Future<void> _enter() async {
    if (!mounted || Platform.environment.containsKey('FLUTTER_TEST')) return;
    if (_computer) {
      final window = Application.instance.getPrimaryWindow() ?? WindowManager.instance.getCurrent();
      // One that was full already stays so.
      if (window == null || window.isFullScreen) return;
      _window = window..isFullScreen = true;
      return;
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (!mounted || Services.of(context).watch.aspect < 1) return;
    _turned = true;
    _last = this;
    _upright = MediaQuery.orientationOf(context) == Orientation.portrait;
    await SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }

  /// Back to how the device was held. iOS stays in landscape while that's
  /// allowed, so it isn't at first.
  Future<void> _turnBack() async {
    if (_upright) {
      await SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    if (!identical(_last, this)) return;
    await SystemChrome.setPreferredOrientations(const []);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    _resized?.cancel();
    if (_window case final window?) Timer.run(() => window.isFullScreen = false);
    if (!_computer) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      if (_turned) unawaited(_turnBack());
    }
    super.dispose();
  }

  void _wake() {
    if (!_shown) setState(() => _shown = true);
    _hide?.cancel();
    _hide = Timer(_rest, () {
      // Paused, they stay.
      if (!mounted || _menu || !Services.of(context).player.playing) return _wake();
      setState(() => _shown = false);
    });
  }

  void _leave() => Navigator.of(context).maybePop();

  void _click(PointerDeviceKind kind) {
    if (kind != PointerDeviceKind.mouse) {
      if (_shown) {
        _hide?.cancel();
        setState(() => _shown = false);
      } else {
        _wake();
      }
      return;
    }
    unawaited(Services.of(context).player.toggle());
    final now = DateTime.now();
    final twice = _clicked != null && now.difference(_clicked!) < const Duration(milliseconds: 320);
    _clicked = twice ? null : now;
    if (twice) _leave();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    return Keys(
      bindings: [
        (on: const SingleActivator(LogicalKeyboardKey.escape), run: _leave, typing: true),
        (on: const SingleActivator(LogicalKeyboardKey.keyF), run: _leave, typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowLeft), run: () => unawaited(s.player.rewind()), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowRight), run: () => unawaited(s.player.fastForward()), typing: false),
      ],
      child: AnnotatedRegion(
        value: SystemUiOverlayStyle.light,
        child: Material(
          color: const Color(0xFF000000),
          child: ListenableBuilder(
            listenable: Listenable.merge([s.player, s.watch]),
            builder: (context, _) {
              final e = s.player.current;
              // Another episode, without a picture; or nothing.
              if (e == null || !s.watch.offered) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.of(context).pop();
                });
              }
              return MouseRegion(
                cursor: _shown ? MouseCursor.defer : SystemMouseCursors.none,
                onHover: (_) => _wake(),
                child: Stack(fit: StackFit.expand, children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _click(d.kind),
                    child: Semantics(label: 'Video', child: const WatchPicture(cover: SizedBox.expand())),
                  ),
                  const WatchNotice(),
                  if (e != null)
                    AnimatedOpacity(
                      opacity: _shown ? 1 : 0,
                      duration: still ? Duration.zero : const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !_shown,
                        child: Listener(onPointerDown: (_) => _wake(), child: _controls(context, s)),
                      ),
                    ),
                ]),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, Services s) {
    final text = Theme.of(context).textTheme;
    final settings = s.library.settings;
    final player = s.player;
    final e = player.current!;
    Widget shade(AlignmentGeometry from, AlignmentGeometry to, Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: from, end: to, colors: const [Color(0xCC000000), Color(0x00000000)]),
      ),
      child: child,
    );
    return Column(children: [
      shade(
        Alignment.topCenter,
        Alignment.bottomCenter,
        SafeArea(
          // A full window has no title bar to keep clear of.
          top: !_computer,
          bottom: false,
          child: Padding(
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
      ),
      const Spacer(),
      shade(
        Alignment.bottomCenter,
        Alignment.topCenter,
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 48, 24, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Scrubber(player: player),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(child: Align(alignment: Alignment.centerLeft, child: SpeedButton(player: player, inline: true))),
                inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind, size: 30),
                const SizedBox(width: 10),
                InkPlay(player: player, size: 56),
                const SizedBox(width: 10),
                inkIcon(skipIcon(settings.skipForward, forward: true), 'Forward ${settings.skipForward.inSeconds} seconds', player.fastForward, size: 30),
                Expanded(
                  child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    QualityButton(onOpen: (open) {
                      _menu = open;
                      _wake();
                    }),
                    inkIcon(Glyphs.collapse, 'Leave full screen (F)', () async => _leave(), size: 22),
                  ]),
                ),
              ]),
            ]),
          ),
        ),
      ),
    ]);
  }
}
