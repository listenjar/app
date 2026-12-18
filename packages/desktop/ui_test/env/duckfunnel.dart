// What UI tests read from Listenjar's duckfunnel, duckfunnel-mock (started by e2eenv),
// in the models generated from duckfunnel.yaml: each test is a client of its
// own, whose ID is its name, and any secret does.
import 'package:desktop/duckfunnel/models.dart';

/// Where tests read what a client told, at `/<client>`: [Told].
const toldPath = '/test/told';

/// Where tests set a client's clock, at `/<client>`: `{"now": <RFC 3339>}`.
const clockPath = '/test/clock';

/// Where tests name the events refused from a client, at `/<client>`:
/// `{"names": [...]}`.
const refusePath = '/test/refuse';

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
