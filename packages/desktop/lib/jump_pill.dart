// How far the listener has just skipped, on every seek bar (now_playing.dart,
// watch_view.dart): a white pill over the bar's head, saying what their
// skips come to (player.dart adds them up), and gone once they rest.
import 'package:material_ui/material_ui.dart';

import 'player.dart';
import 'theme.dart' as brand;
import 'ui.dart' show clock;

/// "+30" or "−15", from a minute on "+1:30", and "0" back where they began.
String _far(Duration by) {
  final s = (by.inMilliseconds / 1000).round();
  if (s == 0) return '0';
  return '${s < 0 ? '−' : '+'}${s.abs() < 60 ? s.abs() : clock(Duration(seconds: s.abs()))}';
}

/// Builds with the jump the listener has just made, if it's a [T], and how
/// much of it is to show: it comes up to 1 as they jump and goes back to 0
/// once they rest, at once with reduced motion. At 0 there's nothing.
final class Jumps<T extends Jump> extends StatefulWidget {
  const Jumps({super.key, required this.player, required this.builder});
  final Player player;
  final Widget Function(BuildContext context, T jump, double shown) builder;

  @override
  State<Jumps<T>> createState() => _JumpsState();
}

final class _JumpsState<T extends Jump> extends State<Jumps<T>> with SingleTickerProviderStateMixin {
  late final _up = AnimationController(vsync: this, duration: brand.quick, value: _now == null ? 0 : 1);
  late final _shown = CurvedAnimation(parent: _up, curve: brand.easeOutExpo, reverseCurve: brand.easeOutExpo.flipped);

  T? get _now => switch (widget.player.jumped.value) {
    final T jump => jump,
    _ => null,
  };

  /// The last there was, as it goes.
  late var _last = _now;

  @override
  void initState() {
    super.initState();
    widget.player.jumped.addListener(_jumped);
  }

  @override
  void dispose() {
    widget.player.jumped.removeListener(_jumped);
    _shown.dispose();
    _up.dispose();
    super.dispose();
  }

  void _jumped() {
    final now = _now;
    if (now != null) setState(() => _last = now);
    if (MediaQuery.disableAnimationsOf(context)) {
      _up.value = now == null ? 0 : 1;
    } else if (now == null) {
      _up.reverse();
    } else {
      _up.forward();
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _shown,
    builder: (context, _) => switch (_last) {
      final jump? when _shown.value > 0 => widget.builder(context, jump, _shown.value),
      _ => const SizedBox.shrink(),
    },
  );
}

/// The pill, laid over a seek bar [at] of the way along it, 0 to 1. The bar
/// starts and ends [inset] into the pill's box; the pill keeps [ends] from
/// the box's own ends, and is as high in it as [vertical] says, as an
/// [Alignment] would.
final class JumpPill extends StatelessWidget {
  const JumpPill({super.key, required this.player, required this.at, this.inset = 0, this.ends = 0, this.vertical = 0});
  final Player player;
  final double at;
  final double inset;
  final double ends;
  final double vertical;

  static const height = 20.0;

  /// The largest text a bar has room for.
  static const maxScale = 1.3;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: maxScale);
    return IgnorePointer(
      // The bar itself says where it is.
      child: ExcludeSemantics(
        child: Jumps<Skips>(
          player: player,
          builder: (context, skips, shown) => CustomSingleChildLayout(
            delegate: _Along(at: at, inset: inset, ends: ends, vertical: vertical),
            child: Transform.scale(
              scale: shown,
              child: Container(
                height: scaler.scale(height),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: const ShapeDecoration(color: brand.white, shape: StadiumBorder()),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    _far(skips.by),
                    textScaler: scaler,
                    style: Theme.of(context).textTheme.labelMedium!.copyWith(
                      color: brand.ink,
                      fontSize: 12,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _Along extends SingleChildLayoutDelegate {
  const _Along({required this.at, required this.inset, required this.ends, required this.vertical});
  final double at;
  final double inset;
  final double ends;
  final double vertical;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (inset + (size.width - 2 * inset) * at - childSize.width / 2).clamp(ends, size.width - ends - childSize.width),
    (size.height - childSize.height) * (1 + vertical) / 2,
  );

  @override
  bool shouldRelayout(_Along old) => old.at != at || old.inset != inset || old.ends != ends || old.vertical != vertical;
}
