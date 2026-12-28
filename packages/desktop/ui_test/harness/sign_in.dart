// Signing in as a listener does: the ways in, then the email form.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness.dart';

/// A button to press, by its words.
Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();

/// The fields to type in: the form's email, then its password.
final fields = find.byType(TextField).hitTestable();

extension SigningIn on Ui {
  /// Signs in from Settings with an email and a password; the caller waits for
  /// what follows.
  Future<void> signIn(String email, String password) async {
    await settings(SettingsPane.account);
    await signInByEmail(email, password);
  }

  /// The same from wherever the ways in are: Settings' page, or the plans
  /// sheet, where a test needs a web view of its own (web_page.dart): on a
  /// device nobody has signed in on, its email form makes an account first.
  Future<void> signInByEmail(String email, String password) async {
    await emailForm();
    if (button('Create account').evaluate().isNotEmpty) {
      await click(button('Sign in'));
      await until('the form to sign in with', () => button('Create account').evaluate().isEmpty);
    }
    await typeAccount(email, password);
    await click(button('Sign in'));
  }

  /// Opens the email form from the ways in, as someone who has an account.
  Future<void> emailForm() async {
    await until('the ways in', () => button('Continue with email').evaluate().isNotEmpty);
    // "Already have an account?"
    if (button('Sign in').evaluate().isNotEmpty) {
      await click(button('Sign in'));
      await until('the ways back in', () => find.text('Welcome back').evaluate().isNotEmpty);
    }
    await click(button('Continue with email'));
    await until('the email form', () => fields.evaluate().length == 2);
  }

  /// Fills in the email form.
  Future<void> typeAccount(String email, String password) async {
    await tester.enterText(fields.first, email);
    await tester.enterText(fields.last, password);
    await tester.pump();
  }
}
