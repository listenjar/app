import 'dart:async';
import 'dart:collection';

import 'package:cancellation_token/cancellation_token.dart';

/// A few turns at once, the rest in the order they're asked for: what shows
/// share, so one asking all day never keeps another out.
final class Slots {
  Slots(this._free);
  int _free;
  final _waiting = Queue<Completer<void>>();

  /// Runs [action] in its turn.
  Future<T> use<T>(CancellationToken token, Future<T> Function() action) async {
    await _take(token);
    try {
      return await action();
    } finally {
      _give();
    }
  }

  Future<void> _take(CancellationToken token) async {
    if (_free > 0) {
      _free--;
      return;
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    try {
      await turn.future.asCancellable(token);
    } catch (_) {
      // Stopped as its turn came: the turn is the next one's.
      if (!_waiting.remove(turn)) _give();
      rethrow;
    }
  }

  void _give() {
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    } else {
      _free++;
    }
  }
}
