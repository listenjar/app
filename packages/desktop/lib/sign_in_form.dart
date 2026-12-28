// Signing in and signing up: the ways in ([SignInWays]), then the email form
// as a step of its own ([EmailForm]), in Settings (sign_in_screens.dart) and
// in the plans sheet (plans.dart). Google comes first, as most accounts are
// made with it, then Apple, email, and a passkey for someone coming back. On
// iPhone and iPad Apple's own sheet comes up over the app; elsewhere Apple's
// page opens in the browser, as Google's does. In a browser Google's page or
// Apple's takes the app's place, and comes back to it. The email form signs
// in, signs up and asks for a password link; both links open on
// listenjar.com, and the person comes back here to sign in with the password.
// Signing up and asking for a password link pass Cloudflare Turnstile first,
// as on listenjar.com/auth/signup and /auth/forgot-password (turnstile.dart):
// out of sight, unless Cloudflare wants the person to press something; its
// box then stands above Create account or Email me a link. Without a WebView
// it opens in the browser when the button is pressed.
// The way this device signed in last wears listenjar.com's "Last used" mark.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'config.dart';
import 'marks.dart';
import 'os.dart';
import 'shell.dart' show wideWidth;
import 'sign_in_page.dart' if (dart.library.js_interop) 'sign_in_page_web.dart';
import 'signin.dart';
import 'theme.dart' as brand;
import 'turnstile.dart' if (dart.library.js_interop) 'turnstile_web.dart';

/// What the listener has said on the way in, whichever step they're on.
final class SignInFlow extends ChangeNotifier {
  SignInFlow(this._account);
  final Account _account;
  bool? _picked;

  /// Whether they're after a new account: until they say, on a device nobody
  /// has signed in on.
  bool get isNew => _picked ?? _account.lastSignIn == null;
  set isNew(bool value) {
    _picked = value;
    notifyListeners();
  }

  /// The email typed last, for the next step to start with.
  String email = '';
}

/// What the email form is for.
enum _Mode { signIn, signUp, forgot }

/// The email an email form last sent, and what it was.
typedef _Sent = ({String email, _Mode mode});

/// The WebView's widget gave no token in time.
final class _Unchecked implements Exception {
  const _Unchecked();
}

/// The person chose Cancel while the browser's check was open.
final class _Abandoned implements Exception {
  const _Abandoned();
}

/// listenjar.com's words for a held-back email (apps/web's emailLimits.ts).
String tooManyEmails(Duration retryAfter) => 'That’s a lot of emails for now. Try again ${_after(retryAfter)}.';

/// When a wait of [wait] ends, as "in 42 seconds", "in a minute"…
String _after(Duration wait) {
  final seconds = wait.inSeconds < 1 ? 1 : wait.inSeconds;
  final minutes = (seconds / 60).ceil();
  return switch (seconds) {
    1 => 'in a second',
    < 60 => 'in $seconds seconds',
    _ when minutes == 1 => 'in a minute',
    _ when minutes < 90 => 'in $minutes minutes',
    _ => 'in ${(minutes / 60).ceil()} hours',
  };
}

/// Opens Google's page: over the app on iOS (sign_in_page.dart), where
/// [onCancelled] hears the person close it, else in the browser.
Future<void> openGooglePage(Uri url, {required void Function() onCancelled}) async {
  final opened = Platform.isIOS
    ? openSignInPage(url, onCancelled: onCancelled)
    : await launchUrl(url, mode: LaunchMode.externalApplication);
  if (!opened) throw StateError('open the browser');
}

/// Takes Google's page off the app, where it was over it. Once Google's sign-in
/// is [done], the page is on listenjar.com's last (signin.dart's
/// _signedInPage), which joins this browser's visits to the app and takes the
/// page off itself as it hands the listener back: it's given a few seconds to.
void closeGooglePage({bool done = false}) {
  if (!Platform.isIOS) return;
  done ? leaveSignInPage(const Duration(seconds: 5)) : closeSignInPage();
}

/// Says what went wrong when it isn't one of the refusals the sign-in
/// explains itself (cloud.dart's `failure`).
typedef Describe = String Function(Object error);

/// The ways in: what signing in is for, a button for each way, and what
/// making an account accepts. Draws in the tone of the surface it's on
/// ([brand.Surface]): the mode's in Settings, ink in the plans sheet.
final class SignInWays extends StatefulWidget {
  const SignInWays({
    super.key,
    required this.account,
    required this.describe,
    required this.flow,
    required this.onEmail,
    required this.title,
    required this.lede,
    this.more,
    this.page = false,
  });
  final Account account;
  final Describe describe;
  final SignInFlow flow;
  final VoidCallback onEmail;
  final String title;
  final String lede;

  /// A link at the end of [lede].
  final (String, VoidCallback)? more;

  /// On a page of its own, which fills the screen: under the app's icon, and
  /// with the way to the other of the two, making an account and coming back,
  /// at its end. The plans sheet has one title for both.
  final bool page;

  @override
  State<SignInWays> createState() => _SignInWaysState();
}

final class _SignInWaysState extends State<SignInWays> {
  /// Whether this device has passkeys to offer, once it says.
  var _passkeys = false;

  Account get _account => widget.account;

  @override
  void initState() {
    super.initState();
    unawaited(passkeysAvailable().then((available) {
      if (available && mounted) setState(() => _passkeys = true);
    }));
  }

  /// Opens Apple's page, where the app has no sheet for it: in the browser.
  Future<void> _apple() => _account.signInWithApple((url) async {
    if (!await _openBrowser(url)) throw StateError('open the browser');
  });

  Future<void> _google() async {
    try {
      await _account.signInWithGoogle((url) => openGooglePage(url, onCancelled: () => _account.signingIn?.token.cancel()));
    } finally {
      closeGooglePage(done: _account.user != null);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_account, widget.flow]),
    // Each line of its own to a screen reader, not one long one.
    builder: (context, _) => Semantics(
      explicitChildNodes: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.page) ...[
          const SizedBox(height: 26),
          Align(alignment: AlignmentDirectional.centerStart, child: logoTile(size: 60)),
          const SizedBox(height: 20),
        ],
        ...switch (_account.signingIn) {
          (method: SignInMethod.apple, :final token) when !Platform.isIOS => _waitingForBrowser(
            context,
            token,
            title: kIsWeb ? 'Signing in with Apple' : 'Finish in your browser',
            body: kIsWeb
              ? 'Apple’s page opens here, and brings you back signed in.'
              : 'Sign in on Apple’s page that opened. The app signs in when you do.',
          ),
          (method: SignInMethod.google, :final token) => _waitingForBrowser(
            context,
            token,
            title: kIsWeb ? 'Signing in with Google' : 'Finish in your browser',
            body: kIsWeb
              ? 'Google’s page opens here, and brings you back signed in.'
              : 'Pick your Google account on the page that opened. The app signs in when you do.',
          ),
          _ => _ways(context),
        },
      ]),
    ),
  );

  List<Widget> _ways(BuildContext context) {
    final p = brand.Surface.of(context);
    final signingIn = _account.signingIn?.method;
    final busy = signingIn != null;
    final last = widget.page && widget.flow.isNew ? null : _account.lastSignIn;
    return [
      _Heading(widget.title, lede: widget.lede, more: widget.more),
      const SizedBox(height: 28),
      if (_account.authError case final error?) ...[
        _Alert(_explain(error, widget.describe)),
        const SizedBox(height: 20),
      ],
      _LastUsed(
        shown: last == SignInMethod.google,
        child: TextButton.icon(
          style: _button(p, brand.Tone.ink),
          onPressed: busy ? null : () => unawaited(_google()),
          icon: const GoogleMark(),
          label: const Text('Continue with Google', textAlign: TextAlign.center),
        ),
      ),
      const SizedBox(height: 12),
      _LastUsed(
        shown: last == SignInMethod.apple,
        child: TextButton.icon(
          style: _button(p, brand.Tone.ink),
          onPressed: busy ? null : () => unawaited(_apple()),
          icon: const AppleMark(),
          label: Text(signingIn == SignInMethod.apple ? 'Waiting for Apple…' : 'Continue with Apple', textAlign: TextAlign.center),
        ),
      ),
      const SizedBox(height: 12),
      _LastUsed(
        shown: last == SignInMethod.password,
        child: TextButton.icon(
          style: _button(p, brand.Tone.quiet),
          onPressed: busy ? null : widget.onEmail,
          icon: const GlyphIcon(Glyphs.mail, size: 20),
          label: const Text('Continue with email', textAlign: TextAlign.center),
        ),
      ),
      // A passkey is added to an account there is.
      if (_passkeys && !(widget.page && widget.flow.isNew)) ...[
        const SizedBox(height: 12),
        _LastUsed(
          shown: last == SignInMethod.passkey,
          child: TextButton.icon(
            style: _button(p, brand.Tone.quiet),
            onPressed: busy ? null : () => unawaited(_account.signInWithPasskey()),
            icon: const KeyMark(),
            label: Text(signingIn == SignInMethod.passkey ? 'Waiting for your passkey…' : 'Use a passkey', textAlign: TextAlign.center),
          ),
        ),
      ],
      const SizedBox(height: 16),
      const _SmallPrint(),
      if (widget.page) ..._otherWay(context, widget.flow, page: true, busy: busy),
    ];
  }
}

/// The email form: signing up with an email and a password, or signing in
/// with them, as [flow] says; or, when [forgot], asking for the link that sets
/// a password. Draws in the tone of the surface it's on, as [SignInWays].
final class EmailForm extends StatefulWidget {
  const EmailForm({
    super.key,
    required this.account,
    required this.describe,
    required this.flow,
    this.forgot = false,
    this.page = false,
    this.onForgot,
    this.onRemembered,
  });
  final Account account;
  final Describe describe;
  final SignInFlow flow;
  final bool forgot;

  /// On a page of its own, as [SignInWays.page].
  final bool page;

  /// Opens the step that asks for a password link; done once the listener is
  /// back from it.
  final Future<void> Function()? onForgot;

  /// The link is on its way: back to signing in.
  final VoidCallback? onRemembered;

  @override
  State<EmailForm> createState() => _EmailFormState();
}

final class _EmailFormState extends State<EmailForm> {
  late final _email = TextEditingController(text: widget.flow.email);
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  var _showPassword = false;
  var _sending = false;
  _Sent? _sent;

  /// What the last email request couldn't do, said here rather than as the
  /// account's error.
  String? _problem;

  /// Turnstile's page in a WebView, while the form emails a link (signs up
  /// or asks for a password link) on a platform that has one.
  TurnstileCheck? _check;
  final _checkBox = GlobalKey();

  /// Cancels Turnstile in the browser, while its page is open.
  CancellationToken? _browserCheck;

  Account get _account => widget.account;
  brand.Palette get _p => brand.Surface.of(context);
  _Mode get _mode => widget.forgot ? _Mode.forgot : widget.flow.isNew ? _Mode.signUp : _Mode.signIn;
  bool get _busy => _sending || _account.signingIn != null;

  @override
  void initState() {
    super.initState();
    _email.addListener(() => widget.flow.email = _email.text);
    widget.flow.addListener(_switched);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Drawn on the other ground: Cloudflare's box is on it too.
    if (_check?.onInk != _p.onInk) _dropCheck();
    if (_mode != _Mode.signIn) _readyCheck();
  }

  @override
  void dispose() {
    widget.flow.removeListener(_switched);
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _dropCheck();
    _browserCheck?.cancel();
    super.dispose();
  }

  /// Between signing up and signing in: what's typed stays.
  void _switched() => setState(() {
    _sent = null;
    _problem = null;
    _account.authError = null;
    _mode == _Mode.signIn ? _dropCheck() : _readyCheck();
    (_email.text.isEmpty ? _emailFocus : _passwordFocus).requestFocus();
  });

  TurnstileCheck? _readyCheck() =>
    turnstileEmbeds ? _check ??= (TurnstileCheck(onInk: _p.onInk)..addListener(_checkChanged)) : null;

  void _dropCheck() {
    _check?.dispose();
    _check = null;
  }

  /// Cloudflare wants the person while the form waits for its word: the button
  /// says so, and the box comes into sight.
  void _checkChanged() {
    if (!mounted || !_sending) return;
    setState(() {});
    if (_check?.needed == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_checkBox.currentContext case final box? when box.mounted) unawaited(_show(box));
    });
  }

  /// A Turnstile token: the WebView's, or the browser's page's.
  Future<String> _turnstileToken() async {
    if (_check case final check?) {
      _checkChanged();
      return await check.token() ?? (throw const _Unchecked());
    }
    final cancel = CancellationToken();
    setState(() => _browserCheck = cancel);
    try {
      return await turnstileInBrowser((url) async {
        if (!await _openBrowser(url)) throw StateError('open the browser');
      }, cancel);
    } on CancelledException {
      if (cancel.isCancelled) throw const _Abandoned();
      rethrow;
    } finally {
      if (mounted) setState(() => _browserCheck = null);
    }
  }

  /// What to say when the check gave no token: the box is there to finish, or
  /// nothing came of a page out of sight, which loads again.
  String _unchecked() {
    if (_check?.needed != null) return 'Finish Cloudflare’s check below, then try again.';
    _check?.retry();
    return 'Cloudflare couldn’t check that you’re a person. Check your connection, then try again.';
  }

  Future<void> _submit() async {
    if (_busy) return;
    final email = _email.text.trim();
    final password = _password.text;
    switch (_mode) {
      case _Mode.signIn:
        if (email.isEmpty) return _emailFocus.requestFocus();
        if (password.isEmpty) return _passwordFocus.requestFocus();
        setState(() => _problem = null);
        TextInput.finishAutofillContext();
        await _account.signInWithPassword(email, password);
        // Too many wrong passwords lately: once more, with Cloudflare's word
        // that a person is trying.
        if (_account.authError is HumanCheckNeeded && mounted) {
          String? problem;
          final check = _readyCheck();
          setState(() => _sending = true);
          try {
            final turnstile = await _turnstileToken();
            await _account.signInWithPassword(email, password, turnstileToken: turnstile);
            check?.spend();
          } on _Unchecked {
            if (mounted) problem = _unchecked();
          } on _Abandoned {
            // The listener closed the check.
          }
          if (mounted) {
            setState(() {
              _sending = false;
              _problem = problem;
            });
          }
        }
      case _Mode.signUp:
        if (email.isEmpty) return _emailFocus.requestFocus();
        if (password.characters.length < 8) {
          setState(() => _problem = 'Use at least 8 characters for your password.');
          return _passwordFocus.requestFocus();
        }
        await _send(
          email,
          (turnstile) => _account.signUp(email, password, turnstile),
          refused: 'Check the email address, and use a password of 8 to 256 characters.',
        );
      case _Mode.forgot:
        if (email.isEmpty) return _emailFocus.requestFocus();
        await _send(
          email,
          (turnstile) => _account.requestPasswordLink(email, turnstile),
          refused: 'Check the email address.',
        );
    }
  }

  /// Asks for a link with a fresh Turnstile token.
  Future<void> _send(String email, Future<bool> Function(String turnstile) request, {required String refused}) async {
    setState(() {
      _sending = true;
      _problem = null;
    });
    String? problem;
    var sent = false;
    try {
      final turnstile = await _turnstileToken();
      try {
        sent = await request(turnstile);
      } finally {
        // Each token works once, whatever the answer.
        _check?.spend();
      }
      if (!sent) problem = refused;
    } catch (e) {
      problem = switch (e) {
        _Abandoned() => null,
        _Unchecked() => mounted ? _unchecked() : null,
        HumanCheckRefused() => 'Cloudflare couldn’t confirm you’re a person. Try again.',
        TooManyEmails(:final retryAfter) => tooManyEmails(retryAfter),
        _ => widget.describe(e),
      };
    }
    if (!mounted) return;
    setState(() {
      _sending = false;
      _problem = problem;
      if (sent) {
        if (_mode == _Mode.signUp) TextInput.finishAutofillContext();
        _sent = (email: email, mode: _mode);
      }
    });
  }

  Future<void> _forgot() async {
    _password.clear();
    setState(() {
      _problem = null;
      _account.authError = null;
    });
    await widget.onForgot?.call();
    if (!mounted) return;
    _email.text = widget.flow.email;
    (_email.text.isEmpty ? _emailFocus : _passwordFocus).requestFocus();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _account,
    // Each line of its own to a screen reader, not one long one.
    builder: (context, _) => Semantics(
      explicitChildNodes: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(height: widget.page ? 22 : 0),
        ...switch ((_browserCheck, _sent)) {
          (final check?, _) => _waitingForBrowser(
            context,
            check,
            title: 'Confirm you’re a person',
            body: 'Cloudflare checks your browser on the page that opened. The app goes on when it’s done.',
          ),
          (_, final sent?) => _sentView(sent),
          _ => _form(),
        },
      ]),
    ),
  );

  /// A sign-up or password link went out.
  List<Widget> _sentView(_Sent sent) {
    final text = Theme.of(context).textTheme;
    final lede = _ledeStyle(context);
    final (before, after, small) = switch (sent.mode) {
      _Mode.signUp => (
        'We sent a link to',
        'Open it to make your account, then sign in here with your password.',
        'If this address already has an account, the email says so and lets you set a password.',
      ),
      _ => (
        'If there’s an account for',
        'a link to set its password is on its way. Set it on listenjar.com, then sign in here with it.',
        'The link works for an hour.',
      ),
    };
    return [
      const _Heading('Check your email'),
      const SizedBox(height: 10),
      Text.rich(TextSpan(style: lede, children: [
        // A line of its own, so a long one doesn't break in its middle.
        TextSpan(text: '$before\n'),
        TextSpan(text: sent.email, style: TextStyle(color: _p.fg, fontWeight: FontWeight.w600)),
        TextSpan(text: '\n$after'),
      ])),
      const SizedBox(height: 28),
      brand.accentShadow(
        enabled: true,
        child: TextButton(
          style: _button(_p, brand.Tone.accent),
          onPressed: sent.mode == _Mode.forgot ? widget.onRemembered : () => widget.flow.isNew = false,
          child: const Text('Back to sign in'),
        ),
      ),
      const SizedBox(height: 16),
      Text(small, style: text.bodySmall!.copyWith(color: _p.fgSoft)),
      if (widget.page) const SizedBox(height: 24),
    ];
  }

  List<Widget> _form() {
    final text = Theme.of(context).textTheme;
    final soft = text.bodySmall!.copyWith(color: _p.fgSoft);
    final mode = _mode;
    final fieldsBusy = _account.signingIn?.method == SignInMethod.password || _sending;
    final wrong = _account.authError is WrongPassword;
    final problem = _problem ?? switch (_account.authError) {
      null => null,
      // Being asked for, just now.
      HumanCheckNeeded() when _sending => null,
      final error => _explain(error, widget.describe),
    };
    return [
      _Heading(
        switch (mode) {
          _Mode.signUp => 'Sign up with your email',
          _Mode.signIn => 'Sign in with your email',
          _Mode.forgot => 'Set a new password',
        },
        lede: mode == _Mode.forgot
          ? 'We’ll email you a link that sets it, or sets a first one if you’ve signed in only with Apple, Google or a passkey.'
          : null,
      ),
      const SizedBox(height: 26),
      if (problem != null) ...[
        _Alert(problem),
        const SizedBox(height: 20),
      ],
      AutofillGroup(
        // What was sent has been offered to be kept (_submit).
        onDisposeAction: AutofillContextAction.cancel,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _field(
            text,
            label: 'Email',
            controller: _email,
            focus: _emailFocus,
            autofocus: mode == _Mode.forgot || _email.text.isEmpty,
            enabled: !fieldsBusy,
            invalid: wrong,
            keyboard: TextInputType.emailAddress,
            hints: const [AutofillHints.email, AutofillHints.username],
            action: mode == _Mode.forgot ? TextInputAction.done : TextInputAction.next,
            onSubmitted: () => mode == _Mode.forgot ? unawaited(_submit()) : _passwordFocus.requestFocus(),
          ),
          if (mode != _Mode.forgot) ...[
            const SizedBox(height: 18),
            _field(
              text,
              label: 'Password',
              controller: _password,
              focus: _passwordFocus,
              autofocus: _email.text.isNotEmpty,
              enabled: !fieldsBusy,
              invalid: wrong,
              obscure: !_showPassword,
              hints: [mode == _Mode.signUp ? AutofillHints.newPassword : AutofillHints.password],
              action: TextInputAction.done,
              onSubmitted: () => unawaited(_submit()),
              suffix: IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                onPressed: () => setState(() => _showPassword = !_showPassword),
                icon: GlyphIcon(_showPassword ? Glyphs.eyeOff : Glyphs.eye, size: 20, color: _p.fgSoft),
              ),
            ),
          ],
        ]),
      ),
      switch (mode) {
        _Mode.signUp => Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 6),
          child: Text('At least 8 characters', style: soft),
        ),
        _Mode.signIn => Align(
          alignment: AlignmentDirectional.centerStart,
          child: _Link('Forgot password?', onPressed: _busy ? null : () => unawaited(_forgot())),
        ),
        _Mode.forgot => const SizedBox(height: 6),
      },
      if (_check case final check?) TurnstileView(check, key: _checkBox),
      SizedBox(height: mode == _Mode.signIn ? 10 : 20),
      brand.accentShadow(
        enabled: !_busy,
        child: TextButton(
          style: _button(_p, brand.Tone.accent),
          onPressed: _busy ? null : () => unawaited(_submit()),
          child: Text(_sending && _check?.needed != null ? 'Waiting for Cloudflare’s check…' : switch ((mode, fieldsBusy)) {
            (_Mode.signIn, true) => 'Signing in…',
            (_Mode.signIn, false) => 'Sign in',
            (_Mode.signUp, true) => 'Sending the link…',
            (_Mode.signUp, false) => 'Create account',
            (_Mode.forgot, true) => 'Sending the link…',
            (_Mode.forgot, false) => 'Email me a link',
          }, textAlign: TextAlign.center),
        ),
      ),
      if (mode == _Mode.signUp) ...[
        const SizedBox(height: 16),
        Text('We’ll email you a link to confirm your address.', style: soft),
      ],
      if (mode == _Mode.forgot)
        const SizedBox(height: 24)
      else
        ..._otherWay(context, widget.flow, page: widget.page, busy: _busy),
    ];
  }

  /// A field under its [label], which is its name to a screen reader too.
  Widget _field(
    TextTheme text, {
    required String label,
    required TextEditingController controller,
    required FocusNode focus,
    required bool autofocus,
    required bool enabled,
    required bool invalid,
    required List<String> hints,
    required TextInputAction action,
    required VoidCallback onSubmitted,
    TextInputType? keyboard,
    bool obscure = false,
    Widget? suffix,
  }) {
    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: color, width: width),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ExcludeSemantics(
        child: Text(label, style: text.labelLarge!.copyWith(height: 1.3, color: _p.fg)),
      ),
      const SizedBox(height: 8),
      Semantics(
        container: true,
        label: label,
        child: TextField(
          controller: controller,
          focusNode: focus,
          autofocus: autofocus,
          enabled: enabled,
          obscureText: obscure,
          autocorrect: false,
          enableSuggestions: !obscure && keyboard == null,
          keyboardType: keyboard,
          textInputAction: action,
          autofillHints: hints,
          onSubmitted: (_) => onSubmitted(),
          style: text.bodyMedium!.copyWith(color: _p.fg),
          cursorColor: _p.link,
          keyboardAppearance: _p.onInk ? Brightness.dark : Brightness.light,
          // Over the keyboard with the button under it, on a small phone too.
          scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 130),
          decoration: InputDecoration(
            filled: true,
            fillColor: _p.panel,
            isDense: true,
            constraints: const BoxConstraints(minHeight: 50),
            contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            suffixIcon: suffix,
            enabledBorder: border(invalid ? _p.danger : _p.line),
            disabledBorder: border(_p.line),
            focusedBorder: border(invalid ? _p.danger : _p.link, 2),
          ),
        ),
      ),
    ]);
  }
}

Future<bool> _openBrowser(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);

/// Scrolls the page no more than it takes to see [context]'s widget.
Future<void> _show(BuildContext context) async {
  for (final policy in [ScrollPositionAlignmentPolicy.keepVisibleAtEnd, ScrollPositionAlignmentPolicy.keepVisibleAtStart]) {
    if (!context.mounted) return;
    await Scrollable.ensureVisible(
      context,
      alignmentPolicy: policy,
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : brand.quick,
      curve: brand.easeOutExpo,
    );
  }
}

/// A button of the sign-in's: 50 points tall, more when its text is large.
/// Quiet is white with a line on paper, as a field is.
ButtonStyle _button(brand.Palette p, brand.Tone tone) {
  final style = p.button(tone);
  final sized = style.copyWith(
    minimumSize: const WidgetStatePropertyAll(Size(0, 50)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20, vertical: 10)),
    textStyle: WidgetStatePropertyAll(style.textStyle!.resolve(const {})!.copyWith(fontSize: 16, height: 1.2)),
  );
  if (tone != brand.Tone.quiet) return sized;
  return sized.copyWith(
    backgroundColor: WidgetStateProperty.fromMap({
      WidgetState.disabled: style.backgroundColor!.resolve(const {WidgetState.disabled}),
      WidgetState.hovered: p.held,
      WidgetState.any: p.panel,
    }),
    shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: states.contains(WidgetState.focused) ? brand.focusSide : BorderSide(color: p.line),
    )),
  );
}

/// Google's page, Apple's or Turnstile's is open in the browser.
List<Widget> _waitingForBrowser(BuildContext context, CancellationToken token, {required String title, required String body}) => [
  _Heading(title, lede: body),
  const SizedBox(height: 28),
  TextButton(
    style: _button(brand.Surface.of(context), brand.Tone.quiet),
    onPressed: token.cancel,
    child: const Text('Cancel'),
  ),
  const SizedBox(height: 24),
];

/// The end of a step: from making an account to coming back, or the other way
/// round. On a phone's page it's at the page's foot, over the tab bar.
List<Widget> _otherWay(BuildContext context, SignInFlow flow, {required bool page, required bool busy}) {
  final text = Theme.of(context).textTheme;
  return [
    const SizedBox(height: 20),
    if (page && MediaQuery.sizeOf(context).width < wideWidth) const Spacer(),
    Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
      Text(
        flow.isNew ? 'Already have an account?' : 'New to Listenjar?',
        style: text.bodySmall!.copyWith(fontSize: 15, color: brand.Surface.of(context).fgSoft),
      ),
      _Link(flow.isNew ? 'Sign in' : 'Create an account', onPressed: busy ? null : () => flow.isNew = !flow.isNew),
    ]),
  ];
}

/// listenjar.com/auth/login's words for each refusal.
String _explain(Object error, Describe describe) => switch (error) {
  WrongPassword() =>
    'That email and password don’t match. If you signed up with Apple or Google, continue with it, or reset your password.',
  TooManyPasswords() => 'Too many wrong passwords for this email. Wait 15 minutes, or reset your password.',
  HumanCheckNeeded() => 'Cloudflare hasn’t confirmed you’re a person yet. Try again in a moment.',
  TooManySignIns(:final retryAfter) =>
    'Too many sign-ins from this network didn’t work, so they’re paused. Try again ${_after(retryAfter)}.',
  GoogleRefused() => 'Google didn’t confirm your account. Try again, or pick another account.',
  AccessDenied() => 'You chose Cancel on Google’s page, so you’re not signed in.',
  AppleRefused() => 'Apple didn’t confirm your account. Try again.',
  AppleDenied() => 'You chose Cancel on Apple’s page, so you’re not signed in.',
  UnknownPasskey() =>
    'That passkey isn’t connected to a Listenjar account; it may have been removed. '
      'Sign in another way, then add a new one in Settings.',
  NoPasskey() => 'There’s no Listenjar passkey here. Sign in another way, then add one in Settings.',
  PasskeysUnavailable() => 'This copy of Listenjar can’t use passkeys. Sign in another way.',
  PasskeysNotReady() => 'Passkeys aren’t ready yet. Try again in a minute, or sign in another way.',
  _ => describe(error),
};

/// The words under a step's title.
TextStyle _ledeStyle(BuildContext context) =>
  Theme.of(context).textTheme.bodyLarge!.copyWith(height: 1.45, color: brand.Surface.of(context).fgSoft);

/// A step's title, and what it's for under it. A tap anywhere on [lede]
/// opens the link at its end ([more]): the words alone are too small to hit.
final class _Heading extends StatefulWidget {
  const _Heading(this.title, {this.lede, this.more});
  final String title;
  final String? lede;
  final (String, VoidCallback)? more;

  @override
  State<_Heading> createState() => _HeadingState();
}

final class _HeadingState extends State<_Heading> {
  late final _more = TapGestureRecognizer()..onTap = () => widget.more?.$2();

  @override
  void dispose() {
    _more.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final lede = _ledeStyle(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(
        header: true,
        child: Text(
          widget.title,
          style: text.headlineMedium!.copyWith(fontSize: 30, height: 1.12, letterSpacing: 30 * -0.03, color: p.fg),
        ),
      ),
      if (widget.lede case final words?) ...[
        const SizedBox(height: 10),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: widget.more?.$2,
          child: Text.rich(TextSpan(style: lede, text: words, children: [
            if (widget.more case (final label, _)?) ...[
              const TextSpan(text: ' '),
              TextSpan(
                text: label,
                style: TextStyle(color: p.onInk ? p.link : brand.accentHover, fontWeight: FontWeight.w600),
                recognizer: _more,
                mouseCursor: SystemMouseCursors.click,
              ),
            ],
          ])),
        ),
      ],
    ]);
  }
}

/// A link on a line of its own, 44 points tall, starting where the text does.
final class _Link extends StatelessWidget {
  const _Link(this.label, {required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: p.onInk ? p.link : brand.accentHover,
        disabledForegroundColor: p.fgFaint,
        padding: EdgeInsets.zero,
        minimumSize: const Size(44, 44),
        alignment: AlignmentDirectional.centerStart,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: Theme.of(context).textTheme.bodySmall!.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
        overlayColor: const Color(0x00000000),
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}

/// Marks the way this device signed in last on its button's top edge:
/// listenjar.com's LastUsed. Merged into the button, so it is part of its
/// name.
final class _LastUsed extends StatelessWidget {
  const _LastUsed({required this.shown, required this.child});
  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!shown) return child;
    return MergeSemantics(
      child: Stack(clipBehavior: Clip.none, fit: StackFit.passthrough, children: [
        child,
        Positioned(
          top: 0,
          right: 12,
          child: IgnorePointer(
            // Over the edge by half, and never so large that it covers the
            // button's words.
            child: FractionalTranslation(
              translation: const Offset(0, -0.5),
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: brand.accent,
                    borderRadius: BorderRadius.circular(999),
                    // A ring of the page's own colour, the plans sheet's too,
                    // cutting the tag out of the button.
                    border: Border.all(
                      color: brand.Surface.of(context).ground,
                      width: 2,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Text(
                      'Last used',
                      style: Theme.of(context).textTheme.labelSmall!.copyWith(
                        fontSize: 11,
                        height: 1,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.11,
                        color: brand.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// What went wrong, above the buttons: listenjar.com's AuthAlert. The page
/// scrolls to it, as the button pressed may be far under it.
final class _Alert extends StatefulWidget {
  const _Alert(this.message);
  final String message;

  @override
  State<_Alert> createState() => _AlertState();
}

final class _AlertState extends State<_Alert> {
  @override
  void initState() {
    super.initState();
    _seen();
  }

  @override
  void didUpdateWidget(_Alert old) {
    super.didUpdateWidget(old);
    if (old.message != widget.message) _seen();
  }

  void _seen() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) unawaited(_show(context));
  });

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: brand.Surface.of(context).danger.withValues(alpha: brand.Surface.of(context).onInk ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Text(
          widget.message,
          style: Theme.of(context).textTheme.bodySmall!.copyWith(
            color: brand.Surface.of(context).onInk ? brand.dangerOnInk : const Color(0xFF9E2F28),
          ),
        ),
      ),
    ),
  );
}

/// What making an account accepts, and the emails a new one gets, which the
/// law wants said here too: under the ways in, as each may make an account, so
/// there is no box to tick. listenjar.com/auth/signup says the same. The
/// backend stores the Terms' version with the new account.
final class _SmallPrint extends StatefulWidget {
  const _SmallPrint();

  @override
  State<_SmallPrint> createState() => _SmallPrintState();
}

final class _SmallPrintState extends State<_SmallPrint> {
  late final _terms = TapGestureRecognizer()..onTap = () => _open('/terms');
  late final _privacy = TapGestureRecognizer()..onTap = () => _open('/privacy');

  void _open(String path) => unawaited(_openBrowser(currentConfig().web.resolve(path)));

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(fontSize: 13, height: 1.5, color: p.fgSoft);
    final link = TextStyle(
      color: p.fg,
      decoration: TextDecoration.underline,
      decorationColor: p.fg.withValues(alpha: 0.5),
    );
    return Text.rich(TextSpan(style: style, children: [
      const TextSpan(text: 'By continuing, you agree to Listenjar’s '),
      TextSpan(text: 'Terms of Service', style: link, recognizer: _terms, mouseCursor: SystemMouseCursors.click),
      const TextSpan(text: ' and '),
      TextSpan(text: 'Privacy Policy', style: link, recognizer: _privacy, mouseCursor: SystemMouseCursors.click),
      const TextSpan(text: '. We’ll send you an email or two about Listenjar. You can unsubscribe any time.'),
    ]));
  }
}
