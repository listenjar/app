// YouTube wants a signed-in account before it shows a video, whoever asks. The
// app says so with a button; the listener signs in on Google's own page, and
// the video plays by itself, once the ads before it would be over. The cookies
// YouTube and Google replace are kept, and Settings signs out again.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/youtube_account.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart' show WebViewPlatform;

import 'harness/harness.dart';
import 'harness/silent_player.dart';
import 'harness/web_page.dart';

const _home = 'https://music.youtube.com/';

// As Google's are: with an `=` in the value.
const _sapisid = 'signin/fixture==';
const _replaced = 'signin/replaced==';
const _session = {'expected': _sapisid, 'rotate': _replaced, 'tv': true, 'ads_ms': 1500};

void main() => uiTest(
  'a video YouTube shows only to people signed in plays once the listener signs in from the button beside it',
  before: (backend) async {
    WebViewPlatform.instance = WebPage();
    await const YouTube().listing('PLsignedinaaaaaaa', [
      {'id': 'signedin001', 'title': 'For people signed in', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'cookie_session': _session},
      {'id': 'signedin002', 'title': 'Another of theirs', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'cookie_session': _session},
      {'id': 'signedin003', 'title': 'One more of theirs', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'cookie_session': _session},
    ]);
    // YouTube doesn't take the first sign-in.
    await const YouTube().account(_sapisid, signedOut: true);
  },
  (ui) async {
    final page = WebViewPlatform.instance! as WebPage;
    final player = ui.services.player;
    final account = ui.services.youtube.account;
    YouTubeSignedIn signedIn() => account.state.value as YouTubeSignedIn;

    Future<void> play(String id, String title) {
      final show = ui.services.library.addYouTubeVideo(
        videoId: id,
        title: title,
        channel: 'Test',
        artworkUrl: null,
        duration: null,
        description: '',
        publishedAt: null,
      );
      final episode = ui.services.library.episodes(show.id).single;
      ui.services.library.setWatch(episode.podcastId, false);
      return player.playEpisode(episode);
    }

    final toSignIn = find.widgetWithText(TextButton, 'Sign in to YouTube').hitTestable();

    await play('signedin001', 'For people signed in');
    await ui.until('the button', () => toSignIn.evaluate().isNotEmpty);
    expect(player.problem, 'YouTube asks you to sign in to confirm you’re not a bot.');

    // Whose page it is, and a way out that changes nothing.
    await ui.click(toSignIn);
    await ui.until('Google’s page', () => find.text('accounts.google.com').evaluate().isNotEmpty);
    await ui.click(find.byTooltip('Close'));
    expect(account.state.value, isA<YouTubeSignedOut>());
    expect(player.problem, isNotNull);

    await ui.click(toSignIn);
    await ui.until('Google’s page again', () => find.text('accounts.google.com').evaluate().isNotEmpty);
    // On YouTube with nobody signed in yet, the page stays.
    page.goes(_home, cookies: {'PREF': 'f6=4'});
    await ui.until('its host', () => find.text('music.youtube.com').evaluate().isNotEmpty);

    page.goes(_home, cookies: {'SAPISID': _sapisid, '__Secure-1PSIDTS': 'first'});
    final again = find.widgetWithText(TextButton, 'Try again').hitTestable();
    await ui.until('YouTube to refuse them', () => again.evaluate().isNotEmpty);
    expect(find.text('YouTube didn’t sign you in. Try again.'), findsOneWidget);

    await const YouTube().account(_sapisid, signedOut: false);
    await ui.click(again);
    await ui.until('Google’s page once more', () => find.text('accounts.google.com').evaluate().isNotEmpty);
    page.goes(_home, cookies: {'SAPISID': _sapisid, '__Secure-1PSIDTS': 'first'});

    await ui.until('it to play', () => player.playing && player.prepared);
    expect(player.problem, isNull);
    expect(SilentSound.loaded, isNotEmpty);
    expect(find.text('accounts.google.com'), findsNothing);
    // Nobody finds the account in the web view.
    expect(page.cookies, isEmpty);
    // YouTube answered with a new cookie, which the next request goes with.
    expect(signedIn().cookie, contains('SAPISID=$_replaced'));

    // Google hands out fresh ones when those are old.
    await account.refresh(signedIn().copyWith(rotated: DateTime(2020)));
    await play('signedin002', 'Another of theirs');
    await ui.until('the next one to play', () => player.current?.title == 'Another of theirs' && player.playing && player.prepared);
    expect(signedIn().cookie, contains('__Secure-1PSIDTS=rotated'));
    expect(DateTime.now().difference(signedIn().rotated), lessThan(const Duration(minutes: 1)));

    await ui.settings(SettingsPane.youtube);
    await ui.until('the account in Settings', () => find.text('Signed in to YouTube').evaluate().isNotEmpty);
    await ui.click(find.widgetWithText(TextButton, 'Sign out'));
    await ui.until('signed out', () => find.text('Sign in if YouTube asks').evaluate().isNotEmpty);
    expect(await YouTubeAccount().read(), isA<YouTubeSignedOut>());

    // Signing in from Settings, the player asks for it no more.
    await play('signedin003', 'One more of theirs');
    await ui.until('it to be refused again', () => player.problem != null && toSignIn.evaluate().isNotEmpty);
    await ui.click(find.widgetWithText(TextButton, 'Sign in').hitTestable());
    await ui.until('Google’s page from Settings', () => find.text('accounts.google.com').evaluate().isNotEmpty);
    page.goes(_home, cookies: {'SAPISID': _sapisid, '__Secure-1PSIDTS': 'first'});
    await ui.until('the account in Settings again', () => find.text('Signed in to YouTube').evaluate().isNotEmpty);
    expect(player.problem, isNull);
    expect(toSignIn, findsNothing);
    await player.play();
    await ui.until('it to play once asked', () => player.playing && player.prepared);
  },
);
