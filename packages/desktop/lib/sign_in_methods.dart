// Settings' sign-in methods, a page over the account's, for whoever is
// signed in: their passkeys, the Apple Accounts and Google accounts that sign
// them in and their password, each added and removed here (signin.dart).
// Removing an Apple Account tells Apple too, so it no longer lists Listenjar.
// A password is set or changed by an emailed link, so a stolen session can't
// swap it. An account keeps at least one way in: the API refuses to remove
// the last, and the panel says so.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'backend/api.dart';
import 'cloud.dart' show failure;
import 'keys.dart';
import 'marks.dart';
import 'os.dart';
import 'shell.dart' show PageBody, leavePage;
import 'sign_in_form.dart' show closeGooglePage, openGooglePage, tooManyEmails;
import 'signin.dart';
import 'theme.dart' as brand;
import 'ui.dart' show Services, rowsPanel, spokenDate;

/// What the panel last did, or couldn't.
typedef _Said = ({bool ok, String text});

const _lastOne = 'Keep at least one way to sign in. Add another before removing this one.';

/// Below this the actions of a way in go under its words.
const _narrow = 520.0;

/// The page. Once nobody is signed in it leaves for the account's, which is
/// the ways in then.
final class SignInMethodsPage extends StatefulWidget {
  const SignInMethodsPage({super.key});

  @override
  State<SignInMethodsPage> createState() => _SignInMethodsPageState();
}

final class _SignInMethodsPageState extends State<SignInMethodsPage> {
  Account? _account;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final account = Services.of(context).account;
    if (account == _account) return;
    _account?.removeListener(_changed);
    _account = account..addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    _account?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    // After the frame: this page may be opening in it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_account!.restoring && _account!.user == null) leavePage(context);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Services.of(context).account,
    builder: (context, _) => PageBody(title: 'Sign-in methods', back: 'Account', maxWidth: 720, children: [
      const SizedBox(height: 12),
      if (Services.of(context).account.user case final user?) _SignInMethods(key: ValueKey(user.id)),
    ]),
  );
}

/// The panel. One per signed-in listener: key it by them.
final class _SignInMethods extends StatefulWidget {
  const _SignInMethods({super.key});

  @override
  State<_SignInMethods> createState() => _SignInMethodsState();
}

final class _SignInMethodsState extends State<_SignInMethods> {
  final _life = CancellationToken();
  late final Account _account = Services.of(context).account;

  /// Null until the API says, and [_loadFailed] when it couldn't.
  SignInMethods? _methods;
  bool _loadFailed = false;

  /// Whether this device can make a passkey, once it says.
  bool _passkeys = false;

  /// What is under way: `passkey:add`, `apple:<sub>`, `google:<sub>`, `password:link`…
  String? _busy;

  /// Cancels [_busy] while it waits for the browser.
  CancellationToken? _waiting;

  /// The row asking "Remove?" now.
  String? _confirming;
  _Said? _said;

  @override
  void initState() {
    super.initState();
    unawaited(passkeysAvailable().then((available) {
      if (available && mounted) setState(() => _passkeys = true);
    }));
    _account.addListener(_backFromGoogle);
    unawaited(_load());
    _backFromGoogle();
  }

  @override
  void dispose() {
    _account.removeListener(_backFromGoogle);
    _life.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final methods = await _account.api.getSignInMethods().asCancellable(_life.merge(TimeoutCancellationToken(callTimeout)));
      if (mounted) {
        setState(() {
          _methods = methods;
          _loadFailed = false;
        });
      }
    } on CancelledException {
      if (mounted) setState(() => _loadFailed = _methods == null);
    } on ApiStatusException catch (e) {
      // Signed out elsewhere: the account says so.
      if (e.statusCode == 401) return unawaited(_account.refresh(force: true));
      if (mounted) setState(() => _loadFailed = _methods == null);
    } catch (_) {
      if (mounted) setState(() => _loadFailed = _methods == null);
    }
  }

  /// In a browser, connecting Google or Apple left the page and came back
  /// (account.dart): says how that went, once.
  void _backFromGoogle() {
    final (back, connected, what) = switch ((_account.googleConnected, _account.appleConnected)) {
      (final google?, _) => (google, _googleConnected, 'Google wasn’t connected'),
      (_, final apple?) => (apple, _appleConnected, 'Apple wasn’t connected'),
      _ => (null, '', ''),
    };
    if (back == null) return;
    _account
      ..googleConnected = null
      ..appleConnected = null;
    final said = switch (back.error) {
      null => (ok: true, text: connected),
      final error => (ok: false, text: _explain(what, error)),
    };
    // The account tells its listeners while they build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _said = said);
      unawaited(_load());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  static const _googleConnected = 'Google is connected. It signs you in from now on.';
  static const _appleConnected = 'Apple is connected. Continue with Apple signs you in from now on.';

  /// Does [action], says [done] or what went wrong ([what] wasn't done), and
  /// reads the methods again either way.
  Future<void> _run(String key, String what, Future<void> Function(CancellationToken) action, String Function() done, {bool waits = false}) async {
    if (_busy != null) return;
    final cancel = CancellationToken();
    setState(() {
      _busy = key;
      _waiting = waits ? cancel : null;
      _confirming = null;
      _said = null;
    });
    _Said? said;
    try {
      await action(_life.merge(cancel).merge(waits ? TimeoutCancellationToken(signInTimeout) : TimeoutCancellationToken(callTimeout)));
      said = (ok: true, text: done());
    } on CancelledException catch (e) {
      // The listener's own Cancel, or the prompt's, says nothing.
      if (!cancel.isCancelled && !waits) said = (ok: false, text: _explain(what, e));
    } on ApiStatusException catch (e) {
      if (e.statusCode == 401) unawaited(_account.refresh(force: true));
      said = (ok: false, text: _explain(what, e));
    } catch (e) {
      said = (ok: false, text: _explain(what, e));
    }
    if (!mounted) return;
    setState(() {
      _busy = null;
      _waiting = null;
      _said = said;
    });
    await _load();
  }

  String _explain(String what, Object error) => switch (error) {
    LastWayIn() => _lastOne,
    PasskeyExists() => 'This device already has a passkey for your account.',
    PasskeyNotKept() || NoPasskey() => 'The passkey couldn’t be saved. Try again.',
    PasskeysUnavailable() => 'This copy of Listenjar can’t use passkeys.',
    PasskeysNotReady() => 'Passkeys aren’t ready yet. Try again in a minute.',
    GoogleTaken() =>
      'That Google account already signs in to another Listenjar account. Remove it there first, or pick another.',
    GoogleRefused() => 'Google didn’t confirm the account. Try again.',
    AccessDenied() => 'You chose Cancel on Google’s page, so nothing was connected.',
    AppleTaken() =>
      'That Apple Account already signs in to another Listenjar account. Remove it there first, or use another.',
    AppleRefused() => 'Apple didn’t confirm the account. Try again.',
    AppleDenied() => 'You chose Cancel on Apple’s page, so nothing was connected.',
    TooManyEmails(:final retryAfter) => tooManyEmails(retryAfter),
    ApiStatusException(statusCode: 401) => 'You’ve been signed out. Sign in again.',
    _ => failure(what, error, other: 'Try again.'),
  };

  void _addPasskey() => unawaited(_run(
    'passkey:add',
    'The passkey wasn’t added',
    (token) => addPasskey(_account.api, token),
    () => 'Passkey added. Next time, choose “Sign in with a passkey”.',
    waits: true,
  ));

  void _connectGoogle() => unawaited(_run(
    'google:add',
    'Google wasn’t connected',
    (token) async {
      var done = false;
      try {
        await connectGoogle(
          _account.api,
          (url) => openGooglePage(url, onCancelled: () => _waiting?.cancel()),
          token,
          install: _account.install(),
        );
        done = true;
      } finally {
        closeGooglePage(done: done);
      }
    },
    () => _googleConnected,
    waits: true,
  ));

  void _connectApple() => unawaited(_run(
    'apple:add',
    'Apple wasn’t connected',
    (token) => connectApple(
      _account.api,
      (url) async {
        if (!await launchUrl(url, mode: LaunchMode.externalApplication)) throw StateError('open the browser');
      },
      token,
      install: _account.install(),
    ),
    () => _appleConnected,
    waits: true,
  ));

  void _emailLink(SignInMethods methods) => unawaited(_run(
    'password:link',
    'The link wasn’t sent',
    (token) => emailPasswordLink(_account.api, token),
    () =>
      'Check your inbox: a link to ${methods.hasPassword ? 'change' : 'set'} your password is on its way to ${methods.email}. '
      'It works for an hour.',
  ));

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final methods = _methods;
    final passkeys = methods?.passkeys ?? const <Passkey>[];
    final google = methods?.google ?? const <GoogleAccount>[];
    final apple = methods?.apple ?? const <AppleAccount>[];
    final busy = _busy != null || methods == null;
    final text = Theme.of(context).textTheme;
    return Keys(
      bindings: [
        if (_confirming != null)
          (on: const SingleActivator(LogicalKeyboardKey.escape), run: () => setState(() => _confirming = null), typing: false),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_said case final said?) ...[
          _Message(said),
          const SizedBox(height: 12),
        ],
        if (_loadFailed)
          rowsPanel([
            _Method(
              icon: GlyphIcon(Glyphs.alert, size: 20, color: p.fgSoft),
              title: 'Couldn’t load your sign-in methods',
              detail: 'Check your connection, then try again.',
              actions: [
                TextButton(
                  style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                  onPressed: () {
                    setState(() => _loadFailed = false);
                    unawaited(_load());
                  },
                  child: const Text('Try again'),
                ),
              ],
            ),
          ])
        else
          rowsPanel([
            _Method(
              icon: KeyMark(color: p.fg),
              title: 'Passkeys',
              detail: switch ((passkeys.isEmpty, _passkeys)) {
                (_, false) when methods != null =>
                  'Sign in with Face ID, Touch ID, Windows Hello or your phone. This device can’t add one.',
                (true, _) => 'The quickest way in: Face ID, Touch ID, Windows Hello or your phone. Nothing to type or remember.',
                (false, _) => 'Sign in with Face ID, Touch ID, Windows Hello or your phone. Nothing to type or remember.',
              },
              actions: [
                if (_passkeys)
                  TextButton(
                    style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                    onPressed: busy ? null : _addPasskey,
                    child: Text(_busy == 'passkey:add' ? 'Waiting for your passkey…' : 'Add a passkey'),
                  ),
              ],
              items: [
                for (final passkey in passkeys)
                  _item(
                    'passkey:${passkey.id}',
                    title: passkey.name,
                    meta: [
                      passkey.synced ? 'Synced to your devices' : 'On this device only',
                      'added ${_when(passkey.createdAt)}',
                      if (passkey.lastUsedAt case final used?) 'last used ${_when(used)}',
                    ].join(' · '),
                    what: '“${passkey.name}” wasn’t removed',
                    remove: (token) => removePasskey(_account.api, passkey.id, token),
                    removed: 'Removed “${passkey.name}”. It no longer signs you in.',
                  ),
              ],
            ),
            _Method(
              icon: AppleMark(color: p.fg),
              title: 'Apple',
              detail: apple.isEmpty ? 'Sign in with your Apple Account, without a password.' : 'Continue with Apple signs you in.',
              actions: [
                TextButton(
                  style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                  onPressed: busy ? null : _connectApple,
                  child: Text(switch (_busy) {
                    'apple:add' => 'Waiting for Apple…',
                    _ when apple.isEmpty => 'Connect Apple',
                    _ => 'Connect another',
                  }),
                ),
                if (_busy == 'apple:add' && !kIsWeb && !Platform.isIOS) _quiet('Cancel', () => _waiting?.cancel()),
              ],
              items: [
                for (final account in apple)
                  _item(
                    'apple:${account.sub}',
                    title: account.email,
                    meta: account.email.endsWith('@privaterelay.appleid.com') ? 'Apple Account, email hidden' : 'Apple Account',
                    what: '${account.email} wasn’t removed',
                    remove: (token) => disconnectApple(_account.api, account.sub, token),
                    removed: '${account.email} no longer signs you in, and Apple no longer lists Listenjar for it.',
                  ),
              ],
            ),
            _Method(
              icon: const GoogleMark(),
              title: 'Google',
              detail: google.isEmpty ? 'Sign in with your Google account, without a password.' : 'Continue with Google signs you in.',
              actions: [
                TextButton(
                  style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                  onPressed: busy ? null : _connectGoogle,
                  child: Text(switch (_busy) {
                    'google:add' => 'Waiting for Google…',
                    _ when google.isEmpty => 'Connect Google',
                    _ => 'Connect another',
                  }),
                ),
                if (_busy == 'google:add' && !kIsWeb) _quiet('Cancel', () => _waiting?.cancel()),
              ],
              items: [
                for (final account in google)
                  _item(
                    'google:${account.sub}',
                    title: account.email,
                    meta: 'Google account',
                    what: '${account.email} wasn’t removed',
                    remove: (token) => disconnectGoogle(_account.api, account.sub, token),
                    removed: '${account.email} no longer signs you in.',
                  ),
              ],
            ),
            _Method(
              icon: GlyphIcon(Glyphs.lock, size: 20, color: p.fg),
              title: 'Password',
              detail: switch (methods?.hasPassword) {
                null => 'Sign in with your email and a password.',
                true => 'Sign in with your email and password. To change it, we email you a link.',
                false => 'No password yet. We’ll email you a link to set one.',
              },
              actions: [
                if (methods != null && _confirming != 'password')
                  TextButton(
                    style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                    onPressed: busy ? null : () => _emailLink(methods),
                    child: Text(switch (_busy) {
                      'password:link' => 'Sending…',
                      _ when methods.hasPassword => 'Change password',
                      _ => 'Set a password',
                    }),
                  ),
                if (methods?.hasPassword ?? false)
                  ..._removal(
                    'password',
                    name: 'password',
                    what: 'Your password wasn’t removed',
                    remove: (token) => removePassword(_account.api, token),
                    removed: 'Password removed. Sign in another way above.',
                  ),
              ],
            ),
          ]),
        if (methods != null) ...[
          const SizedBox(height: 10),
          Text(
            'Every way here signs in to ${methods.email}, on every device.',
            style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5),
          ),
        ],
      ]),
    );
  }

  /// A passkey or a Google account, under its way in.
  Widget _item(
    String key, {
    required String title,
    required String meta,
    required String what,
    required Future<void> Function(CancellationToken) remove,
    required String removed,
  }) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final words = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        // A long email goes on: its end says which of two it is.
        Text(title, style: text.titleMedium!.copyWith(fontSize: 15), maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 2),
        Text(meta, style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13)),
      ]),
    );
    final buttons = Row(
      mainAxisSize: MainAxisSize.min,
      children: _removal(key, name: title, what: what, remove: remove, removed: removed),
    );
    return DecoratedBox(
      decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        // Asking, it's two buttons, which go under the words on a phone. In
        // large text there's no room for one beside them either.
        child: _confirming == key || _busy == key || MediaQuery.textScalerOf(context).scale(1) > 1.3
          ? Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, children: [words, buttons])
          : Row(children: [Expanded(child: words), const SizedBox(width: 12), buttons]),
      ),
    );
  }

  /// Remove, which asks first in its own place: Remove again, or Cancel.
  /// Read aloud with the [name] of what goes.
  List<Widget> _removal(
    String key, {
    required String name,
    required String what,
    required Future<void> Function(CancellationToken) remove,
    required String removed,
  }) {
    final removing = _busy == key;
    if (_confirming != key && !removing) {
      return [
        TextButton.icon(
          style: _plain(brand.Surface.of(context)),
          onPressed: _busy != null ? null : () => setState(() => _confirming = key),
          icon: const GlyphIcon(Glyphs.trash, size: 16),
          label: Text('Remove', semanticsLabel: 'Remove $name'),
        ),
      ];
    }
    return [
      TextButton(
        style: _danger(brand.Surface.of(context)),
        onPressed: removing ? null : () => unawaited(_run(key, what, remove, () => removed)),
        child: Text(removing ? 'Removing…' : 'Remove', semanticsLabel: removing ? null : 'Yes, remove $name'),
      ),
      if (!removing) ...[
        const SizedBox(width: 4),
        _quiet('Cancel', () => setState(() => _confirming = null)),
      ],
    ];
  }

  Widget _quiet(String label, VoidCallback onPressed) => TextButton(style: _plain(brand.Surface.of(context)), onPressed: onPressed, child: Text(label));
}

/// Added today, yesterday, Tuesday, Nov 3.
String _when(String date) {
  final at = DateTime.tryParse(date);
  if (at == null) return 'some time ago';
  final said = spokenDate(at);
  return said == 'Today' || said == 'Yesterday' ? said.toLowerCase() : said;
}

/// A button with no ground until it is pointed at.
ButtonStyle _plain(brand.Palette p) => p.button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
  backgroundColor: WidgetStateProperty.fromMap({
    WidgetState.hovered | WidgetState.focused | WidgetState.pressed: p.held,
    WidgetState.any: Colors.transparent,
  }),
  foregroundColor: WidgetStateProperty.fromMap({
    WidgetState.disabled: p.fgSoft.withValues(alpha: 0.5),
    WidgetState.any: p.fgSoft,
  }),
  iconColor: WidgetStateProperty.fromMap({
    WidgetState.disabled: p.fgSoft.withValues(alpha: 0.5),
    WidgetState.any: p.fgSoft,
  }),
);

/// The second Remove, which does it.
ButtonStyle _danger(brand.Palette p) => p.button(brand.Tone.danger, brand.ButtonSize.sm).copyWith(
  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
);

/// A way to sign in: what it is, what to do about it, and what there is of it.
final class _Method extends StatelessWidget {
  const _Method({required this.icon, required this.title, required this.detail, this.actions = const [], this.items = const []});
  final Widget icon;
  final String title;
  final String detail;
  final List<Widget> actions;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final buttons = Wrap(spacing: 4, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: actions);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < _narrow;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(12)),
                child: icon,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: text.titleMedium!.copyWith(fontSize: 15)),
                  const SizedBox(height: 3),
                  Text(detail, style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5)),
                ]),
              ),
              if (!narrow && actions.isNotEmpty) ...[const SizedBox(width: 16), buttons],
            ]),
            if (narrow && actions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: buttons),
            for (final item in items) Padding(padding: EdgeInsets.only(top: 10, left: narrow ? 0 : 54), child: item),
          ]),
        );
      },
    );
  }
}

/// What the panel last did, or couldn't, said aloud too.
final class _Message extends StatelessWidget {
  const _Message(this.said);
  final _Said said;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: said.ok
            ? (p.onInk ? p.ok.withValues(alpha: 0.12) : const Color(0xFFE9F3EA))
            : p.danger.withValues(alpha: p.onInk ? 0.14 : 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (said.ok) ...[
              Padding(padding: const EdgeInsets.only(top: 1), child: GlyphIcon(Glyphs.check, size: 18, color: p.ok)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                said.text,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(
                  fontSize: 14,
                  color: said.ok ? p.ok : p.onInk ? p.danger : const Color(0xFF9E2F28),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
