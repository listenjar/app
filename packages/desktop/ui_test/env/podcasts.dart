// A podcast's host for UI tests, podcast-host-mock (started by e2eenv): shows of one
// episode each unless asked for more, whose audio and video nobody fetches
// (harness/silent_player.dart, silent_picture.dart). It answers for Apple's
// directory too, which finds those shows and their episodes by what
// [searchFor] says, and nothing else; its chart is empty.

/// Every show's first episode.
const episodeTitle = 'Ten minutes of nothing';

/// The feed, at the host on [port], of a show titled [title], whose page is
/// [link], with as many [episodes], which have [video] and a [transcript]
/// too, if so. The host's search answers the same URL.
Uri feedAt(int port, String title, {String? link, bool video = false, bool transcript = false, int episodes = 1}) =>
  Uri.http('localhost:$port', '/feed.xml', {
    'title': title, 'link': ?link, if (video) 'video': 'true', if (transcript) 'transcript': 'true', if (episodes != 1) 'episodes': '$episodes',
  });

/// Every episode's transcript's lines, when its feed has one, and when each
/// starts.
const transcriptLines = [
  (at: Duration.zero, text: 'Ten minutes of nothing, and this is how it starts.'),
  (at: Duration(seconds: 5), text: 'Nothing happens for a long while after that.'),
  (at: Duration(minutes: 5), text: 'Halfway through, the quiet goes on.'),
  (at: Duration(minutes: 9, seconds: 50), text: 'And that was ten minutes of nothing.'),
];

/// Every episode's audio, at the host on [port].
Uri audioAt(int port) => Uri.http('localhost:$port', '/silence.mp3');

/// What to search Apple's directory for to find the show titled [title] and
/// its episode; [gone], an episode its feed no longer has. A show's title
/// alone finds nothing: the app looks every show up by it.
String searchFor(String title, {bool gone = false}) => '${gone ? 'once about ' : 'about '}$title';
