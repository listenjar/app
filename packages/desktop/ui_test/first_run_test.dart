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
  Finder inCard(String text) => find.descendant(of: find.byType(HomePage), matching: find.text(text));
  Finder onCard(String text) => inCard(text).hitTestable();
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

    // YouTube comes first, and both are easy to tap: side by side on a
    // computer; on a phone, a small one with large text too, one under the
    // other, as wide as each other and in the card's middle.
    final (youtube, podcasts) = (onCard('Search YouTube'), onCard('Find a podcast'));
    Rect button(String label) => tester.getRect(find.ancestor(of: inCard(label), matching: find.byType(TextButton)));
    for (final (window, textScale) in [if (size == _phone) ...[(const Size(320, 700), 1.6), (const Size(360, 740), 1.0)], (size, 1.0)]) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      await ui.window(window);
      final (first, second) = (button('Search YouTube'), button('Find a podcast'));
      final reason = '$platform at ${window.width}, text $textScale';
      expect([first.height, second.height], everyElement(greaterThanOrEqualTo(44)), reason: reason);
      if (size == _phone) {
        expect(second.top, greaterThan(first.bottom), reason: reason);
        expect((second.left, second.right), (first.left, first.right), reason: reason);
        expect(first.center.dx, moreOrLessEquals(window.width / 2), reason: reason);
        expect(tester.getCenter(inCard('Search YouTube')).dx, moreOrLessEquals(window.width / 2, epsilon: 24), reason: reason);
      } else {
        expect(second.top, first.top, reason: reason);
        expect(second.left, greaterThan(first.right), reason: reason);
      }
    }
    tester.platformDispatcher.clearTextScaleFactorTestValue();

    await ui.click(youtube);
    await ui.until('Search on YouTube', () => field('Videos, channels, playlists, or a YouTube link').evaluate().isNotEmpty);
    await home();
    await ui.click(podcasts);
    await ui.until('Search on podcasts', () => field('Shows, episodes, or an RSS link').evaluate().isNotEmpty);
  }
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
});
