// When a YouTube video came out, as a playlist looked at lists it: how long
// ago, as YouTube says it, until the video's own page gives the day, with its
// year.
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/sleeve.dart' show PlayPill;
import 'package:desktop/ui.dart' show EpisodeRow;
import 'package:desktop/video_page.dart' show VideoSleeve;

import 'harness/harness.dart';

const _playlist = 'PLlisteddatesaaa';
const _recent = (id: 'adated00001', title: 'This week');
const _old = (id: 'adated00002', title: 'Years back');

void main() => uiTest(
  'a playlist says how long ago each video came out, and the day once its own page says',
  before: (backend) async {
    final recently = DateTime.now().toUtc().subtract(const Duration(days: 3, hours: 2));
    await const YouTube().listing(_playlist, [
      {'id': _recent.id, 'title': _recent.title, 'published_at': recently.toIso8601String(), 'lockup': true},
      {'id': _old.id, 'title': _old.title, 'published_at': '2019-03-05T12:30:00Z', 'lockup': true},
    ]);
  },
  (ui) async {
    Finder row(String title) => find.widgetWithText(EpisodeRow, title).hitTestable();
    Finder says(String title, String text) => find.descendant(of: row(title), matching: find.textContaining(text));

    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    await ui.until('its videos', () => says(_recent.title, ' ago').evaluate().isNotEmpty && says(_old.title, ' ago').evaluate().isNotEmpty);
    expect(says(_recent.title, '3 days ago'), findsOneWidget);
    expect(says(_old.title, ' years ago'), findsOneWidget);

    // Its own page gives the day, and the playlist says it from then on.
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/watch?v=${_old.id}')!);
    await ui.until('its page', () => find.byType(VideoSleeve).evaluate().isNotEmpty && find.byType(PlayPill).hitTestable().evaluate().isNotEmpty);
    await ui.click(find.byTooltip('Back').hitTestable().first);
    await ui.until('its day', () => says(_old.title, 'Mar 5, 2019').evaluate().isNotEmpty);
    expect(says(_old.title, ' ago'), findsNothing);
    expect(says(_recent.title, '3 days ago'), findsOneWidget, reason: 'one video’s page says nothing of another');
  },
);
