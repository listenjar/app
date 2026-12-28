// Settings' Listenjar account while nobody is signed in: making an account or
// coming back, and the email form as a page over it, so that Back, Android's
// back, iOS's edge swipe and a browser's Back return to the ways in
// (sign_in_form.dart).
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'cloud.dart' show failure;
import 'plans.dart';
import 'shell.dart' show backButton, pageRoute, wideWidth;
import 'sign_in_form.dart';
import 'ui.dart' show Services;

String _describe(Object error) => failure('Couldn’t sign in', error, other: 'Try again.');

/// The ways in: for a new account on a device nobody has signed in on, for
/// someone coming back on any other, until they say.
final class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.account});
  final Account account;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

final class _SignInScreenState extends State<SignInScreen> {
  // Holds nothing to let go of, and the pages over this one keep it as they
  // leave: never disposed.
  late final _flow = SignInFlow(widget.account);

  Future<void> _email() async {
    widget.account.authError = null;
    await Navigator.of(context).push(pageRoute(SignInEmailPage(_flow)));
    if (mounted) setState(() => widget.account.authError = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.account, _flow]),
    builder: (context, _) => _Page(
      back: 'Settings',
      child: widget.account.restoring
        ? Padding(padding: const EdgeInsets.only(top: 26), child: Text('Signing in…', style: Theme.of(context).textTheme.titleMedium))
        : SignInWays(
            account: widget.account,
            describe: _describe,
            flow: _flow,
            page: true,
            onEmail: () => unawaited(_email()),
            title: _flow.isNew ? 'Create your account' : 'Welcome back',
            lede: switch (_flow.isNew) {
              false => 'Sign in the same way you signed up.',
              true when hasFreeWeek => 'Follow whole YouTube channels, free for $trialDays\u00A0days. No card needed.',
              true => 'Follow whole YouTube channels with a plan.',
            },
            more: _flow.isNew
              ? ('See\u00A0plans', () => unawaited(showPlans(context, from: PlansFrom.settings, title: 'Listenjar plans')))
              : null,
          ),
    ),
  );
}

/// The email form, over [SignInScreen]; [forgot], the one for a password
/// link, over that. Leaves by itself once someone is signed in.
final class SignInEmailPage extends StatefulWidget {
  const SignInEmailPage(this.flow, {super.key, this.forgot = false});
  final SignInFlow flow;
  final bool forgot;

  @override
  State<SignInEmailPage> createState() => _SignInEmailPageState();
}

final class _SignInEmailPageState extends State<SignInEmailPage> {
  Account? _account;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final account = Services.of(context).account;
    if (account == _account) return;
    _account?.removeListener(_signedIn);
    _account = account..addListener(_signedIn);
  }

  @override
  void dispose() {
    _account?.removeListener(_signedIn);
    super.dispose();
  }

  void _signedIn() {
    if (_account?.user == null) return;
    _account?.removeListener(_signedIn);
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    route.isCurrent ? Navigator.of(context).pop() : Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) => _Page(
    back: 'Back',
    child: EmailForm(
      account: Services.of(context).account,
      describe: _describe,
      flow: widget.flow,
      forgot: widget.forgot,
      page: true,
      onForgot: () => Navigator.of(context).push(pageRoute(SignInEmailPage(widget.flow, forgot: true))),
      onRemembered: () => unawaited(Navigator.of(context).maybePop()),
    ),
  );
}

/// One column, as wide as on a phone, in the middle of the page: [child]
/// under the way [back], filling the screen's height when it's shorter.
final class _Page extends StatelessWidget {
  const _Page({required this.back, required this.child});
  final String back;
  final Widget child;

  static const _width = 400.0;
  static const _gutter = 24.0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // The sidebar floats over the page's left, the tab bar over its end.
    final padding = MediaQuery.paddingOf(context);
    final wide = size.width >= wideWidth;
    final side = math.max(_gutter, (size.width - padding.horizontal - _width) / 2);
    return Scrollbar(
      child: CustomScrollView(
        primary: true,
        keyboardDismissBehavior: switch (defaultTargetPlatform) {
          TargetPlatform.iOS || TargetPlatform.android => ScrollViewKeyboardDismissBehavior.onDrag,
          _ => ScrollViewKeyboardDismissBehavior.manual,
        },
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                padding.left + side,
                padding.top + (wide ? 40 : 12),
                padding.right + side,
                padding.bottom + (wide ? 40 : 10),
              ),
              child: Semantics(
                container: true,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  backButton(context, back, tall: true),
                  Expanded(child: child),
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
