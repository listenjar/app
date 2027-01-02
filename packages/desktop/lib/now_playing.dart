// What's playing, on ink (DESIGN.md: ink carries the moments that sell
// listening): the mini player under every section, and Now Playing, which
// it opens. Now Playing holds the cover, or the video (watch_view.dart), the scrubber, skip and play, the
// speed, the sleep timer, and in tabs the transcript (transcript_view.dart), a
// video's chapters, the show notes and, last, Up Next (up_next.dart): beside
// the player on a wide window, under it on a narrow one.
import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart' show ValueListenable, defaultTargetPlatform, listEquals;
import 'package:flutter/gestures.dart' show GestureBinding, PointerDeviceKind, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'addresses.dart' show sharedEpisodeAddress;
import 'backend/api.dart' show Plan;
import 'chapters.dart';
import 'duo.dart' show foldOf;
import 'follow_note.dart' show notesOver;
import 'jump_pill.dart';
import 'keys.dart';
import 'library.dart';
import 'links.dart' show youTubeVideoUrl;
import 'marks.dart';
import 'menu.dart';
import 'player.dart';
import 'share_sheet.dart' show showShareSheet;
import 'shared_links.dart' show addVideoToOwnPodcast, followShow, openChannelOf, ownPodcasts;
import 'sleeve.dart' show Glass;
import 'theme.dart' as brand;
import 'transcript_view.dart';
import 'transcripts.dart';
import 'ui.dart';
import 'up_next.dart';
import 'watch_view.dart';
import 'human_check.dart';
import 'youtube.dart' show wantsYouTube, youTubeSignInNote, youTubeSignInShort;

/// Opens Now Playing over the window, rising from the mini player; open
/// already, goes back to it from whatever is over it.
Future<void> showNowPlaying(BuildContext context) {
  doneTyping();
  final navigator = Navigator.of(context, rootNavigator: true);
  if (_NowPlayingRoute._shown case final shown? when shown.isActive && shown.navigator == navigator) {
    navigator.popUntil((route) => route == shown);
    return shown.popped;
  }
  return navigator.push(_NowPlayingRoute());
}

/// Now Playing's page: it rises from the mini player, and a swipe down
/// carries it under the finger, back down to the mini player when let go
/// low enough or flicked down, back up otherwise. A swipe up on the mini
/// player lifts it out the same way.
final class _NowPlayingRoute extends PageRoute<void> {
  /// The one last opened, until it's gone.
  static _NowPlayingRoute? _shown;

  @override
  void install() {
    super.install();
    _shown = this;
  }

  /// Leaves the page, with nothing loaded to show: from under whatever is
  /// over it (an episode's notes, a menu), which stays.
  void leave() {
    if (isCurrent) {
      unawaited(navigator!.maybePop());
    } else if (isActive) {
      navigator!.removeRoute(this);
    }
  }

  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 320);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => const NowPlaying();

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final Animation<double> position;
    var opacity = kAlwaysCompleteAnimation;
    if (navigator?.userGestureInProgress ?? false) {
      // Under a finger, the page is wherever the finger put it.
      position = animation;
    } else if (MediaQuery.disableAnimationsOf(context)) {
      position = kAlwaysCompleteAnimation;
      opacity = animation;
    } else {
      position = CurvedAnimation(parent: animation, curve: brand.easeOutExpo, reverseCurve: Curves.easeInCubic);
    }
    // One shape of tree throughout: moved to another, the page's scroll views
    // would make new positions, and the swipe's would no longer hold it.
    return SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(position),
      child: FadeTransition(opacity: opacity, child: child),
    );
  }

  /// Pushes Now Playing [value] of the way up, where a swipe up out of the
  /// mini player let it go at [velocity], and settles it as [release] does.
  static void _letGo(BuildContext context, double value, double velocity) {
    final nav = Navigator.of(context, rootNavigator: true);
    final route = _NowPlayingRoute();
    unawaited(nav.push(route));
    final c = route.controller!..value = value;
    if (!route._grab(route)) {
      unawaited(c.forward());
      return;
    }
    route._lifted = true;
    route.release(velocity, route);
  }

  /// What holds the page: the scroll view or the handle the swipe started
  /// on, so another one letting go doesn't drop it.
  Object? _holder;

  /// Whether the swipe holding the page started at the mini player.
  bool _lifted = false;

  /// The height the page travels, the window's, from when the swipe began.
  double _height = 0;

  /// Whether [holder]'s swipe holds the page.
  bool heldBy(Object holder) => _holder == holder;

  bool _grab(Object holder) {
    final nav = navigator;
    final height = nav?.context.size?.height ?? 0;
    if (nav == null || height <= 0 || !isCurrent || nav.userGestureInProgress) return false;
    _holder = holder;
    _height = height;
    nav.didStartUserGesture();
    return true;
  }

  /// Moves the page down by [dy] logical pixels, up when negative, no higher
  /// than open, for [holder]; returns how much of [dy] it took. A swipe
  /// starts only going down.
  double swipe(double dy, Object holder) {
    if (_holder == null && (dy <= 0 || !_grab(holder))) return 0;
    if (_holder != holder) return 0;
    final c = controller!;
    final before = c.value;
    c.value = (before - dy / _height).clamp(0.0, 1.0);
    return (before - c.value) * _height;
  }

  /// Lets [holder]'s swipe go with the finger moving down at [velocity]
  /// logical pixels a second: a flick goes the way it points; a page let go
  /// a third of the way from where the swipe started goes on, anything else
  /// back.
  void release(double velocity, Object holder) {
    if (_holder != holder) return;
    _holder = null;
    final nav = navigator!;
    final c = controller!;
    final height = _height;
    const flick = 400.0;
    final down = velocity > flick || (velocity > -flick && c.value < (_lifted ? 1 / 3 : 2 / 3));
    _lifted = false;
    if (down) {
      nav.pop();
      // At or a hair above the bottom (from _letGo too), the pop's own way
      // down takes no time: it lands at once and disposes `c`, and there is
      // nothing to animate.
      if (c.isDismissed) return nav.didStopUserGesture();
      c.animateBack(0, duration: _settle(c.value * height, velocity), curve: Curves.easeOutCubic);
    } else {
      c.animateTo(1, duration: _settle((1 - c.value) * height, -velocity), curve: Curves.easeOutCubic);
    }
    // The page stays linear till it lands, so the curve doesn't jump it.
    if (!c.isAnimating) return nav.didStopUserGesture();
    late final AnimationStatusListener landed;
    landed = (status) {
      if (status.isAnimating) return;
      c.removeStatusListener(landed);
      nav.didStopUserGesture();
    };
    c.addStatusListener(landed);
  }

  /// How long [px] takes to cover leaving at [speed]: an ease out cubic
  /// starts at three times its average speed.
  static Duration _settle(double px, double speed) {
    final seconds = 3 * px / (speed < 1500 ? 1500 : speed);
    return Duration(milliseconds: (seconds * 1000).clamp(140, 360).round());
  }

  @override
  void dispose() {
    if (_shown == this) _shown = null;
    if (_holder != null) navigator?.didStopUserGesture();
    super.dispose();
  }
}

/// Lets a swipe down past the top of a scroll view carry Now Playing down,
/// and a swipe back up lift it before the content scrolls.
final class _SwipePhysics extends ScrollPhysics {
  const _SwipePhysics(this.route, {super.parent});
  final _NowPlayingRoute route;

  @override
  _SwipePhysics applyTo(ScrollPhysics? ancestor) => _SwipePhysics(route, parent: buildParent(ancestor));

  // Content that fits still swipes the page.
  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => true;

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (offset > 0) {
      // Down: the content scrolls back to its top, then the page follows.
      final room = position.pixels > position.minScrollExtent ? position.pixels - position.minScrollExtent : 0.0;
      if (offset > room) offset = room + (offset - room - route.swipe(offset - room, position));
    } else {
      // Up: the page goes back up, then the content scrolls.
      offset -= route.swipe(offset, position);
    }
    // The page took all of it: nothing left for the content, and the
    // platform's physics only take a move.
    if (offset == 0) return 0;
    return super.applyPhysicsToUserOffset(position, offset);
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (!route.heldBy(position)) return super.createBallisticSimulation(position, velocity);
    route.release(-velocity, position);
    return super.createBallisticSimulation(position, 0);
  }
}

/// The icon for a skip of [d], when Material has one with that number.
Glyph skipIcon(Duration d, {required bool forward}) {
  final glyph = forward ? Glyphs.forward : Glyphs.rewind;
  final s = d.inSeconds;
  return s > 0 && s < 100 ? glyph.labelled('$s') : glyph;
}

String speedLabel(double speed) {
  final text = speed.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return '$text×';
}

// The mini player.

final class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, required this.wide});
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.player, s.watch, s.library]),
      builder: (context, _) {
        final e = s.player.current;
        final next = e == null ? s.library.queue : const <PodcastEpisode>[];
        return AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: brand.easeOutExpo,
          alignment: Alignment.topCenter,
          child: e != null
            ? _bar(context, s, e)
            : next.isNotEmpty ? _waiting(context, s, next) : const SizedBox(width: double.infinity),
        );
      },
    );
  }

  /// The episode's artwork, or its video once it's been watched, [height]
  /// tall.
  Widget _art(Services s, PodcastEpisode e, double height, double radius) {
    if (!s.watch.offered || !s.watch.opened) return Artwork(url: e.artwork, title: e.podcastTitle, size: height, radius: radius);
    final width = height * 16 / 9;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width,
        height: height,
        child: WatchPicture(opens: false, cover: Artwork(url: e.artwork, title: e.podcastTitle, size: width, height: height, radius: 0)),
      ),
    );
  }

  /// With nothing loaded and episodes in [queue]: the first of them, which
  /// play starts, over how many there are. The rest of the bar opens the list.
  Widget _waiting(BuildContext context, Services s, List<PodcastEpisode> queue) {
    final e = queue.first;
    final text = Theme.of(context).textTheme;
    void open() => showUpNext(context);
    return _ground(
      context,
      onTap: open,
      content: Row(children: [
        Artwork(url: e.artwork, title: e.podcastTitle, size: wide ? 48 : 44, radius: wide ? 10 : 9),
        SizedBox(width: wide ? 14 : 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Up Next · ${queue.length}', style: text.bodySmall!.copyWith(color: brand.snowSoft, fontSize: 12.5, height: 1.3)),
            const SizedBox(height: 2),
            Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(color: brand.snow, fontSize: 14.5)),
          ]),
        ),
        SizedBox(width: wide ? 16 : 8),
        InkPlay(player: s.player, size: wide ? 44 : 40),
        if (wide) ...[
          const SizedBox(width: 6),
          inkIcon(Glyphs.chevronUp, 'Up Next', () async => open()),
        ],
      ]),
      lift: (bar) => GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < 0) open();
        },
        child: bar,
      ),
    );
  }

  Widget _bar(BuildContext context, Services s, PodcastEpisode e) {
    final text = Theme.of(context).textTheme;
    final player = s.player;
    final settings = s.library.settings;
    final open = Navigation.of(context).openNowPlaying;
    final asked = wantsYouTube(player.error);
    final title = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(color: brand.snow, fontSize: 14.5)),
      const SizedBox(height: 2),
      Text(
        // YouTube asking is no failure: said as calmly as the button beside it.
        asked ? (wide ? youTubeSignInNote(player.error) : youTubeSignInShort) : player.problem ?? e.from,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: text.bodySmall!.copyWith(color: player.problem != null && !asked ? brand.dangerOnInk : brand.snowSoft, fontSize: 12.5, height: 1.3),
      ),
    ]);
    final play = InkPlay(player: player, size: wide ? 44 : 40);
    final way = player.errorWantsApp
      ? getTheApp(context)
      : asked
      ? youTubeSignInButton(context, label: wide ? 'Sign in to YouTube' : 'Sign in', onInk: true, then: () => unawaited(player.play()))
      : null;
    final content = switch ((wide, way)) {
      (true, final way?) => Row(children: [
          _art(s, e, 48, 10),
          const SizedBox(width: 14),
          Expanded(child: title),
          const SizedBox(width: 14),
          way,
          const SizedBox(width: 10),
          play,
          const SizedBox(width: 4),
          inkIcon(Glyphs.chevronUp, 'Now Playing', () async => open()),
        ]),
      (false, final way?) => Row(children: [
          _art(s, e, 44, 9),
          const SizedBox(width: 10),
          Expanded(child: title),
          const SizedBox(width: 8),
          way,
        ]),
      (true, null) => Row(children: [
          _art(s, e, 48, 10),
          const SizedBox(width: 14),
          Expanded(child: title),
          const SizedBox(width: 16),
          inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind),
          const SizedBox(width: 6),
          play,
          const SizedBox(width: 6),
          inkIcon(skipIcon(settings.skipForward, forward: true), 'Forward ${settings.skipForward.inSeconds} seconds', player.fastForward),
          const SizedBox(width: 18),
          if (hasVolume) VolumeButton(player: player, size: 22),
          SpeedButton(player: player),
          _SleepButton(player: player),
          inkIcon(Glyphs.chevronUp, 'Now Playing', () async => open()),
        ]),
      (false, null) => Row(children: [
          _art(s, e, 44, 9),
          const SizedBox(width: 12),
          Expanded(child: title),
          inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind),
          play,
        ]),
    };
    return _ground(
      context,
      onTap: open,
      content: content,
      // The seek strip sits over the bar's bottom edge, above the InkWell, so a
      // click or drag there seeks instead of opening Now Playing.
      over: Positioned(left: 0, right: 0, bottom: 0, height: _SeekLine.reach, child: _SeekLine(player: player)),
      past: Positioned(left: 0, right: 0, bottom: -_LinePill.past, height: JumpPill.height * JumpPill.maxScale, child: _LinePill(player: player)),
      lift: (bar) => _Lift(child: bar),
    );
  }

  /// The bar [content] sits on, with [over] on top of it, and [past] too,
  /// which may reach past its edges; a swipe up lifts it as [lift] says.
  Widget _ground(BuildContext context, {required Widget content, required VoidCallback onTap, Widget? over, Widget? past, required Widget Function(Widget bar) lift}) {
    // Over a dark page its shadow doesn't show: it's a step above, as a menu
    // is, with a hairline round it.
    final onInk = brand.Surface.of(context).onInk;
    return Padding(
      padding: wide ? const EdgeInsets.fromLTRB(16, 0, 16, 14) : const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: lift(Stack(clipBehavior: Clip.none, children: [
        DecoratedBox(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), boxShadow: const [brand.shadowFloat]),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: brand.inkSurface(
              ground: onInk ? brand.inkFloat : brand.ink,
              child: Material(
                type: MaterialType.transparency,
                child: Stack(children: [
                  InkWell(
                    onTap: onTap,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Padding(padding: EdgeInsets.fromLTRB(10, wide ? 10 : 8, 10, wide ? 8 : 6), child: content),
                      const SizedBox(height: _SeekLine.rest),
                    ]),
                  ),
                  ?over,
                  if (onInk)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), border: Border.all(color: brand.inkLine))),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
        ?past,
      ])),
    );
  }
}

/// A swipe up on the mini player lifts Now Playing out of it under the
/// finger, for any pointer: it opens when let go a third of the way up or
/// flicked up, and goes back down otherwise.
///
/// While the finger is down the page is an overlay, not yet a route: pushing
/// a route cancels every pointer down in its navigator, this finger too.
/// Letting go pushes the route from where the overlay was.
final class _Lift extends StatefulWidget {
  const _Lift({required this.child});
  final Widget child;

  @override
  State<_Lift> createState() => _LiftState();
}

final class _LiftState extends State<_Lift> with SingleTickerProviderStateMixin {
  late final _position = AnimationController(vsync: this);
  OverlayEntry? _page;
  double _height = 0;

  void _update(DragUpdateDetails d) {
    if (_page == null) {
      final nav = Navigator.of(context, rootNavigator: true);
      final height = nav.context.size?.height ?? 0;
      if (d.delta.dy >= 0 || height <= 0 || nav.userGestureInProgress) return;
      doneTyping();
      _height = height;
      _position.value = 0;
      _page = OverlayEntry(
        // A picture of the page till it's let go: it takes no pointer or
        // focus, and keeps the pointer from what's under it.
        builder: (_) => AbsorbPointer(
          child: ExcludeFocus(
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(_position),
              child: const NowPlaying(),
            ),
          ),
        ),
      );
      nav.overlay!.insert(_page!);
    }
    _position.value -= d.delta.dy / _height;
  }

  void _release(double velocity) {
    if (_drop()) _NowPlayingRoute._letGo(context, _position.value, velocity);
  }

  /// Takes the overlay away; whether there was one.
  bool _drop() {
    final page = _page;
    if (page == null) return false;
    _page = null;
    page
      ..remove()
      ..dispose();
    return true;
  }

  @override
  void dispose() {
    _drop();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragUpdate: _update,
    onVerticalDragEnd: (d) => _release(d.primaryVelocity ?? 0),
    onVerticalDragCancel: () => _release(0),
    child: widget.child,
  );
}

Widget inkIcon(Glyph icon, String tip, Future<void> Function() onPressed, {double size = 24}) => IconButton(
  tooltip: tip,
  onPressed: () => unawaited(onPressed()),
  style: IconButton.styleFrom(foregroundColor: brand.snow, hoverColor: brand.inkTile),
  icon: GlyphIcon(icon, size: size),
);

final class InkPlay extends StatelessWidget {
  const InkPlay({super.key, required this.player, required this.size});
  final Player player;
  final double size;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: player.playing ? 'Pause (Space)' : 'Play (Space)',
    waitDuration: const Duration(milliseconds: 500),
    child: SizedBox.square(
      dimension: size,
      child: IconButton(
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(backgroundColor: brand.white, foregroundColor: brand.ink, hoverColor: brand.paperDeep, shape: const CircleBorder()),
        onPressed: () => unawaited(player.toggle()),
        icon: player.loading
          ? SizedBox.square(dimension: size * 0.4, child: const CircularProgressIndicator(strokeWidth: 2.2, color: brand.ink))
          : GlyphIcon(player.playing ? Glyphs.pause : Glyphs.play, size: size * 0.6),
      ),
    ),
  );
}

/// How much of the episode is behind [at], 0 to 1.
double _playedOf(Player player, Duration at) {
  final total = player.duration?.inMilliseconds ?? 0;
  return total == 0 ? 0 : (at.inMilliseconds / total).clamp(0.0, 1.0);
}

/// How far the listener has just skipped, on the mini player's [_SeekLine]
/// where it's filled to: a little past the bar's bottom edge, so it's clear
/// of the buttons.
final class _LinePill extends StatelessWidget {
  const _LinePill({required this.player});
  final Player player;

  /// How far past the bar's edge it goes, to sit on the middle of the line;
  /// one grown with the listener's text grows upwards.
  static const past = (JumpPill.height - _SeekLine.active) / 2;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: TickerMode.valuesOf(context).enabled ? player.positionStream : null,
    // Clear of the bar's round corners.
    builder: (context, _) => JumpPill(player: player, at: _playedOf(player, player.position), ends: 10, vertical: 1),
  );
}

/// The mini player's bottom edge, filling as the episode plays. Click or drag
/// it to seek: on hover it thickens, shades up to the pointer and shows the
/// time there. It thickens for [_LinePill] too.
final class _SeekLine extends StatefulWidget {
  const _SeekLine({required this.player});
  final Player player;

  /// The line's thickness at rest and under the pointer.
  static const rest = 3.0;
  static const active = 6.0;

  /// How far above the bar's bottom edge the strip takes the pointer.
  static const reach = 14.0;

  @override
  State<_SeekLine> createState() => _SeekLineState();
}

final class _SeekLineState extends State<_SeekLine> {
  final _bubble = OverlayPortalController();

  /// Where the pointer is along the line, 0 to 1, while it hovers.
  double? _hover;

  /// Where a drag has the head, 0 to 1, until it lets go.
  double? _drag;

  Duration? get _total {
    final total = widget.player.duration;
    return total == null || total == Duration.zero ? null : total;
  }

  double _fraction(Offset local) {
    final width = (context.findRenderObject()! as RenderBox).size.width;
    return width == 0 ? 0 : (local.dx / width).clamp(0.0, 1.0);
  }

  Duration _at(Duration total, double fraction) => Duration(milliseconds: (total.inMilliseconds * fraction).round());

  void _point(double? fraction) {
    setState(() => _hover = fraction);
    if (fraction != null || _drag != null) {
      _bubble.show();
    } else {
      _bubble.hide();
    }
  }

  void _seek(double fraction) {
    final total = _total;
    if (total != null) unawaited(widget.player.seek(_at(total, fraction)));
  }

  @override
  Widget build(BuildContext context) {
    final active = TickerMode.valuesOf(context).enabled;
    return StreamBuilder<Duration>(
      stream: active ? widget.player.positionStream : null,
      initialData: widget.player.position,
      builder: (context, snapshot) {
        final total = _total;
        final at = snapshot.data ?? widget.player.position;
      final played = _drag ?? _playedOf(widget.player, at);
      final hot = total != null && (_hover != null || _drag != null);
      final line = Align(
        alignment: Alignment.bottomCenter,
        child: ValueListenableBuilder(
          valueListenable: widget.player.jumped,
          builder: (context, jumped, child) => AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 160),
            curve: brand.easeOutExpo,
            height: hot || jumped is Skips ? _SeekLine.active : _SeekLine.rest,
            child: child,
          ),
          child: CustomPaint(
            size: Size.infinite,
            painter: _SeekPainter(
              played: played,
              pointer: _drag == null ? _hover : null,
              marks: total == null ? const [] : [for (final c in widget.player.chapters.skip(1)) c.start.inMilliseconds / total.inMilliseconds],
            ),
          ),
        ),
      );
      if (total == null) return line;
      return Semantics(
        slider: true,
        label: 'Seek',
        value: clock(_at(total, played)),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onHover: (e) => _point(_fraction(e.localPosition)),
          onExit: (_) => _point(null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _seek(_fraction(d.localPosition)),
            onHorizontalDragStart: (d) {
              widget.player.endJumps();
              setState(() => _drag = _fraction(d.localPosition));
              _bubble.show();
            },
            onHorizontalDragUpdate: (d) => setState(() => _drag = _fraction(d.localPosition)),
            onHorizontalDragEnd: (_) {
              final to = _drag;
              setState(() => _drag = null);
              if (to != null) _seek(to);
              if (_hover == null) _bubble.hide();
            },
            onHorizontalDragCancel: () {
              setState(() => _drag = null);
              if (_hover == null) _bubble.hide();
            },
            child: OverlayPortal(
              controller: _bubble,
              overlayChildBuilder: (overlayContext) => _timeBubble(overlayContext, total, _drag ?? _hover),
              child: line,
            ),
          ),
        ),
        );
      },
    );
  }

  /// The time under the pointer, floating just above the line.
  Widget _timeBubble(BuildContext overlayContext, Duration total, double? fraction) {
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (fraction == null || box == null || overlay == null || !box.attached) return const SizedBox.shrink();
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final x = origin.dx + box.size.width * fraction;
    final at = _at(total, fraction);
    final chapters = widget.player.chapters;
    final chapter = chapterAt(chapters, at);
    final bottom = overlay.size.height - (origin.dy + box.size.height - _SeekLine.active - 6);
    final style = Theme.of(context).textTheme.labelMedium!.copyWith(
      color: brand.ink,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Positioned(
      left: x,
      bottom: bottom,
      child: IgnorePointer(
        child: FractionalTranslation(
          translation: const Offset(-0.5, 0),
          child: DecoratedBox(
            decoration: BoxDecoration(color: brand.white, borderRadius: BorderRadius.circular(7), boxShadow: const [brand.shadowFloat]),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  chapter < 0 ? clock(at) : '${clock(at)} · ${chapters[chapter].title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _SeekPainter extends CustomPainter {
  _SeekPainter({required this.played, required this.pointer, required this.marks});
  final double played;
  final double? pointer;

  /// Where chapters start, 0 to 1: cut out of the line.
  final List<double> marks;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final p = pointer;
    final bg = Paint()..color = brand.inkTile;
    final hover = p != null && p > played ? (Paint()..color = brand.snow.withValues(alpha: 0.22)) : null;
    final fg = Paint()..color = brand.accentLight;
    final playedX = w * played;
    final pointerX = p == null ? 0.0 : w * p;
    void drawSpan(double a, double b) {
      if (b <= a) return;
      canvas.drawRect(Rect.fromLTRB(a, 0, b, h), bg);
      if (hover != null) {
        final ha = max(a, playedX);
        final hb = min(b, pointerX);
        if (hb > ha) canvas.drawRect(Rect.fromLTRB(ha, 0, hb, h), hover);
      }
      final fa = min(b, playedX);
      if (fa > a) canvas.drawRect(Rect.fromLTRB(a, 0, fa, h), fg);
    }

    if (marks.isEmpty) {
      drawSpan(0, w);
      return;
    }
    var x = 0.0;
    for (final mark in marks) {
      final cut = w * mark;
      drawSpan(x, min(w, cut - 1));
      x = max(x, cut + 1);
    }
    drawSpan(x, w);
  }

  @override
  bool shouldRepaint(_SeekPainter old) => old.played != played || old.pointer != pointer || !listEquals(old.marks, marks);
}

// Now Playing.

/// The digits, over the letters or on the number pad, as on YouTube: each
/// goes to that many tenths of the episode, as a click there on the seek bar
/// does, 0 to its start and 5 to its middle. For Now Playing and full screen.
List<KeyBinding> tenthKeys(Player player) => [
  for (final zero in const [LogicalKeyboardKey.digit0, LogicalKeyboardKey.numpad0])
    for (var i = 0; i < 10; i++)
      (on: SingleActivator(LogicalKeyboardKey(zero.keyId + i), includeRepeats: false), run: () => unawaited(player.goToTenth(i)), typing: false),
];

final class NowPlaying extends StatelessWidget {
  const NowPlaying({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return Keys(
      bindings: [
        (on: const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false), run: () => Navigator.of(context).maybePop(), typing: true),
        (on: const SingleActivator(LogicalKeyboardKey.keyF, includeRepeats: false), run: () => unawaited(showWatchFullscreen(context)), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.keyC), run: () => toggleCaptions(s), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowLeft), run: () => unawaited(s.player.rewind()), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowRight), run: () => unawaited(s.player.fastForward()), typing: false),
        ...tenthKeys(s.player),
        if (hasVolume) (on: const SingleActivator(LogicalKeyboardKey.keyM), run: () => unawaited(s.player.toggleMute()), typing: false),
      ],
      child: notesOver(context, child: Scaffold(
        backgroundColor: brand.ink,
        body: brand.inkSurface(
          child: ListenableBuilder(
            listenable: Listenable.merge([s.player, s.library, s.watch, s.podcasts, s.transcripts, _lastSide]),
            builder: (context, _) {
              final e = s.player.current;
              if (e == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) _route(context)?.leave();
                });
                return const SizedBox.expand();
              }
              return LayoutBuilder(
                builder: (context, box) {
                  final inset = MediaQuery.paddingOf(context);
                  return box.maxWidth - inset.horizontal >= 840
                    ? SafeArea(minimum: const EdgeInsets.only(bottom: 32), child: _wide(context, s, e, box))
                    : _Narrow(episode: e, box: box, inset: inset);
                },
              );
            },
          ),
        ),
      )),
    );
  }

  /// Now Playing's route, when it's on one that swipes.
  static _NowPlayingRoute? _route(BuildContext context) => switch (ModalRoute.of(context)) {
    final _NowPlayingRoute route => route,
    _ => null,
  };

  /// The physics for a scroll view that swipes the page down past its top,
  /// under a finger, a pen or two fingers on a trackpad.
  static ScrollPhysics? _physics(BuildContext context) => switch (_route(context)) {
    final route? => _SwipePhysics(route),
    _ => null,
  };

  /// Lets a drag of [devices] (any, if null) on [child] carry the page.
  static Widget _grip(Widget child, {Set<PointerDeviceKind>? devices}) => Builder(
    // The grip's own element holds the swipe: it lasts across rebuilds.
    builder: (grip) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      supportedDevices: devices,
      onVerticalDragUpdate: (d) => _route(grip)?.swipe(d.delta.dy, grip),
      onVerticalDragEnd: (d) => _route(grip)?.release(d.primaryVelocity ?? 0, grip),
      onVerticalDragCancel: () => _route(grip)?.release(0, grip),
      child: child,
    ),
  );

  /// A mouse doesn't scroll by dragging, so it carries the page from the
  /// player too: the cover, the title and the controls. Not the show notes,
  /// where it selects text.
  static Widget _mouseGrip(Widget child) => _grip(child, devices: const {PointerDeviceKind.mouse});

  // The top bar is the page's handle, for any pointer. Video and Audio sit in
  // its middle, for an episode with a picture; at its end sit Share and More.
  // Share folds into More only where there isn't room for it, and appears once
  // there. Saving a YouTube video to Library or a podcast of the listener's own
  // lives in More as a picker sheet.
  Widget _topBar(BuildContext context, Services s, PodcastEpisode e) => _grip(
    Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: ListenableBuilder(
        listenable: Listenable.merge([s.account, s.feeds]),
        builder: (context, _) => LayoutBuilder(builder: (context, box) => _barRow(context, s, e, box.maxWidth)),
      ),
    ),
  );

  Widget _barRow(BuildContext context, Services s, PodcastEpisode e, double width) {
    const close = 48.0;
    const more = _barButtonSize;
    const gap = 6.0;
    final tabs = s.player.canWatch(e);
    final show = s.library.podcast(e.podcastId);
    final canShare = sharedEpisodeAddress(context, e, show) != null || episodeUrl(e) != null;
    // The room at the end: past the tabs, which stay in the middle.
    double room(double tabsWidth) => tabs ? width / 2 - tabsWidth / 2 - gap : width - close - gap;
    final labels = !tabs || room(WatchTabs.width(context)) >= more;
    final showShare = canShare && _barButtonSize <= room(tabs ? WatchTabs.width(context, labels: labels) : 0) - more;
    final kept = show?.followed ?? false;
    return SizedBox(
      height: 48,
      child: Stack(alignment: Alignment.center, children: [
        Row(children: [
          IconButton(
            tooltip: 'Close (Esc)',
            onPressed: () => Navigator.of(context).maybePop(),
            style: IconButton.styleFrom(foregroundColor: brand.snow, hoverColor: brand.inkTile),
            icon: const GlyphIcon(Glyphs.chevronDown, size: 30),
          ),
          const Spacer(),
          if (showShare)
            Builder(
              builder: (context) => _barButton(
                icon: Glyphs.share,
                iconSize: 22,
                tip: 'Share',
                onTap: () => unawaited(showShareSheet(context, e, at: s.player.position)),
              ),
            ),
          EpisodeMenu(
            episode: e,
            showLink: true,
            inPlayer: true,
            includeShare: !showShare,
            tone: MenuTone.ink,
            buttonSize: _barButtonSize,
            curate: [
              if (e.videoId != null)
                MenuEntry(
                  kept ? 'Add to a podcast…' : 'Add to Library or podcast…',
                  icon: Glyphs.save,
                  onPressed: () => unawaited(_showSaveVideoSheet(context, e)),
                ),
            ],
          ),
        ]),
        if (tabs)
          WatchTabs(
            watching: s.player.watches(e),
            labels: labels,
            onChanged: (watch) => unawaited(s.player.setWatch(e, watch)),
          ),
      ]),
    );
  }

  /// The title and the show, flush left like the rows they came from.
  Widget _identity(BuildContext context, PodcastEpisode e) {
    final s = Services.of(context);
    final text = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleLarge!.copyWith(color: brand.snow, fontSize: 20, height: 1.2)),
      const SizedBox(height: 4),
      InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          // A single video's channel.
          if (s.library.podcast(e.podcastId)?.isYouTube ?? false) return unawaited(openChannelOf(context, e));
          final navigation = Navigation.of(context);
          Navigator.of(context).maybePop();
          navigation.openShow(e.podcastId);
        },
        child: Text(e.from, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium!.copyWith(color: brand.accentLight, fontWeight: FontWeight.w600)),
      ),
    ]);
  }

  /// The scrubber, then one row for the sound: speed, back, play, forward,
  /// sleep, the way the lock screen lays them out; with [volume], the
  /// speaker after the speed where there's room (where there isn't, M still
  /// mutes).
  Widget _controls(BuildContext context, Services s, {bool volume = false}) {
    final player = s.player;
    final settings = s.library.settings;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Scrubber(player: player),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          // The speaker where there's room for it after the speed.
          child: LayoutBuilder(
            builder: (context, side) => Align(
              alignment: Alignment.centerLeft,
              child: volume && side.maxWidth >= 104
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    SpeedButton(player: player, inline: true),
                    VolumeButton(player: player, size: 26),
                  ])
                : SpeedButton(player: player, inline: true),
            ),
          ),
        ),
        inkIcon(skipIcon(settings.skipBack, forward: false), 'Back ${settings.skipBack.inSeconds} seconds', player.rewind, size: 34),
        const SizedBox(width: 14),
        InkPlay(player: player, size: 68),
        const SizedBox(width: 14),
        inkIcon(skipIcon(settings.skipForward, forward: true), 'Forward ${settings.skipForward.inSeconds} seconds', player.fastForward, size: 34),
        Expanded(child: Align(alignment: Alignment.centerRight, child: _SleepButton(player: player, inline: true))),
      ]),

      if (player.problem case final problem?) ...[
        const SizedBox(height: 16),
        if (player.errorWantsApp)
          browserAppCard(context, player.error)
        else if (wantsYouTube(player.error))
          Center(child: YouTubeSignInCard(error: player.error, onInk: true, then: () => unawaited(player.play())))
        else ...[
          Text(problem, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.dangerOnInk)),
          if (notAPerson(player.error)) ...[
            const SizedBox(height: 10),
            Center(child: signInInstead(context, onInk: true)),
          ],
        ],
      ],
    ]);
  }

  /// The frame's shape, the same on either tab so that switching never moves
  /// the page: a video's 16:9 for an episode with one, else the cover's own,
  /// square or a YouTube thumbnail's 16:9.
  double _aspect(Services s, PodcastEpisode e) => s.player.canWatch(e) || e.widescreen ? 16 / 9 : 1;

  /// The frame, [width] wide: the video on its tab, else the cover, with the
  /// cover's corners and shadow. Whatever is in it shows whole, never
  /// cropped: a square cover in a video's frame is as tall as the frame, and
  /// a picture of another shape sits in it on black.
  Widget _cover(Services s, PodcastEpisode e, double width) {
    final height = width / _aspect(s, e);
    final square = !e.widescreen;
    Widget art(double radius) => Artwork(
      url: e.cover,
      fallbackUrl: e.coverFallback,
      title: e.podcastTitle,
      size: square ? height : width,
      height: height,
      radius: radius,
    );
    Widget lifted(Widget child) => DecoratedBox(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(24), boxShadow: const [brand.shadowFloat]),
      child: child,
    );
    return SizedBox(
      width: width,
      height: height,
      child: s.watch.offered
        ? lifted(WatchFrame(radius: 24, cover: square ? ColoredBox(color: const Color(0xFF000000), child: Center(child: art(0))) : art(0)))
        : Center(child: lifted(art(24))),
    );
  }

  Widget _notes(BuildContext context, Services s, PodcastEpisode e) => ShowNotes(html: s.library.description(e.id), episode: e, onInk: true);

  /// The title in the pinned strip: the same words as the page's, two lines
  /// while the text size leaves room for them.
  Widget _stripTitle(BuildContext context, PodcastEpisode e) {
    final text = Theme.of(context).textTheme;
    final big = MediaQuery.textScalerOf(context).scale(15) > 17;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          e.title,
          maxLines: big ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style: text.titleSmall!.copyWith(color: brand.snow, fontSize: 15, fontWeight: FontWeight.w700, height: 1.2, letterSpacing: -0.3),
        ),
        const SizedBox(height: 2),
        Text(
          e.from,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.bodySmall!.copyWith(color: brand.accentLight, fontSize: 13, fontWeight: FontWeight.w600, height: 1.3),
        ),
      ]),
    );
  }

  /// [child] with the page's [bar] over it, if that's its own.
  Widget _underBar(Widget? bar, Widget child) => bar == null ? child : Column(children: [bar, Expanded(child: child)]);

  /// Roughly what the title, the scrubber and the controls take under the
  /// cover, so a short window shrinks the cover before pushing them off.
  static const _underCover = 250.0;

  Widget _wide(BuildContext context, Services s, PodcastEpisode e, BoxConstraints box) {
    // Laid out for the episode, not the tab, so switching never moves it.
    final video = s.player.canWatch(e);
    final aspect = _aspect(s, e);
    final inset = MediaQuery.paddingOf(context);
    final room = box.maxWidth - inset.horizontal;
    final gutter = room < 960 ? 32.0 : 56.0;
    // Half closed, as a book, a phone has the player on one page and the panel
    // on the other, with nothing on the fold.
    final book = switch (foldOf(context)) {
      (:final at, upright: true, bent: true) => at,
      _ => null,
    };
    final between = book != null ? book.width + 2 * 12 : gutter - 8;
    final side = book != null
      ? max(0.0, box.maxWidth - inset.right - 16 - book.right - 12)
      : max(_SidePanel.least, (room - 2 * gutter - between) * (video ? 4 / 12 : 4 / 9));
    final bar = _topBar(context, s, e);
    return Column(children: [
      if (book == null) bar,
      Expanded(
        child: Padding(
          padding: EdgeInsets.fromLTRB(gutter, book == null ? 8 : 0, book == null ? gutter : 16, 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: _underBar(book == null ? null : bar, Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: video ? 1200 : 480),
                  child: LayoutBuilder(builder: (context, column) {
                    // The cover takes what the title and every control
                    // leave, so all of them fit without scrolling.
                    final under = _underCover + (s.player.errorWantsApp ? 136 : wantsYouTube(s.player.error) ? 92 : 0);
                    final cover = (column.maxHeight - under - 24).clamp(140.0, video ? 900.0 : 480.0).toDouble();
                    return SingleChildScrollView(
                      physics: _physics(context),
                      child: _mouseGrip(ConstrainedBox(
                        constraints: BoxConstraints(minHeight: column.maxHeight),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Center(child: _cover(s, e, (cover * aspect).clamp(0, column.maxWidth).toDouble())),
                          const SizedBox(height: 24),
                          _identity(context, e),
                          const SizedBox(height: 12),
                          _controls(context, s, volume: hasVolume),
                        ]),
                      )),
                    );
                  }),
                ),
              )),
            ),
            SizedBox(width: between),
            SizedBox(
              width: side,
              child: _SidePanel(key: ValueKey(e.id), episode: e, player: s.player, transcripts: s.transcripts, notes: _notes(context, s, e)),
            ),
          ]),
        ),
      ),
    ]);
  }
}

/// A narrow Now Playing: the frame, the title and the controls, then the
/// transcript, the chapters and the show notes in tabs, as beside the player
/// on a wide window. Pushed up, the frame folds into the strip and the tabs
/// pin under it; there the transcript fills what's left of the screen and
/// scrolls on its own, following what's said.
final class _Narrow extends StatefulWidget {
  const _Narrow({required this.episode, required this.box, required this.inset});
  final PodcastEpisode episode;
  final BoxConstraints box;
  final EdgeInsets inset;

  @override
  State<_Narrow> createState() => _NarrowState();
}

final class _NarrowState extends State<_Narrow> {
  /// Not kept between layouts: a window narrowed would otherwise open the
  /// page where the wide one's column was scrolled to.
  final _page = ScrollController(keepScrollOffset: false);
  final _tabs = GlobalKey();

  /// The strip's height, as last laid out.
  double _strip = 0;

  /// Whether the tabs have reached the strip, which then hands them its
  /// hairline and lends them its glass.
  final _pinned = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _page.addListener(_scrolled);
  }

  @override
  void dispose() {
    _page.dispose();
    _pinned.dispose();
    super.dispose();
  }

  /// How far the page scrolls before the tabs reach the strip, once they're
  /// laid out: what's above them doesn't change as it scrolls.
  double? _pin() => switch (_tabs.currentContext?.findRenderObject()) {
    final RenderSliver tabs when tabs.attached => tabs.constraints.precedingScrollExtent - _strip,
    _ => null,
  };

  /// Where the tabs' contents start on the page.
  double _under() => switch (_tabs.currentContext?.findRenderObject()) {
    final RenderSliver tabs when tabs.attached => tabs.constraints.precedingScrollExtent + (tabs.geometry?.scrollExtent ?? 0),
    _ => 0,
  };

  // Measured by where the page is, not by what's under the tabs: with the
  // transcript open, the page stops just as they reach the strip.
  void _scrolled() {
    if (_pin() case final pin?) _pinned.value = _page.position.pixels > pin - 0.5;
  }

  /// Opens [side]; with the tabs at the strip, it starts under them.
  void _choose(_Side side) {
    if (_pin() case final pin? when _page.position.pixels > pin) _page.jumpTo(pin);
    _lastSide.value = side;
  }

  @override
  Widget build(BuildContext context) {
    const page = NowPlaying();
    final s = Services.of(context);
    final e = widget.episode;
    final box = widget.box;
    final inset = widget.inset;
    // The frame as wide as the page, but no taller than what the player
    // leaves of the window, so the controls stay in the first screenful.
    final aspect = page._aspect(s, e);
    // A phone half closed, as a laptop, has the frame on the half that stands
    // and the controls on the one that lies, with nothing on the fold.
    final laptop = switch (foldOf(context)) {
      (:final at, upright: false, bent: true) => at,
      _ => null,
    };
    final tallest = (laptop != null
      ? laptop.top - 12 - inset.top - _Stage.barHeight - _Stage.above
      : box.maxHeight - inset.vertical - _Stage.barHeight - _Stage.above - NowPlaying._underCover
    ).clamp(120.0, aspect > 1 ? 640.0 : 420.0);
    final width = (box.maxWidth - inset.horizontal - 48).clamp(0.0, tallest * aspect).clamp(160.0, double.infinity).toDouble();
    final stage = _Stage(
      inset: inset,
      page: box.maxWidth,
      bar: page._topBar(context, s, e),
      frame: NowPlaying._mouseGrip(page._cover(s, e, width)),
      size: Size(width, width / aspect),
      title: page._stripTitle(context, e),
      play: InkPlay(player: s.player, size: 44),
      handOff: _pinned,
    );
    _strip = stage.minExtent;
    final tabs = _PinnedTabs.of(
      context,
      inset: inset,
      sides: _sides(s.player, s.transcripts),
      queued: s.library.queue.length,
      pinned: _pinned,
      onOpen: _choose,
    );
    // What the strip and the tabs leave of the screen: the transcript's
    // height, and the least of the others', so a tab chosen with the tabs
    // pinned starts under them.
    final pane = max(0.0, box.maxHeight - stage.minExtent - tabs.maxExtent);
    final gutter = EdgeInsets.only(left: inset.left + 24, right: inset.right + 24);
    final player = s.player;
    Widget inBox(Widget child) => SliverToBoxAdapter(child: child);
    final body = switch (tabs.open) {
      _Side.transcript => inBox(SizedBox(
        height: pane,
        child: _TranscriptPane(key: ValueKey(e.id), episode: e, padding: gutter + EdgeInsets.only(bottom: inset.bottom)),
      )),
      _Side.chapters => inBox(ConstrainedBox(
        constraints: BoxConstraints(minHeight: pane),
        child: Padding(
          padding: gutter + EdgeInsets.only(bottom: inset.bottom + 40),
          child: _ChapterList(player: player, chapters: player.chapters),
        ),
      )),
      _Side.notes => inBox(ConstrainedBox(
        constraints: BoxConstraints(minHeight: pane),
        child: Padding(
          padding: gutter + EdgeInsets.only(top: 8, bottom: inset.bottom + 40),
          child: page._notes(context, s, e),
        ),
      )),
      _Side.queue => brand.Surface(
        palette: brand.Palette.ink,
        child: UpNextSliver(edge: 24, padding: EdgeInsets.only(left: inset.left, right: inset.right, bottom: inset.bottom + 40)),
      ),
    };
    return CustomScrollView(controller: _page, physics: NowPlaying._physics(context), slivers: [
      SliverPersistentHeader(pinned: true, delegate: stage),
      SliverPadding(
        padding: gutter + EdgeInsets.only(top: laptop == null ? 16 : max(16, laptop.bottom + 12 - stage.maxExtent), bottom: 8),
        sliver: SliverToBoxAdapter(
          child: NowPlaying._mouseGrip(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            page._identity(context, e),
            const SizedBox(height: 12),
            page._controls(context, s),
          ])),
        ),
      ),
      SliverPersistentHeader(key: _tabs, pinned: true, delegate: tabs),
      _Fade(key: ValueKey(tabs.open), sliver: body),
      // The queue scrolls with the page, so it can't be told how tall to be:
      // what it leaves of the pane comes after it.
      if (tabs.open == _Side.queue)
        SliverLayoutBuilder(
          builder: (context, at) => SliverToBoxAdapter(child: SizedBox(height: max(0, pane - (at.precedingScrollExtent - _under())))),
        ),
    ]);
  }
}

/// A tab's contents coming in: faded up from nothing, as beside the player.
final class _Fade extends StatefulWidget {
  const _Fade({super.key, required this.sliver});
  final Widget sliver;

  @override
  State<_Fade> createState() => _FadeState();
}

final class _FadeState extends State<_Fade> with SingleTickerProviderStateMixin {
  late final _in = AnimationController(vsync: this, duration: _sideFade);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_in.isDismissed) MediaQuery.disableAnimationsOf(context) ? _in.value = 1 : unawaited(_in.forward());
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SliverFadeTransition(opacity: CurvedAnimation(parent: _in, curve: Curves.easeOut), sliver: widget.sliver);
}

/// The tabs under a narrow Now Playing's controls, the open one's contents
/// under them. Brought up to the strip, they stay there and join its glass,
/// its hairline moving to their foot. The same tabs as beside the player.
final class _PinnedTabs extends SliverPersistentHeaderDelegate {
  const _PinnedTabs._({required this.inset, required this.tabs, required this.open, required this.queued, required this.pinned, required this.onOpen, required this.height});

  /// The tabs [sides] holds, as tall as the text size needs.
  factory _PinnedTabs.of(
    BuildContext context, {
    required EdgeInsets inset,
    required ({List<_Side> tabs, _Side open}) sides,
    required int queued,
    required ValueListenable<bool> pinned,
    required ValueChanged<_Side> onOpen,
  }) => _PinnedTabs._(
    inset: inset,
    tabs: sides.tabs,
    open: sides.open,
    queued: queued,
    pinned: pinned,
    onOpen: onOpen,
    height: _SideTabs.height(context) + 4,
  );

  final EdgeInsets inset;
  final List<_Side> tabs;
  final _Side open;
  final int queued;

  /// Whether they've reached the strip.
  final ValueListenable<bool> pinned;
  final ValueChanged<_Side> onOpen;
  final double height;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  bool shouldRebuild(_PinnedTabs old) => true;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => Stack(children: [
    Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: pinned,
        builder: (context, pinned, _) =>
          pinned ? const Glass(tint: brand.glassDark, bottom: BorderSide(color: brand.inkLine)) : const SizedBox.shrink(),
      ),
    ),
    Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: inset.left, right: inset.right),
        child: _SideTabs(tabs: tabs, open: open, queued: queued, edge: 24, onOpen: onOpen),
      ),
    ),
  ]);
}

/// The transcript in a narrow Now Playing's tab, as tall as the strip and the
/// tabs leave of the screen. A drag up on the words folds the page first, then
/// scrolls them; down, they scroll back to their start, then the page unfolds.
/// Following what's said moves only the words.
final class _TranscriptPane extends StatefulWidget {
  const _TranscriptPane({super.key, required this.episode, required this.padding});
  final PodcastEpisode episode;
  final EdgeInsets padding;

  @override
  State<_TranscriptPane> createState() => _TranscriptPaneState();
}

final class _TranscriptPaneState extends State<_TranscriptPane> {
  late final _scroll = _PaneScroll(() => Scrollable.maybeOf(context, axis: Axis.vertical)?.position);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = Services.of(context).player;
    final chapters = player.chapters;
    return TranscriptView(
      episode: widget.episode,
      controller: _scroll,
      padding: widget.padding,
      top: chapters.isEmpty ? null : _ChapterBar(player: player, chapters: chapters),
    );
  }
}

/// The scroll of words that share a page ([page]'s): a move up folds the page
/// before it scrolls them, and a move down, once they're back at their start,
/// unfolds it. A flick carries on whichever the move was moving.
final class _PaneScroll extends ScrollController {
  _PaneScroll(this.page);
  final ScrollPosition? Function() page;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) => _PanePosition(
    page,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    debugLabel: debugLabel,
  );
}

final class _PanePosition extends ScrollPositionWithSingleContext {
  _PanePosition(
    this.page, {
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
  });
  final ScrollPosition? Function() page;

  /// Gives the page its share of a move of [delta], as a finger moves (up is
  /// less than 0), and returns what's left for the words.
  double _share(double delta) {
    final page = this.page();
    if (page == null || !page.hasContentDimensions || !hasContentDimensions) return delta;
    if (delta < 0) {
      final fold = min(-delta, page.maxScrollExtent - page.pixels);
      if (fold <= 0) return delta;
      page.jumpTo(page.pixels + fold);
      return delta + fold;
    }
    final unfold = min(delta - max(0.0, pixels - minScrollExtent), page.pixels - page.minScrollExtent);
    if (unfold <= 0) return delta;
    page.jumpTo(page.pixels - unfold);
    return delta - unfold;
  }

  @override
  void applyUserOffset(double delta) {
    final rest = _share(delta);
    if (rest != 0) super.applyUserOffset(rest);
  }

  @override
  void pointerScroll(double delta) {
    final rest = -_share(-delta);
    if (rest != 0) super.pointerScroll(rest);
  }

  @override
  void goBallistic(double velocity) {
    final page = this.page();
    if (page is ScrollPositionWithSingleContext && page.hasContentDimensions && hasContentDimensions) {
      final folding = velocity > 0 && page.pixels < page.maxScrollExtent;
      final unfolding = velocity < 0 && pixels <= minScrollExtent && page.pixels > page.minScrollExtent;
      if (folding || unfolding) {
        page.goBallistic(velocity);
        return super.goBallistic(0);
      }
    }
    super.goBallistic(velocity);
  }
}

/// A narrow page's top: the bar, and under it the frame, the picture or the
/// cover. The page pushed up shrinks the frame with the finger into a strip
/// under the bar, beside the title and play, so the picture stays in view
/// through the chapters and the notes; pulled down, it grows back (DESIGN.md
/// "Now Playing"). Bare over ink, it turns to glass once the page passes
/// under it, the hairline at its foot until the tabs pin under it and take
/// it. Pinned in the scroll view rather than laid over it, so what's
/// scrolled into view, by the keyboard or a screen reader, stops below it.
final class _Stage extends SliverPersistentHeaderDelegate {
  const _Stage({
    required this.inset,
    required this.page,
    required this.bar,
    required this.frame,
    required this.size,
    required this.title,
    required this.play,
    required this.handOff,
  });
  final EdgeInsets inset;

  /// The page's width.
  final double page;
  final Widget bar;

  /// The frame, laid out at [size] and only ever scaled from it, so neither
  /// the picture nor the cover is asked for again at each step.
  final Widget frame;
  final Size size;
  final Widget title;
  final Widget play;

  /// Whether the tabs are pinned under the strip, with the hairline.
  final ValueListenable<bool> handOff;

  static const barHeight = 52.0;
  static const above = 4.0;
  static const _side = 24.0;

  /// The frame's height in the strip, and the room under the strip.
  static const _strip = 64.0;
  static const _below = 12.0;

  /// How far the page passes under the strip before the glass is whole.
  static const _travel = 20.0;

  double get _top => inset.top + barHeight + above;
  double get _shrunk => min(size.height, _strip);

  @override
  double get maxExtent => _top + size.height;
  @override
  double get minExtent => min(maxExtent, _top + _shrunk + _below);

  @override
  bool shouldRebuild(_Stage old) => true;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final fold = maxExtent - minExtent;
    final t = fold <= 0 ? 1.0 : (shrinkOffset / fold).clamp(0.0, 1.0);
    // How far the page has gone under the strip: the glass comes with its
    // first pixels, and the strip's title as the page's own passes under.
    final under = shrinkOffset - fold;
    final glass = (under / _travel).clamp(0.0, 1.0);
    final named = ((under - 16) / 48).clamp(0.0, 1.0);
    final start = inset.left + _side;
    final centred = start + (page - inset.horizontal - 2 * _side - size.width) / 2;
    final thumb = size.width * _shrunk / size.height;
    final still = MediaQuery.disableAnimationsOf(context);
    void up() {
      final position = Scrollable.of(context).position;
      still ? position.jumpTo(0) : unawaited(position.animateTo(0, duration: brand.flightSpeed, curve: brand.easeOutExpo));
    }

    return Stack(clipBehavior: Clip.none, children: [
      if (glass > 0)
        Positioned.fill(
          child: ValueListenableBuilder(
            valueListenable: handOff,
            builder: (context, handed, _) => Glass(
              tint: brand.glassDark.withValues(alpha: brand.glassDark.a * glass),
              bottom: handed ? null : BorderSide(color: brand.inkLine.withValues(alpha: brand.inkLine.a * ((glass - 0.75) * 4).clamp(0, 1))),
            ),
          ),
        ),
      Positioned(
        left: centred + (start - centred) * t,
        top: _top,
        width: size.width,
        height: size.height,
        child: Transform.scale(
          scale: 1 - (1 - _shrunk / size.height) * t,
          alignment: Alignment.topLeft,
          child: IgnorePointer(ignoring: t > 0, child: frame),
        ),
      ),
      // Shrunk, the frame and the title take the page back to the top.
      if (t > 0)
        Positioned(
          left: start,
          top: _top,
          right: inset.right + 16 + 44 + 8,
          height: _shrunk,
          child: Tooltip(
            message: 'Back to the top',
            child: Semantics(
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: up,
                child: Padding(
                  padding: EdgeInsets.only(left: thumb + 12),
                  child: ExcludeSemantics(
                    excluding: named == 0,
                    child: Opacity(opacity: named, child: Align(alignment: Alignment.centerLeft, child: title)),
                  ),
                ),
              ),
            ),
          ),
        ),
      if (named > 0)
        Positioned(
          right: inset.right + 16,
          top: _top + (_shrunk - 44) / 2,
          child: Opacity(opacity: named, child: play),
        ),
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: inset.top + barHeight,
        child: Padding(padding: inset.copyWith(bottom: 0), child: bar),
      ),
    ]);
  }
}

/// The scrubber: drag to seek, the time gone and the time left.
final class Scrubber extends StatefulWidget {
  const Scrubber({super.key, required this.player, this.actions});
  final Player player;

  /// Full screen on a touch screen: one row of the time, the chapter and
  /// these over the bar, which is as tall as a finger needs.
  final List<Widget>? actions;

  @override
  State<Scrubber> createState() => _ScrubberState();
}

final class _ScrubberState extends State<Scrubber> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final time = text.bodySmall!.copyWith(color: brand.snowSoft, fontSize: 12.5, fontFeatures: const [FontFeature.tabularFigures()]);
    final active = TickerMode.valuesOf(context).enabled;
    return StreamBuilder<Duration>(
      stream: active ? widget.player.positionStream : null,
      initialData: widget.player.position,
      builder: (context, snapshot) {
        final total = widget.player.duration ?? Duration.zero;
        final at = snapshot.data ?? widget.player.position;
        final ms = total.inMilliseconds.toDouble();
        final value = _dragging ?? (ms == 0 ? 0.0 : at.inMilliseconds.clamp(0, ms).toDouble());
        final shown = Duration(milliseconds: value.round());
        final chapters = ms == 0 ? const <Chapter>[] : widget.player.chapters;
        final actions = widget.actions;
        final slider = Stack(children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: brand.accentLight,
              inactiveTrackColor: brand.inkLine,
              thumbColor: brand.white,
              overlayColor: brand.accentLight.withValues(alpha: 0.16),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              // The track as wide as the cover, and only as tall as a finger
              // needs: the default pads it by a whole overlay on every side.
              // Over a video, 44 points in all, as iOS asks of a target.
              padding: EdgeInsets.symmetric(horizontal: 7, vertical: actions == null ? 13 : 20),
              trackShape: chapters.isEmpty
                ? const RoundedRectSliderTrackShape()
                : _ChapterTrack([for (final c in chapters.skip(1)) c.start.inMilliseconds / ms]),
            ),
            child: Slider(
              value: value,
              max: ms == 0 ? 1 : ms,
              onChangeStart: (_) => widget.player.endJumps(),
              onChanged: ms == 0 ? null : (v) => setState(() => _dragging = v),
              onChangeEnd: (v) {
                setState(() => _dragging = null);
                unawaited(widget.player.seek(Duration(milliseconds: v.round())));
              },
              semanticFormatterCallback: (v) => clock(Duration(milliseconds: v.round())),
            ),
          ),
          // Its ends are the thumb's.
          Positioned.fill(child: JumpPill(player: widget.player, at: ms == 0 ? 0 : value / ms, inset: 7)),
        ]);
        if (actions != null) {
          final i = chapterAt(chapters, shown);
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.only(left: 7),
              child: Row(children: [
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: clock(shown), style: time.copyWith(color: brand.snow)),
                    TextSpan(text: ' / ${total == Duration.zero ? '--:--' : clock(total)}'),
                  ]),
                  style: time,
                ),
                Expanded(
                  child: i < 0
                    ? const SizedBox.shrink()
                    : Semantics(
                        label: 'Chapter ${i + 1} of ${chapters.length}',
                        child: Text('  ·  ${chapters[i].title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: time.copyWith(color: brand.snow)),
                      ),
                ),
                ...actions,
              ]),
            ),
            slider,
          ]);
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          slider,
          Row(children: [
            Text(clock(shown), style: time),
            Expanded(
              child: chapters.isEmpty
                ? const SizedBox.shrink()
                : _ChapterNav(player: widget.player, chapters: chapters, at: shown),
            ),
            Text(total == Duration.zero ? '--:--' : '-${clock(total - shown)}', style: time),
          ]),
        ]);
      },
    );
  }
}

/// The slider's track, cut where each chapter after the first starts.
final class _ChapterTrack extends RoundedRectSliderTrackShape {
  const _ChapterTrack(this.marks);

  /// Where the chapters start, 0 to 1 along the track.
  final List<double> marks;

  /// The cut's width.
  static const _gap = 3.0;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final track = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme, isEnabled: isEnabled, isDiscrete: isDiscrete);
    final canvas = context.canvas;
    // Cut through to what's under the slider with an even-odd clip rather than
    // saveLayer + BlendMode.clear, avoiding an offscreen texture pass per frame.
    final bounds = track.inflate(additionalActiveTrackHeight + 2);
    final clip = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds);
    final cuts = <(double, double)>[
      for (final mark in marks) () {
        final x = textDirection == TextDirection.rtl ? track.right - track.width * mark : track.left + track.width * mark;
        return (x - _gap / 2, x + _gap / 2);
      }(),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    double? openLeft;
    double? openRight;
    for (final (l, r) in cuts) {
      if (openLeft == null) {
        openLeft = l;
        openRight = r;
      } else if (l <= openRight!) {
        openRight = max(openRight, r);
      } else {
        clip.addRect(Rect.fromLTRB(openLeft, bounds.top, openRight, bounds.bottom));
        openLeft = l;
        openRight = r;
      }
    }
    if (openLeft != null) clip.addRect(Rect.fromLTRB(openLeft, bounds.top, openRight!, bounds.bottom));
    canvas
      ..save()
      ..clipPath(clip);
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    canvas.restore();
  }
}

/// The chapter at [at], between the scrubber's times, with the previous and
/// next chapter on either side.
final class _ChapterNav extends StatelessWidget {
  const _ChapterNav({required this.player, required this.chapters, required this.at});
  final Player player;
  final List<Chapter> chapters;
  final Duration at;

  @override
  Widget build(BuildContext context) {
    final i = chapterAt(chapters, at);
    final style = Theme.of(context).textTheme.labelLarge!.copyWith(color: brand.snow, fontSize: 13);
    Widget skip(Glyph icon, String tip, Future<void> Function()? onPressed) => IconButton(
      tooltip: tip,
      onPressed: onPressed == null ? null : () => unawaited(onPressed()),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      style: IconButton.styleFrom(foregroundColor: brand.snowSoft, disabledForegroundColor: brand.inkLine, hoverColor: brand.inkTile),
      icon: GlyphIcon(icon, size: 20),
    );
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      skip(Glyphs.chevronLeft, 'Previous chapter', i < 0 ? null : player.previousChapter),
      Flexible(
        child: Semantics(
          label: i < 0 ? null : 'Chapter ${i + 1} of ${chapters.length}',
          child: Text(i < 0 ? '' : chapters[i].title, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: style),
        ),
      ),
      skip(Glyphs.chevronRight, 'Next chapter', i + 1 < chapters.length ? player.nextChapter : null),
    ]);
  }
}

/// A video's chapters: where each starts and what it is, the one playing
/// marked. Choosing one plays from there; with the list focused, up and down
/// play the chapter before or after.
final class _ChapterList extends StatefulWidget {
  const _ChapterList({required this.player, required this.chapters});
  final Player player;
  final List<Chapter> chapters;

  @override
  State<_ChapterList> createState() => _ChapterListState();
}

final class _ChapterListState extends State<_ChapterList> {
  final _focus = FocusNode(debugLabel: 'Chapters');
  late var _rows = _keys();

  /// The chapter the keys last went to, until the player gets there: a held
  /// key repeats faster than a seek lands.
  int? _going;

  List<GlobalKey> _keys() => [for (final _ in widget.chapters) GlobalKey()];

  @override
  void initState() {
    super.initState();
    _focus.addListener(_redraw);
    FocusManager.instance.addHighlightModeListener(_highlight);
  }

  @override
  void didUpdateWidget(_ChapterList old) {
    super.didUpdateWidget(old);
    if (old.chapters.length != widget.chapters.length) _rows = _keys();
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlight);
    _focus.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  void _highlight(FocusHighlightMode _) {
    if (_focus.hasFocus) _redraw();
  }

  Future<void> _play(Chapter chapter) async {
    final player = widget.player;
    await player.seek(chapter.start);
    if (!player.playing) await player.play();
  }

  /// A right-click or a long press: the share sheet, at the chapter's start.
  void _share(Chapter chapter) {
    if (widget.player.current case final episode?) unawaited(showShareSheet(context, episode, chapter: chapter));
  }

  void _walk(int step) {
    final chapters = widget.chapters;
    final from = _going ?? chapterAt(chapters, widget.player.position);
    final to = (from + step).clamp(0, chapters.length - 1);
    if (to != from) unawaited(_go(to, step));
  }

  Future<void> _go(int i, int step) async {
    _going = i;
    if (_rows[i].currentContext case final row?) {
      unawaited(Scrollable.ensureVisible(
        row,
        duration: brand.quick,
        curve: brand.easeOutExpo,
        alignmentPolicy: step < 0 ? ScrollPositionAlignmentPolicy.keepVisibleAtStart : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ));
    }
    await _play(widget.chapters[i]);
    if (_going == i) _going = null;
  }

  @override
  Widget build(BuildContext context) {
    final chapters = widget.chapters;
    final text = Theme.of(context).textTheme;
    final timeStyle = text.bodyMedium!.copyWith(fontWeight: FontWeight.w600, height: 1.45, fontFeatures: const [FontFeature.tabularFigures()]);
    // The times share one column as wide as the longest, so every title starts
    // the same gap after its time, an hour long or not.
    final painter = TextPainter(
      text: TextSpan(text: chapters.map((c) => clock(c.start)).reduce((a, b) => b.length > a.length ? b : a), style: timeStyle),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final timeWidth = painter.width.ceilToDouble() + 16;
    painter.dispose();
    // The ring only for the keyboard: a click focuses the list too.
    final ring = _focus.hasFocus && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Keys(
      focus: _focus,
      bindings: [
        (on: const SingleActivator(LogicalKeyboardKey.arrowUp), run: () => _walk(-1), typing: false),
        (on: const SingleActivator(LogicalKeyboardKey.arrowDown), run: () => _walk(1), typing: false),
      ],
      child: Focus(
        focusNode: _focus,
        child: Listener(
          onPointerDown: (_) => _focus.requestFocus(),
          child: StreamBuilder<int>(
            stream: TickerMode.valuesOf(context).enabled ? widget.player.positionStream.map((p) => chapterAt(chapters, p)).distinct() : null,
            initialData: chapterAt(chapters, widget.player.position),
            builder: (context, snapshot) {
              final playing = snapshot.data ?? -1;
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (i, c) in chapters.indexed)
                  Semantics(
                    key: _rows[i],
                    button: true,
                    selected: i == playing,
                    onLongPressHint: 'Share chapter',
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        // One stop for the whole list: the arrows move within it.
                        canRequestFocus: false,
                        borderRadius: BorderRadius.circular(12),
                        hoverColor: brand.inkTile,
                        onTap: () => unawaited(_play(c)),
                        onSecondaryTap: () => _share(c),
                        onLongPress: () => _share(c),
                        child: Ink(
                          decoration: BoxDecoration(
                            color: i == playing ? brand.inkLine : brand.inkLine.withValues(alpha: 0),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.fromBorderSide(ring && i == playing ? brand.focusSide : brand.focusSideOff),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            SizedBox(
                              width: timeWidth,
                              child: Text(
                                clock(c.start),
                                style: timeStyle.copyWith(color: i == playing ? brand.accentLight : brand.snowSoft),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                c.title,
                                style: text.bodyMedium!.copyWith(
                                  color: brand.snow,
                                  fontWeight: i == playing ? FontWeight.w600 : FontWeight.w400,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

enum _Side {
  transcript('Transcript'),
  chapters('Chapters'),
  notes('Show notes'),
  queue('Up Next');

  const _Side(this.label);
  final String label;
}

/// The tab gone to last, this run, on either width: a reader stays in the
/// transcript from one episode to the next.
final _lastSide = ValueNotifier<_Side?>(null);

/// How long a tab's contents take to fade in.
const _sideFade = Duration(milliseconds: 240);

/// The tabs for what plays: the transcript, kept while it's looked for for a
/// listener reading along, its chapters, the show notes, and always last Up
/// Next; and the one open, the one gone to last, else the chapters, or the
/// notes.
({List<_Side> tabs, _Side open}) _sides(Player player, Transcripts transcripts) {
  final last = _lastSide.value;
  final tabs = [
    if (transcripts.available || transcripts.looking && last == _Side.transcript) _Side.transcript,
    if (player.chapters.isNotEmpty) _Side.chapters,
    _Side.notes,
    _Side.queue,
  ];
  return (tabs: tabs, open: tabs.contains(last) ? last! : tabs.firstWhere((t) => t != _Side.transcript));
}

/// Now Playing's tabs as titles on one line, on either width: the open one in
/// snow, the rest faint, Up Next with how many wait in it. The first starts
/// and the last ends [edge] in from the sides.
///
/// They're as large as lets all four fit the width, whichever of them this
/// episode has, so they stay the same size from one episode to the next, and
/// on a phone all four run from edge to edge. Where even the smallest don't
/// fit (a tiny phone, very large text), the line scrolls sideways, the open
/// one in sight.
final class _SideTabs extends StatefulWidget {
  const _SideTabs({required this.tabs, required this.open, required this.queued, required this.edge, required this.onOpen});
  final List<_Side> tabs;
  final _Side open;

  /// How many episodes wait in Up Next.
  final int queued;
  final double edge;
  final ValueChanged<_Side> onOpen;

  static const _largest = 20.0;
  static const _smallest = 13.5;

  /// The space between two titles: half of it is each one's own target.
  static const _gap = 16.0;
  static const _closest = 12.0;
  static const _farthest = 24.0;

  /// The line's height: 44 points, or what the text size needs.
  static double height(BuildContext context) => max(44, MediaQuery.textScalerOf(context).scale(_largest) * 1.2 + 8);

  @override
  State<_SideTabs> createState() => _SideTabsState();
}

final class _SideTabsState extends State<_SideTabs> {
  final _scroll = ScrollController();
  final _open = GlobalKey();

  @override
  void initState() {
    super.initState();
    _show(Duration.zero);
  }

  @override
  void didUpdateWidget(_SideTabs old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) _show(brand.quick);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls the line, and only the line, to the open title.
  void _show(Duration duration) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients || _scroll.position.maxScrollExtent <= 0) return;
    if (_open.currentContext?.findRenderObject() case final title?) {
      unawaited(_scroll.position.ensureVisible(title, alignment: 0.5, duration: duration, curve: brand.easeOutExpo));
    }
  });

  TextStyle _title(double size) =>
    Theme.of(context).textTheme.titleLarge!.copyWith(fontSize: size, letterSpacing: size * -0.02);

  TextStyle _count(double size) => _title(size).copyWith(
    fontSize: size * 0.75,
    letterSpacing: 0,
    fontWeight: FontWeight.w600,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static const _beforeCount = 5.0;

  /// How wide [side]'s title is at [size], with [count] after it if given.
  double _width(_Side side, double size, String? count) {
    double measure(String words, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: words, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width.ceilToDouble();
    }
    return measure(side.label, _title(size)) + (count == null ? 0 : _beforeCount + measure(count, _count(size)));
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.queued == 0 ? null : '${widget.queued}';
    return LayoutBuilder(builder: (context, box) {
      final room = box.maxWidth - 2 * widget.edge;
      // Room for two digits, so the first episode queued resizes nothing.
      final all = _Side.values.fold(0.0, (sum, side) =>
        sum + _width(side, _SideTabs._largest, side == _Side.queue ? (count ?? '').padLeft(2, '0') : null));
      final size = (_SideTabs._largest * (room - _SideTabs._gap * (_Side.values.length - 1)) / all)
        .clamp(_SideTabs._smallest, _SideTabs._largest);
      final titles = widget.tabs.fold(0.0, (sum, side) => sum + _width(side, size, side == _Side.queue ? count : null));
      final gap = ((room - titles) / max(1, widget.tabs.length - 1)).clamp(_SideTabs._closest, _SideTabs._farthest);
      return SizedBox(
        height: _SideTabs.height(context),
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: widget.edge - gap / 2),
            child: Row(children: [
              for (final side in widget.tabs) _tab(side, size, gap, side == _Side.queue ? count : null),
            ]),
          ),
        ),
      );
    });
  }

  Widget _tab(_Side side, double size, double gap, String? count) {
    final open = side == widget.open;
    return Semantics(
      key: open ? _open : null,
      selected: open,
      button: true,
      label: count == null ? side.label : '${side.label}, $count waiting',
      excludeSemantics: true,
      onTap: () => widget.onOpen(side),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: brand.inkTile,
        onTap: () => widget.onOpen(side),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gap / 2),
          child: SizedBox(
            height: _SideTabs.height(context),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedDefaultTextStyle(
                  duration: brand.quick,
                  style: _title(size).copyWith(color: open ? brand.snow : brand.snowFaint),
                  child: Text(side.label, maxLines: 1, softWrap: false),
                ),
                if (count != null) ...[
                  const SizedBox(width: _beforeCount),
                  AnimatedDefaultTextStyle(
                    duration: brand.quick,
                    style: _count(size).copyWith(color: open ? brand.accentLight : brand.snowFaint),
                    child: Text(count, maxLines: 1, softWrap: false),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Beside the player on a wide window, on the ink itself: tabs over the
/// transcript (under the chapter playing), a video's chapters, the show notes
/// or Up Next, one at a time; each fades into the next. It opens on the chapters,
/// or the notes; the transcript once the listener has gone to it, for the
/// episodes after too.
final class _SidePanel extends StatelessWidget {
  const _SidePanel({super.key, required this.episode, required this.player, required this.transcripts, required this.notes});
  final PodcastEpisode episode;
  final Player player;
  final Transcripts transcripts;
  final Widget notes;

  /// The least it takes of the window: all four tabs on one line, and rows
  /// that say what's in them.
  static const least = 320.0;

  @override
  Widget build(BuildContext context) {
    final chapters = player.chapters;
    final (:tabs, :open) = _sides(player, transcripts);
    final body = switch (open) {
      _Side.transcript => TranscriptView(
        episode: episode,
        padding: const EdgeInsets.only(left: 16, bottom: 24),
        top: chapters.isEmpty ? null : _ChapterBar(player: player, chapters: chapters),
      ),
      _Side.chapters => EdgeFade(
        child: ListView(padding: const EdgeInsets.fromLTRB(0, 12, 0, 48), children: [_ChapterList(player: player, chapters: chapters)]),
      ),
      _Side.notes => EdgeFade(child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 0, 48), children: [notes])),
      _Side.queue => const EdgeFade(
        top: 8,
        child: brand.Surface(
          palette: brand.Palette.ink,
          child: CustomScrollView(slivers: [UpNextSliver(edge: 16, padding: EdgeInsets.only(top: 4, bottom: 72))]),
        ),
      ),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // The first title over the words under it.
      _SideTabs(tabs: tabs, open: open, queued: Services.of(context).library.queue.length, edge: 16, onOpen: (side) => _lastSide.value = side),
      Expanded(
        child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : _sideFade,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: KeyedSubtree(key: ValueKey(open), child: body),
        ),
      ),
    ]);
  }
}

/// The chapter playing, over the transcript as Apple Podcasts puts it: its
/// title and "Chapter 3 of 10" on a faint ground; a click lists them all, to
/// play from another.
final class _ChapterBar extends StatelessWidget {
  const _ChapterBar({required this.player, required this.chapters});
  final Player player;
  final List<Chapter> chapters;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return StreamBuilder<int>(
      stream: TickerMode.valuesOf(context).enabled ? player.positionStream.map((p) => chapterAt(chapters, p)).distinct() : null,
      initialData: chapterAt(chapters, player.position),
      builder: (context, at) {
        final i = at.data ?? chapterAt(chapters, player.position);
        return Dropdown(
          tone: MenuTone.ink,
          items: [
            for (final (j, c) in chapters.indexed)
              MenuEntry(c.title, checked: j == i, count: clock(c.start), onPressed: () => unawaited(player.seek(c.start))),
          ],
          builder: (context, menu) => Semantics(
            button: true,
            label: i < 0 ? 'Chapters' : '${chapters[i].title}, chapter ${i + 1} of ${chapters.length}',
            excludeSemantics: true,
            child: Material(
              color: brand.snow.withValues(alpha: menu.isOpen ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                onTap: menu.toggle,
                borderRadius: BorderRadius.circular(12),
                hoverColor: brand.snow.withValues(alpha: 0.05),
                child: SizedBox(
                  height: 52,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16, right: 12),
                    child: Row(children: [
                      Expanded(
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(
                            i < 0 ? 'Chapters' : chapters[i].title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelLarge!.copyWith(color: brand.snow, fontSize: 14, fontWeight: FontWeight.w600, height: 1.25),
                          ),
                          Text(
                            i < 0 ? '${chapters.length} chapters' : 'Chapter ${i + 1} of ${chapters.length}',
                            style: text.labelMedium!.copyWith(color: brand.snowSoft, fontSize: 12, height: 1.3, fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ]),
                      ),
                      const GlyphIcon(Glyphs.chevronDown, size: 18, color: brand.snowSoft),
                    ]),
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

/// The mini player's speed and sleep buttons: an icon and a label, no ground.
Widget _pill(BuildContext context, {required Glyph icon, required String label, required bool active, required VoidCallback onTap}) => TextButton(
  onPressed: onTap,
  style: TextButton.styleFrom(
    foregroundColor: active ? brand.accentLight : brand.snow,
    minimumSize: const Size(0, 36),
    padding: const EdgeInsets.symmetric(horizontal: 10),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]),
  ),
  child: Row(mainAxisSize: MainAxisSize.min, children: [GlyphIcon(icon, size: 18), const SizedBox(width: 6), Text(label)]),
);

/// A control at either end of Now Playing's transport row: as tall as the
/// skips beside it, [child] above an optional [caption], and periwinkle while
/// [active].
Widget _sideControl(BuildContext context, {required Widget child, String? caption, required bool active, required VoidCallback onTap}) {
  final color = active ? brand.accentLight : brand.snow;
  final text = Theme.of(context).textTheme;
  return TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      foregroundColor: color,
      minimumSize: const Size(52, 48),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: text.labelLarge!.copyWith(fontSize: 17, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
    ),
    child: caption == null
      ? child
      : Column(mainAxisSize: MainAxisSize.min, children: [
          child,
          Text(caption, style: text.labelSmall!.copyWith(color: color, fontSize: 11, height: 1.2, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
  );
}

/// A button in Now Playing's top bar.
Widget _barButton({required Glyph icon, required String tip, double iconSize = 24, required VoidCallback onTap}) => Tooltip(
  message: tip,
  child: Semantics(
    label: tip,
    button: true,
    excludeSemantics: true,
    child: TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: brand.snow,
        minimumSize: const Size(_barButtonSize, _barButtonSize),
        padding: EdgeInsets.zero,
        shape: const CircleBorder(),
      ),
      child: GlyphIcon(icon, size: iconSize),
    ),
  ),
);

const _barButtonSize = 44.0;

/// Whether the app sets its own volume: on a computer, and in a browser on
/// one. A phone's or a tablet's own buttons set it there.
bool get hasVolume => const {TargetPlatform.macOS, TargetPlatform.windows, TargetPlatform.linux}.contains(defaultTargetPlatform);

/// The speaker for [player]'s volume: struck out when muted or at nothing,
/// then with more of its sound the louder it plays.
Glyph volumeGlyph(Player player) => switch (player.muted ? 0.0 : player.volume) {
  0 => Glyphs.volumeOff,
  < 0.34 => Glyphs.volumeNone,
  < 0.67 => Glyphs.volumeLow,
  _ => Glyphs.volume,
};

/// The speaker: a click mutes and unmutes [player] (so does M), and its
/// slider floats above it on glass while the pointer is over either. The
/// wheel turns it up and down there too.
final class VolumeButton extends StatefulWidget {
  const VolumeButton({super.key, required this.player, this.size = 24});
  final Player player;
  final double size;

  @override
  State<VolumeButton> createState() => _VolumeButtonState();
}

final class _VolumeButtonState extends State<VolumeButton> {
  final _panel = OverlayPortalController();
  final _link = LayerLink();
  Timer? _leaving;
  bool _dragging = false;

  @override
  void dispose() {
    _leaving?.cancel();
    super.dispose();
  }

  void _show() {
    _leaving?.cancel();
    if (!_panel.isShowing) _panel.show();
  }

  /// Gone a moment after the pointer leaves, so it can cross the gap
  /// between the button and the slider; not while the slider's held.
  void _leave() {
    _leaving?.cancel();
    _leaving = Timer(const Duration(milliseconds: 280), () {
      if (!_dragging && mounted) _panel.hide();
    });
  }

  /// A wheel's notch is a twentieth; the page under it doesn't scroll.
  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final player = widget.player;
      final from = player.muted ? 0.0 : player.volume;
      unawaited(player.setVolume(from + (e.scrollDelta.dy < 0 ? 0.05 : -0.05)));
      _show();
      _leave();
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final tip = player.muted ? 'Unmute (M)' : 'Mute (M)';
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _panel,
        overlayChildBuilder: (_) => CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.topCenter,
          followerAnchor: Alignment.bottomCenter,
          offset: const Offset(0, -4),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: MouseRegion(
              onEnter: (_) => _show(),
              onExit: (_) => _leave(),
              child: Listener(
                onPointerSignal: _wheel,
                child: ListenableBuilder(listenable: player, builder: (context, _) => _slider(context)),
              ),
            ),
          ),
        ),
        child: MouseRegion(
          onEnter: (_) => _show(),
          onExit: (_) => _leave(),
          child: Listener(
            onPointerSignal: _wheel,
            child: Semantics(
              label: tip,
              child: IconButton(
                onPressed: () => unawaited(player.toggleMute()),
                style: IconButton.styleFrom(foregroundColor: brand.snow, hoverColor: brand.inkTile),
                icon: GlyphIcon(volumeGlyph(player), size: widget.size),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Upright, on glass: a short track, louder up.
  Widget _slider(BuildContext context) {
    final player = widget.player;
    return SizedBox(
      width: 40,
      height: 132,
      child: Stack(children: [
        const Positioned.fill(child: Glass(tint: brand.glassDark, shape: StadiumBorder())),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                activeTrackColor: brand.snow,
                inactiveTrackColor: brand.snow.withValues(alpha: 0.16),
                thumbColor: brand.snow,
                overlayColor: Colors.transparent,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6, elevation: 0, pressedElevation: 0),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: Semantics(
                label: 'Volume',
                child: Slider(
                  key: const ValueKey('volume'),
                  value: player.muted ? 0 : player.volume,
                  semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                  onChangeStart: (_) => _dragging = true,
                  onChanged: (v) => unawaited(player.setVolume(v, keep: false)),
                  onChangeEnd: (v) {
                    _dragging = false;
                    unawaited(player.setVolume(v));
                  },
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

final class SpeedButton extends StatelessWidget {
  const SpeedButton({super.key, required this.player, this.inline = false});
  final Player player;

  /// In Now Playing's transport row: the speed alone, no icon.
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final speed = player.speed;
    return Dropdown(
      tone: MenuTone.ink,
      items: [
        for (final s in speeds)
          MenuEntry(
            s == 1.0 ? '1× · Normal' : speedLabel(s),
            checked: (s - speed).abs() < 0.01,
            tabular: true,
            onPressed: () => unawaited(player.setSpeed(s)),
          ),
      ],
      builder: (context, menu) => Tooltip(
        message: 'Playback speed',
        child: inline
          ? _sideControl(context, child: Text(speedLabel(speed)), active: (speed - 1).abs() > 0.01, onTap: menu.toggle)
          : _pill(
          context,
          icon: Glyphs.gauge,
          label: speedLabel(speed),
          active: (speed - 1).abs() > 0.01,
          onTap: menu.toggle,
        ),
      ),
    );
  }
}

final class _SleepButton extends StatefulWidget {
  const _SleepButton({required this.player, this.inline = false});
  final Player player;

  /// In Now Playing's transport row: the moon, and under it what's left.
  final bool inline;

  @override
  State<_SleepButton> createState() => _SleepButtonState();
}

final class _SleepButtonState extends State<_SleepButton> {
  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final sleep = player.sleep;
    final label = switch (sleep) {
      SleepAt(:final at) => clock(at.difference(DateTime.now()) + const Duration(milliseconds: 999)),
      SleepAtEnd() => 'End of episode',
      null => '',
    };
    return Dropdown(
      tone: MenuTone.ink,
      items: [
        if (sleep is SleepAt) ...[
          MenuEntry('5 more minutes', icon: Glyphs.clock, onPressed: () => player.extendSleep(const Duration(minutes: 5))),
          const MenuDivider(),
        ],
        const MenuHeader('Stop playing'),
        for (final minutes in const [5, 10, 15, 30, 45, 60, 90])
          MenuEntry(
            minutes < 60 ? 'In $minutes minutes' : (minutes == 60 ? 'In 1 hour' : 'In 1 hour 30 minutes'),
            checked: sleep is SleepAt && sleep.length == Duration(minutes: minutes),
            tabular: true,
            onPressed: () => player.setSleep(SleepAt(DateTime.now().add(Duration(minutes: minutes)), Duration(minutes: minutes))),
          ),
        MenuEntry('At the end of this episode', checked: sleep is SleepAtEnd, onPressed: () => player.setSleep(const SleepAtEnd())),
        if (sleep != null) ...[
          const MenuDivider(),
          MenuEntry('Turn off', icon: Glyphs.power, onPressed: () => player.setSleep(null)),
        ],
      ],
      builder: (context, menu) => Tooltip(
        message: 'Sleep timer',
        child: widget.inline
          ? _sideControl(
              context,
              child: GlyphIcon(sleep == null ? Glyphs.moon : Glyphs.moonFilled, size: sleep == null ? 26 : 20),
              caption: switch (sleep) {
                SleepAt() => label,
                SleepAtEnd() => 'End',
                null => null,
              },
              active: sleep != null,
              onTap: menu.toggle,
            )
          : _pill(
          context,
          icon: sleep == null ? Glyphs.moon : Glyphs.moonFilled,
          label: label,
          active: sleep != null,
          onTap: menu.toggle,
        ),
      ),
    );
  }
}

/// Opens Up Next: Now Playing on its tab, or its list in a sheet with nothing
/// loaded.
void showUpNext(BuildContext context) {
  if (Services.of(context).player.current == null) return unawaited(showUpNextSheet(context));
  _lastSide.value = _Side.queue;
  unawaited(showNowPlaying(context));
}

/// A video being saved or added to a podcast: one at a time.
final _keeping = ValueNotifier(false);

void _runKeep(BuildContext context, Future<void> Function(BuildContext context) action) {
  if (_keeping.value) return;
  _keeping.value = true;
  unawaited(action(context).whenComplete(() => _keeping.value = false));
}

/// Opens the paper picker sheet for saving a playing YouTube video to Library
/// or adding it to one of the listener's own podcasts.
Future<void> _showSaveVideoSheet(BuildContext context, PodcastEpisode episode) {
  final sheet = _SaveVideoSheet(episode: episode, outer: context);
  if (MediaQuery.sizeOf(context).width >= 760) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: brand.Surface.of(context).sheet,
        surfaceTintColor: brand.Surface.of(context).sheet,
        insetPadding: const EdgeInsets.all(40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(padding: const EdgeInsets.only(top: 16), child: sheet),
        ),
      ),
    );
  }
  return showSheet(context, (context) => SingleChildScrollView(child: sheet), maxWidth: 520);
}

final class _SaveVideoSheet extends StatelessWidget {
  const _SaveVideoSheet({required this.episode, required this.outer});
  final PodcastEpisode episode;
  final BuildContext outer;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final s = Services.of(context);
    final text = Theme.of(context).textTheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final videoId = episode.videoId;
    if (videoId == null) return const SizedBox.shrink();
    final url = youTubeVideoUrl(videoId);
    return ListenableBuilder(
      listenable: Listenable.merge([_keeping, s.library, s.account, s.feeds]),
      builder: (context, _) {
        final show = s.library.podcast(episode.podcastId);
        final kept = show?.followed ?? false;
        final ofFeed = show?.kind == PodcastKind.youtubeFeed;
        final user = s.account.user;
        final planned = user != null && user.plan != Plan.free;
        final ownList = ownPodcasts(context);
        final busy = _keeping.value;

        void closeAnd(Future<void> Function(BuildContext context) action) {
          Navigator.of(context).pop();
          if (outer.mounted) _runKeep(outer, action);
        }

        Widget iconTile(Glyph glyph, Color fg, Color bg) => Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
          alignment: Alignment.center,
          child: GlyphIcon(glyph, size: 18, color: fg),
        );

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      'Save video',
                      style: text.titleLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                    ),
                  ),
                  if (wide)
                    Transform.translate(
                      offset: const Offset(10, 0),
                      child: IconButton(
                        tooltip: 'Close',
                        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: GlyphIcon(Glyphs.close, size: 18, color: p.fgSoft),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: kept
                  ? _SaveSheetRow(
                      leading: iconTile(Glyphs.check, p.ok, p.ok.withValues(alpha: 0.12)),
                      title: 'In your Library',
                      subtitle: show != null && !show.isYouTube ? 'From “${show.title}”' : null,
                      onTap: null,
                    )
                  : show == null
                  ? const SizedBox.shrink()
                  : ofFeed
                  ? _SaveSheetRow(
                      leading: iconTile(Glyphs.plus, p.link, p.tint),
                      title: 'Follow “${show.title}”',
                      subtitle: 'Keep new episodes in your Library',
                      onTap: busy ? null : () => closeAnd((c) => followShow(c, show)),
                    )
                  : _SaveSheetRow(
                      leading: iconTile(Glyphs.save, p.link, p.tint),
                      title: 'Add to Library',
                      subtitle: 'Keep this video on this device',
                      onTap: busy
                        ? null
                        : () {
                            Navigator.of(context).pop();
                            s.podcasts.followShow(show);
                            if (outer.mounted) tell(outer, 'Added “${episode.title}” to your library.');
                          },
                    ),
              ),
              const SizedBox(height: 8),
              Divider(height: 1, indent: 24, endIndent: 24, color: p.line),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  'Add to a podcast of yours',
                  style: text.labelMedium!.copyWith(color: p.fgSoft, fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  if (planned || ownList.isNotEmpty) ...[
                    for (final own in ownList) ...[
                      Builder(builder: (context) {
                        final alreadyIn = own.show != null && s.library.episodes(own.show!.id).any((x) => x.videoId == videoId);
                        return _SaveSheetRow(
                          leading: Artwork(url: own.feed?.imageUrl ?? own.show?.artworkUrl, title: own.title, size: 36, radius: 8),
                          title: own.title,
                          trailing: alreadyIn
                            ? Row(mainAxisSize: MainAxisSize.min, children: [
                                GlyphIcon(Glyphs.check, size: 16, color: p.ok),
                                const SizedBox(width: 4),
                                Text('Added', style: text.labelMedium!.copyWith(color: p.ok, fontWeight: FontWeight.w600)),
                              ])
                            : GlyphIcon(Glyphs.plus, size: 18, color: p.fgFaint),
                          onTap: busy || alreadyIn ? null : () => closeAnd((c) => addVideoToOwnPodcast(c, url, own, title: episode.title)),
                        );
                      }),
                    ],
                    _SaveSheetRow(
                      leading: iconTile(Glyphs.plus, p.link, p.tint),
                      title: 'New podcast…',
                      titleColor: p.link,
                      onTap: busy ? null : () => closeAnd((c) => addVideoToOwnPodcast(c, url, null, title: episode.title)),
                    ),
                  ] else
                    _SaveSheetRow(
                      leading: iconTile(Glyphs.plus, p.link, p.tint),
                      title: 'New podcast…',
                      subtitle: 'Gather YouTube videos under your own name and artwork.',
                      onTap: busy ? null : () => closeAnd((c) => addVideoToOwnPodcast(c, url, null, title: episode.title)),
                    ),
                ]),
              ),
            ]),
          ),
        );
      },
    );
  }
}

final class _SaveSheetRow extends StatelessWidget {
  const _SaveSheetRow({required this.leading, required this.title, this.subtitle, this.trailing, this.titleColor, required this.onTap});
  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Color? titleColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final rest = p.hover.withAlpha(0);
    final body = Row(children: [
      SizedBox(width: 36, child: Center(child: leading)),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodyLarge!.copyWith(color: titleColor ?? p.fg, fontWeight: FontWeight.w600, fontSize: 15),
          ),
          if (subtitle case final subtitle?) ...[
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13),
            ),
          ],
        ]),
      ),
      if (trailing case final trailing?) ...[
        const SizedBox(width: 12),
        trailing,
      ],
    ]);
    if (onTap == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: body),
      );
    }
    return TextButton(
      onPressed: onTap,
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(double.infinity, 52)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
        alignment: Alignment.centerLeft,
        shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff,
        )),
        backgroundColor: WidgetStateProperty.fromMap({
          WidgetState.pressed: p.press,
          WidgetState.hovered | WidgetState.focused: p.hover,
          WidgetState.any: rest,
        }),
        overlayColor: WidgetStatePropertyAll(rest),
        elevation: const WidgetStatePropertyAll(0),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: body,
    );
  }
}
