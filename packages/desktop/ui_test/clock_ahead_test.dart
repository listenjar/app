// A device whose clock is hours ahead still counts its use, at the server's
// time, where duckfunnel would drop what it stamped.
import 'harness/harness.dart';

const _client = 'clock-ahead';
const _ahead = Duration(hours: 3);

void main() => uiTest(
  'use is counted at the server’s time on a device whose clock is off',
  counted: (client: _client, asks: false),
  clock: (now: () => DateTime.now().add(_ahead), every: const Duration(minutes: 1)),
  (ui) async {
    final opened = await ui.heard('it opened', () => told(_client), (t) => t.events.isNotEmpty);
    expect(opened.events.single.name, 'app_opened');
    expect(DateTime.parse(opened.events.single.time!).difference(DateTime.now()).abs(), lessThan(const Duration(minutes: 1)));
  },
);
