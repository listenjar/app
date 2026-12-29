// iOS, as far as the app's sync has to do with it: BackgroundRefresh.swift's
// wakes, Transfers.swift's downloads and uploads, and Pushes.swift's address.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:desktop/system_transfers.dart';
import 'package:flutter/services.dart';

import 'harness.dart';

final class Phone {
  Phone(this._ui) {
    _messenger
      ..setMockMethodCallHandler(_refresh, (call) async {
        call.method == 'wake' ? wakesFor = (call.arguments as List).cast() : heard.add(call.method);
        return null;
      })
      ..setMockMethodCallHandler(_transfers, _transfer)
      ..setMockMethodCallHandler(_pushes, (call) async {
        if (call.method == 'forget') address = null;
        if (call.method == 'forget') return null;
        return address ?? (throw PlatformException(code: 'address', message: 'no connection'));
      });
    systemTransfers = SystemTransfers();
    addTearDown(() {
      systemTransfers = null;
      _messenger
        ..setMockMethodCallHandler(_refresh, null)
        ..setMockMethodCallHandler(_transfers, null)
        ..setMockMethodCallHandler(_pushes, null);
    });
  }

  final Ui _ui;
  static const _refresh = MethodChannel('listenjar/refresh');
  static const _transfers = MethodChannel('listenjar/transfers');
  static const _pushes = MethodChannel('listenjar/pushes');
  TestDefaultBinaryMessenger get _messenger => _ui.tester.binding.defaultBinaryMessenger;

  /// What the app last asked to be woken for, and what else it asked.
  List<String>? wakesFor;
  final heard = <String>[];

  /// Its address at Apple's push service; null while it can't have one.
  String? address = 'ab' * 32;

  /// Tells the app to [method], until it answers.
  Future<Object?> tells(String method) => _tell(_refresh, method);

  /// Our server's push of what's new in [feeds] wakes the app, until it answers.
  Future<void> pushes(List<String> feeds) => _tell(_refresh, 'refresh', feeds);

  Future<Object?> _tell(MethodChannel channel, String method, [Object? arguments]) async {
    final answer = await _messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
    return channel.codec.decodeEnvelope(answer!);
  }

  /// Waits until [done], at most half a minute, after the app was left ([leaves]):
  /// it draws no frames then to wait for.
  Future<void> asleepUntil(String what, FutureOr<bool> Function() done) async {
    final waited = Stopwatch()..start();
    while (!await done()) {
      if (waited.elapsed > const Duration(seconds: 30)) fail('Waited too long for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  void leaves() => _goes(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
  void opens() => _goes(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
  void _goes(List<AppLifecycleState> states) => states.forEach(_ui.tester.binding.handleAppLifecycleStateChanged);

  /// What it was asked to transfer and hasn't yet.
  final asked = <String, Map<String, Object?>>{};

  /// Whether it transfers what it's asked for at once, as for an app in front.
  bool moves = true;

  /// Whether the app is there to hear what comes of it.
  bool appHears = true;

  /// What the media servers answer the next downloads with, in place of them.
  final answers = <int>[];

  /// What it transferred.
  final did = <String>[];

  Future<Object?> _transfer(MethodCall call) async {
    switch (call.method) {
      case 'running':
        return {for (final id in asked.keys) id: 0};
      case 'begin':
        for (final t in (call.arguments as List).cast<Map<Object?, Object?>>()) {
          asked[t['id'] as String] = t.cast();
        }
        if (moves) unawaited(move());
      case 'cancel':
        (call.arguments as List).forEach(asked.remove);
    }
    return null;
  }

  /// What it's at: each once, however many it was asked for meanwhile.
  final _moving = <String>{};

  /// Transfers all it was asked for, in its own time.
  Future<void> move() async {
    for (final MapEntry(key: id, value: transfer) in [...asked.entries]) {
      if (!_moving.add(id)) continue;
      final (status, error) = await _carryOut(id, transfer);
      _moving.remove(id);
      // Dropped meanwhile.
      if (asked.remove(id) == null) continue;
      did.add(id);
      if (appHears) await _tell(_transfers, 'ended', {'id': id, 'status': status, 'error': error});
    }
  }

  /// Says how far it is with [id], a few times a second.
  Stream<List<int>> _telling(String id, Stream<List<int>> bytes) {
    final told = Stopwatch()..start();
    var through = 0;
    return bytes.map((chunk) {
      through += chunk.length;
      if (appHears && told.elapsedMilliseconds > 100) {
        told.reset();
        unawaited(_tell(_transfers, 'moved', {id: through}));
      }
      return chunk;
    });
  }

  Future<(int?, String?)> _carryOut(String id, Map<String, Object?> transfer) async {
    final from = transfer['from'] as String?;
    if (from == null && answers.isNotEmpty) return (answers.removeAt(0), null);
    final http = HttpClient()..userAgent = null;
    try {
      final request = await http.openUrl(transfer['method'] as String, Uri.parse(transfer['url'] as String));
      (transfer['headers'] as Map).forEach((name, value) => request.headers.set('$name', value as Object));
      if (from != null) {
        request.contentLength = await File(from).length();
        await request.addStream(_telling(id, File(from).openRead()));
      }
      final response = await request.close();
      if (from != null || response.statusCode ~/ 100 != 2) {
        await response.drain<void>();
      } else {
        final to = transfer['to'] as String;
        final coming = File('$to.coming');
        await _telling(id, response).pipe(coming.openWrite());
        await coming.rename(to);
      }
      return (response.statusCode, null);
    } on IOException catch (e) {
      return (null, '$e');
    } finally {
      http.close(force: true);
    }
  }
}
