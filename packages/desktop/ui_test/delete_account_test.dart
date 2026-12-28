// Deleting the account: nothing after its button stops or undoes it, so the
// button waits for the listener's email, typed letter for letter, and then
// the account is gone and this device signed out.
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/sign_in.dart';

void main() => uiTest(
  'Deleting the account waits for its email, typed exactly',
  before: (backend) => backend.account(email: 'gone@example.com', password: 'correct horse'),
  (ui) async {
    bool said(String text) => find.textContaining(text).evaluate().isNotEmpty;
    final deleteButton = find.widgetWithText(TextButton, 'Delete account');
    bool canDelete() => ui.tester.widget<TextButton>(deleteButton).onPressed != null;

    await ui.signIn('gone@example.com', 'correct horse');

    // The ways in load last and push the page's end down: click once they're there.
    await ui.until('the account', () => said('Change password'));
    await ui.click(find.text('Delete account…'));
    await ui.until('the question', () => said('Delete your Listenjar account?'));
    expect(canDelete(), isFalse);

    final email = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    for (final wrong in ['gone@example.co', 'Gone@example.com', 'gone@example.com.']) {
      await ui.tester.enterText(email, wrong);
      await ui.tester.pump();
      expect(canDelete(), isFalse, reason: wrong);
    }
    // Enter on a wrong email deletes nothing either.
    await ui.tester.testTextInput.receiveAction(TextInputAction.done);
    await ui.tester.pump();
    expect(said('Delete your Listenjar account?'), isTrue);

    await ui.tester.enterText(email, ' gone@example.com ');
    await ui.tester.pump();
    expect(canDelete(), isTrue);

    await ui.click(deleteButton);
    await ui.until('the account gone', () => said('Your Listenjar account is deleted.'));
    // Nobody is welcomed back to an account that's gone.
    await ui.until('signed out', () => said('Create your account'));
    expect(said('Last used'), isFalse);
    await ui.until('the question closed', () => !said('Delete your Listenjar account?'));
  },
);
