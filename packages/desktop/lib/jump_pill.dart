// How far the listener has just jumped, on every seek bar (now_playing.dart,
// watch_view.dart): a white pill over the bar's head, saying what their
// jumps come to (player.dart adds them up), and gone once they rest.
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

/// Builds with how far the listener has just jumped, and how much of that is
/// to show: it comes up to 1 as they jump and goes back to 0 once they rest,
/// at once with reduced motion.
final class Jumps extends StatefulWidget {
  const Jumps({super.key, required this.player, required this.builder});
  final Player player;
  final Widget Function(BuildContext context, String far, double shown) builder;

  @override
  State<Jumps> createState() => _JumpsState();
}

final class _JumpsState extends State<Jumps> with SingleTickerProviderStateMixin {
  late final _up = AnimationController(vsync: this, duration: brand.quick, value: _by == null ? 0 : 1);
  late final _shown = CurvedAnimation(parent: _up, curve: brand.easeOutExpo, reverseCurve: brand.easeOutExpo.flipped);

  Duration? get _by => widget.player.jumped.value;

  /// The last there was, as it goes.
  late var _last = _by ?? Duration.zero;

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
    final by = _by;
    if (by != null) setState(() => _last = by);
    if (MediaQuery.disableAnimationsOf(context)) {
      _up.value = by == null ? 0 : 1;
    } else if (by == null) {
      _up.reverse();
    } else {
      _up.forward();
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _shown,
    builder: (context, _) => widget.builder(context, _far(_last), _shown.value),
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
        child: Jumps(
          player: player,
          builder: (context, far, shown) => shown == 0
            ? const SizedBox.shrink()
            : CustomSingleChildLayout(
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
                        far,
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
