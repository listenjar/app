// Listen Now for a new listener leads with YouTube, and podcasts stay in
// sight. A phone's says it plays with the screen off, which only a phone's or
// a tablet's app does for certain: a computer's says something true there.
import 'package:desktop/home_page.dart' show HomePage;
import 'package:desktop/shell.dart' show Section;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _phone = Size(390, 844);
const _computer = Size(1200, 800);

void main() => uiTest('a new listener is led to YouTube first, then to podcasts, in words true on their device', (ui) async {
  final tester = ui.tester;
  Finder onCard(String text) => find.descendant(of: find.byType(HomePage), matching: find.text(text)).hitTestable();
  Finder field(String hint) => find.widgetWithText(TextField, hint).hitTestable();

  for (final (platform, size, title) in [
    (TargetPlatform.iOS, _phone, 'Play any YouTube video with your screen off'),
    (TargetPlatform.android, _phone, 'Play any YouTube video with your screen off'),
    (TargetPlatform.macOS, _computer, 'Play YouTube like a podcast'),
    (TargetPlatform.windows, _computer, 'Play YouTube like a podcast'),
  ]) {
    debugDefaultTargetPlatformOverride = platform;
    await tester.binding.reassembleApplication();
    await ui.window(size);
    Future<void> home() => size == _phone
      ? ui.click(find.descendant(of: find.byType(NavigationBar), matching: find.text(Section.home.label)))
      : ui.sidebar(Section.home.label);

    await home();
    await ui.until('the card on $platform', () => onCard(title).evaluate().isNotEmpty);
    expect(find.textContaining('screen off'), size == _phone ? findsOneWidget : findsNothing, reason: '$platform');
    expect(onCard('Your podcasts play here too. It’s free, with no account.'), findsOneWidget);

    // YouTube comes first, and both are easy to tap.
    final (youtube, podcasts) = (onCard('Search YouTube'), onCard('Find a podcast'));
    final (first, second) = (tester.getTopLeft(youtube), tester.getTopLeft(podcasts));
    expect(first.dy < second.dy || (first.dy == second.dy && first.dx < second.dx), isTrue, reason: '$platform');
    for (final label in ['Search YouTube', 'Find a podcast']) {
      expect(tester.getSize(find.ancestor(of: onCard(label), matching: find.byType(TextButton))).height, greaterThanOrEqualTo(44));
    }

    await ui.click(youtube);
    await ui.until('Search on YouTube', () => field('Videos, channels, playlists, or a YouTube link').evaluate().isNotEmpty);
    await home();
    await ui.click(podcasts);
    await ui.until('Search on podcasts', () => field('Shows, episodes, or an RSS link').evaluate().isNotEmpty);
  }
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
});
