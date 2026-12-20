// What draws an episode's picture, without sound, which [Watch] (watch.dart)
// keeps in step with the sound's (sound.dart). It's made when there's a
// picture to see and gone when there isn't, so listening costs nothing of it.
// UI tests put one that draws nothing in its place. libmpv draws it in the
// installed apps (picture_mpv.dart), the browser's own player in a browser
// (picture_web.dart).
import 'package:flutter/widgets.dart';

import 'picture_mpv.dart' if (dart.library.js_interop) 'picture_web.dart' as impl;
import 'youtube.dart' show PictureCodec;

abstract class Picture {
  /// Anything below changed, but the position.
  Listenable get changes;

  /// Has a frame to show.
  bool get ready;

  /// Opened; until then nothing below is said of it.
  bool get loaded;
  bool get seeking;

  /// At its end.
  bool get ended;
  Duration get position;

  /// The picture's size, once known.
  Size? get size;

  /// Whether the hardware decodes it; null until it says.
  bool? get hardware;

  /// What's fetched past [position].
  Duration get ahead;

  /// Bytes a second, while it's fetching.
  double? get fetching;

  /// Frames it couldn't show in time, since it loaded.
  int get dropped;

  /// Cumulative frames decoded or presented since it loaded (0 where unknown).
  int get frames => 0;

  /// Why this picture broke after opening, if it reported an error itself.
  Object? get failure => null;

  /// Platform-specific playback diagnostics for kaput reports, when available.
  Map<String, Object?>? get diagnostics => null;

  /// Loads [url], paused at [from].
  Future<void> load(Uri url, {required Duration from});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);

  /// Draws it, as large as its box lets it. When several views show the same
  /// picture at once (mini player, Now Playing, full screen), a platform with
  /// a single element puts it in the active view with the highest ([priority], [order]).
  Widget view({int priority = 0, int order = 0, bool active = true});
  Future<void> dispose();
}

/// The platform's picture.
Picture openPicture() => impl.openPicture();

/// Whether the platform decodes these in hardware nowhere, so they're only
/// for who asks for them (a sharpness pinned).
bool get appleDecoders => impl.appleDecoders;

/// Whether the platform plays YouTube's pictures of [codec] at all: libmpv
/// does every one, a browser the ones it says it does.
bool playsCodec(PictureCodec codec) => impl.playsCodec(codec);

/// The order of YouTube's codecs, of pictures equally sharp: the easiest to
/// decode first, unless the file one comes in is slow to start partway here.
List<PictureCodec> get codecOrder => impl.codecOrder;

/// Whether pictures draw on this platform at all (video.dart's showsPictures).
bool get drawsPictures => impl.drawsPictures;
