// What draws a picture, for UI tests: it loads anything at once, as 1080p,
// and draws nothing. The ones there are now are in [shown].
import 'dart:async';

import 'package:desktop/picture.dart';
import 'package:flutter/widgets.dart';

final class SilentPicture extends ChangeNotifier implements Picture {
  /// Those loaded and not gone yet.
  static final shown = <SilentPicture>[];

  /// What a seek takes to get there; at once if null.
  static Future<void>? arrival;

  /// What it was told to load.
  Uri? url;

  @override
  Listenable get changes => this;
  @override
  bool get ready => loaded;
  @override
  bool loaded = false;
  @override
  bool get seeking => _seek != null;
  Object? _seek;
  @override
  bool get ended => false;
  @override
  Duration position = Duration.zero;
  @override
  Size? get size => loaded ? const Size(1920, 1080) : null;
  @override
  bool? get hardware => loaded ? true : null;
  @override
  Duration get ahead => const Duration(minutes: 1);
  @override
  double? get fetching => null;
  @override
  int get dropped => 0;
  @override
  int get frames => 0;
  @override
  Object? get failure => null;
  @override
  Map<String, Object?>? get diagnostics => null;

  bool _gone = false;

  @override
  Future<void> load(Uri url, {required Duration from}) async {
    if (_gone) return;
    this.url = url;
    position = from;
    loaded = true;
    shown.add(this);
    notifyListeners();
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {
    this.position = position;
    final arrival = SilentPicture.arrival;
    if (arrival == null) return;
    final seek = _seek = Object();
    unawaited(arrival.then((_) {
      if (_gone || !identical(_seek, seek)) return;
      _seek = null;
      notifyListeners();
    }));
  }
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Widget view({int priority = 0, int order = 0, bool active = true}) => const SizedBox.expand();

  @override
  Future<void> dispose() async {
    if (_gone) return;
    _gone = true;
    shown.remove(this);
    super.dispose();
  }
}
