// Listenjar's duckfunnel for UI tests: the operations of duckfunnel.yaml,
// which keeps what it's told. Each test is a client of its own, whose ID is
// its name, and any secret does.
import 'dart:convert';
import 'dart:io';

import 'package:desktop/duckfunnel/models.dart';

import 'serve.dart';

/// Where tests read what a client told, at `/<client>`: [Told].
const toldPath = '/test/told';

/// What a client told, oldest first.
typedef Told = ({List<NewEvent> events, List<Online> online, List<Forget> forgotten});

Told decodeTold(Object? json) {
  final {'events': events as List<Object?>, 'online': online as List<Object?>, 'forgotten': forgotten as List<Object?>} =
    json as Map<String, Object?>;
  return (
    events: [for (final e in events) NewEvent.fromJson(e)],
    online: [for (final o in online) Online.fromJson(o)],
    forgotten: [for (final f in forgotten) Forget.fromJson(f)],
  );
}

Future<HttpServer> serveDuckfunnel(List<String> unknown) {
  final clients = <String, Told>{};
  Told of(String client) => clients.putIfAbsent(client, () => (events: [], online: [], forgotten: []));

  return serve('duckfunnel', unknown, (request) async {
    final body = await utf8.decodeStream(request);
    if (request.uri.pathSegments case ['test', 'told', final client]) {
      final told = of(client);
      return json(request, {'events': told.events, 'online': told.online, 'forgotten': told.forgotten});
    }
    final basic = request.headers.value(HttpHeaders.authorizationHeader)?.replaceFirst('Basic ', '');
    if (basic == null) return status(request, HttpStatus.unauthorized);
    final told = of(utf8.decode(base64.decode(basic)).split(':').first);
    switch ('${request.method} ${request.uri.path}') {
      case 'POST /v1/events':
        final events = NewEvents.fromJson(jsonDecode(body)).events;
        told.events.addAll(events);
        return json(request, Stored(accepted: events.length, duplicate: 0, dropped: 0).toJson());
      case 'POST /v1/online':
        told.online.add(Online.fromJson(jsonDecode(body)));
        return status(request, HttpStatus.noContent);
      case 'POST /v1/forget':
        told.forgotten.add(Forget.fromJson(jsonDecode(body)));
        return status(request, HttpStatus.noContent);
      default:
        return false;
    }
  });
}
