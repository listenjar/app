// Our server waking this iPhone or iPad for new episodes, through Apple's push
// service (ios/Runner/Pushes.swift). iOS opens a closed app when it likes, for
// some once a day, so an RSS feed that only an iPhone fills would wait for its
// owner. The server looks at the listener's shows on YouTube instead, and once
// one has something new, a push that shows nothing has iOS open the app to
// bring it (schedule.dart). When the episode isn't there hours later, the
// server's next one is a notification that says so.
//
// The server keeps this device's address with the session, and forgets it when
// they sign out. It may not hear of that, offline: iOS gives the address up too,
// and Apple tells the server so. Only who has a YouTube show in their Cloud
// gives it one.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, PlatformException;

import 'backend/api.dart' show PushDevice;
import 'feeds.dart';
import 'log.dart';

final _log = Logger('pushes');

const _channel = MethodChannel('listenjar/pushes');

Future<void>? _telling;

/// Has the server wake this device for the shows in [feeds]: at each opening, as
/// iOS may give the device another address, and it may be in another time zone.
/// The listener is asked nothing.
Future<void> letServerWake(Feeds feeds) => _telling ??= _tell(feeds).whenComplete(() => _telling = null);

/// Signed out: nobody wakes this device any more.
Future<void> letNobodyWake() async {
  try {
    await _telling;
    await _channel.invokeMethod<void>('forget');
  } on MissingPluginException catch (e) {
    _log.fine('No runner to be woken by: $e');
  }
}

Future<void> _tell(Feeds feeds) async {
  try {
    final address = await _channel.invokeMethod<String>('address');
    if (address == null) return;
    await feeds.wakeHere(PushDevice(token: address, utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes));
  } on MissingPluginException catch (e) {
    _log.fine('No runner to be woken by: $e');
  } on PlatformException catch (e) {
    _log.warning('iOS gives no address to be woken at', e);
  } on CancelledException {
    // Signed out, or too slow: the next opening says.
  } catch (e) {
    _log.info('Couldn’t say where to be woken', e);
  }
}
