// What an iPhone Duo's window has that Flutter doesn't say yet: the side iOS
// puts an app's bars down, and the fold. ios/Runner/Duo.swift tells of both as
// they change, and [DuoWindow] gives them to every page: the fold as one of
// MediaQuery's display features, which is how Android tells of a foldable's,
// so dialogs, sheets and menus keep clear of it by themselves.
//
// Flutter is getting both: flutter/flutter#193025 is the fold, #197207 the
// side. With them this file and the runner's half go.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'log.dart';

const _channel = MethodChannel('listenjar/duo');
final _log = Logger('duo');

/// The side of the window that holds the bars, under the camera and the clock:
/// both sides of a phone that's closed, by how it's held, the right of one
/// opened in landscape, and the outer side of each app in Split View.
/// [room] is where on it bars may stand.
typedef BarSide = ({bool left, Rect room});

typedef _Shape = ({BarSide? bar, DisplayFeature? fold});
const _Shape _flat = (bar: null, fold: null);

/// How wide the strip is that holds the bars. iOS says so as the window's
/// padding, but not to the left app in Split View, which has no clock on its
/// side, nor while the clock is hidden.
const _strip = 84.0;

/// Gives [child] the shape of the window it's in.
final class DuoWindow extends StatefulWidget {
  const DuoWindow({super.key, required this.child});
  final Widget child;

  /// The side the bars are on; null where they're at the top and the bottom,
  /// as everywhere but on an iPhone Duo.
  static BarSide? barOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Bar>()?.bar;

  /// The window's padding with the whole strip in it.
  static EdgeInsets paddingOf(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return switch (barOf(context)) {
      null => padding,
      (left: true, room: _) => padding.copyWith(left: math.max(padding.left, _strip)),
      (left: false, room: _) => padding.copyWith(right: math.max(padding.right, _strip)),
    };
  }

  /// Where a page's pictures and glass start: past the sidebar, which the
  /// page has as padding, and under the bars.
  static double edgeOf(BuildContext context) => (barOf(context)?.left ?? false) ? 0 : MediaQuery.paddingOf(context).left;

  @override
  State<DuoWindow> createState() => _DuoWindowState();
}

final class _DuoWindowState extends State<DuoWindow> {
  _Shape _shape = _flat;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    _channel.setMethodCallHandler((call) async => _take(call.arguments));
    unawaited(_ask());
  }

  /// As it is now: the runner told of it before Dart was listening. Without a
  /// runner that knows, as in the UI tests and under a patch of an older
  /// build, the window has neither.
  Future<void> _ask() async {
    try {
      _take(await _channel.invokeMethod<Object?>('shape'));
    } on MissingPluginException catch (e) {
      _log.fine('No runner tells of a fold: $e');
    } on PlatformException catch (e) {
      _log.fine('The window’s shape isn’t known: $e');
    }
  }

  void _take(Object? said) {
    if (!mounted || said is! Map<Object?, Object?>) return;
    Rect? rect(String key) => switch (said[key]) {
      [final double left, final double top, final double width, final double height] => Rect.fromLTWH(left, top, width, height),
      _ => null,
    };
    final (left, right) = (rect('left'), rect('right'));
    final fold = rect('fold');
    final bent = said['bent'] == true;
    setState(() => _shape = (
      bar: left != null ? (left: true, room: left) : right != null ? (left: false, room: right) : null,
      fold: fold == null ? null : DisplayFeature(
        // Lying flat the fold takes no room, but it's still where the window
        // would part ([foldOf]).
        bounds: bent ? fold : Rect.fromCenter(
          center: fold.center,
          width: fold.width < fold.height ? 0 : fold.width,
          height: fold.width < fold.height ? fold.height : 0,
        ),
        type: DisplayFeatureType.fold,
        state: bent ? DisplayFeatureState.postureHalfOpened : DisplayFeatureState.postureFlat,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return _Bar(
      bar: _shape.bar,
      child: MediaQuery(
        data: switch (_shape.fold) {
          final fold? => media.copyWith(displayFeatures: [...media.displayFeatures, fold]),
          null => media,
        },
        child: widget.child,
      ),
    );
  }
}

final class _Bar extends InheritedWidget {
  const _Bar({required this.bar, required super.child});
  final BarSide? bar;

  @override
  bool updateShouldNotify(_Bar old) => bar != old.bar;
}

/// A fold across the whole window: where it is, whether it's [upright], as in
/// a book, or lies across, as in a laptop, and whether the window is [bent]
/// there now rather than flat.
typedef Fold = ({Rect at, bool upright, bool bent});

/// The window's fold, if it has one from edge to edge.
Fold? foldOf(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  for (final feature in MediaQuery.displayFeaturesOf(context)) {
    if (feature.type != DisplayFeatureType.fold && feature.type != DisplayFeatureType.hinge) continue;
    final at = feature.bounds;
    final upright = at.top <= 0 && at.bottom >= size.height;
    if (!upright && (at.left > 0 || at.right < size.width)) continue;
    return (at: at, upright: upright, bent: feature.state == DisplayFeatureState.postureHalfOpened);
  }
  return null;
}
