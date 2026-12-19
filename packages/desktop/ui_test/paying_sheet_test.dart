// From listenjar.com/pricing, signed out, a listener taps Try 7 days free and
// signs in to an account on RSS 10 GB: the plans sheet says that's their
// plan, Local YouTube is in it and can't be picked, no free week starts, and
// only RSS 100 GB is a move. Their own plan's button manages it.
import 'dart:async';

import 'package:desktop/shared_links.dart' show openLink;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'paying-sheet@example.com';
const _password = 'correct horse';

void main() => uiTest(
  'signed in from the pricing page, an RSS listener is told their plan, with nothing smaller to move to',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10 * 1000 * 1000 * 1000),
  (ui) async {
    final account = ui.services.account;
    Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();

    // Signed out, the pricing page offers the week, which signs in first. Its
    // sheet stays open, and so does what opened it.
    unawaited(openLink(ui.tester.element(find.byType(Navigator).first), Uri.parse('https://listenjar.com/pricing')));
    final tryFree = button('Try 7 days free');
    await ui.until('the free week offered', () => tryFree.evaluate().isNotEmpty);
    await ui.click(tryFree);
    final field = find.byType(TextField).hitTestable();
    await ui.until('the sign-in form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(button('Sign in'));

    // Their plan, said and marked; Local YouTube in it.
    final yours = find.text('You’re on RSS 10 GB.').hitTestable();
    await ui.until('their plan said', () => yours.evaluate().isNotEmpty);
    expect(find.text('Your plan'), findsOneWidget);
    expect(find.text('Included in your plan'), findsOneWidget);
    expect(button('Manage plan'), findsOneWidget);
    expect(find.textContaining('7 days free'), findsNothing);
    expect(find.textContaining('Move to'), findsNothing);
    expect(account.user?.trial, isNull, reason: 'no free week for a plan that has it all');
    expect(account.user?.storageLimitBytes, 10 * 1000 * 1000 * 1000);

    // Local YouTube can't be picked; RSS 100 GB is a move up.
    await ui.click(find.text('Local YouTube').hitTestable());
    expect(button('Manage plan'), findsOneWidget);
    expect(find.textContaining('Move to'), findsNothing);
    await ui.click(find.text('RSS 100 GB').hitTestable());
    await ui.until('the move up', () => button('Move to RSS 100 GB').evaluate().isNotEmpty);
  },
);
