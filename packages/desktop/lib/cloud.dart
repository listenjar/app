// Listenjar RSS inside the one player: the signed-in listener's Listenjar
// feeds (account.dart) and how each syncs from this device (feeds.dart,
// sync.dart) through the Listenjar API (public.yaml) and its oasmith client
// in lib/backend (`moon run app:codegen`). In code a show with an RSS feed is
// "in the Cloud", the listener's hosted storage. There is no RSS section and
// no RSS page: a show has an RSS feed or not, and is the same show either
// way, in the Library (library_page.dart) and on its show page
// (show_page.dart), whose RSS pill opens its RSS feed sheet (rss_sheet.dart),
// and which says how its uploads go (hosted_feed.dart). Library makes
// podcasts of the listener's own; Search (search_page.dart) adds YouTube
// links and videos to them; Settings holds the account (AccountPanel).
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'backend/api.dart';
import 'library.dart' show PodcastKind;
import 'marks.dart';
import 'net.dart';
import 'net_image.dart';
import 'plans.dart';
import 'podcast_apps.dart';
import 'shared_links.dart' show newOwnPodcast;
import 'sign_in_form.dart';
import 'sync.dart';
import 'theme.dart' as brand;
import 'ui.dart' show Navigation, Services, rowsPanel, syncStamps, tell;
import 'human_check.dart';
import 'youtube.dart' show RateLimited, SignInRequired, browserYouTubeNote, wantsApp, wantsYouTube, youTubeSignInNote, youTubeSignInShort;

/// Makes a podcast of the listener's own, named by them, and opens it to
/// fill from Search. Asks them to sign in or pick a plan first if they need
/// to.
Future<void> createPodcast(BuildContext context) async {
  final navigation = Navigation.of(context);
  if (await newOwnPodcast(context) case final show?) navigation.openShow(show.id);
}

/// Asks [title] with [body], and whether to [act] or [stay]; true when
/// they're sure.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String act,
  String stay = 'Keep it',
}) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) {
      final p = brand.Surface.of(context);
      final text = Theme.of(context).textTheme;
      return AlertDialog(
        backgroundColor: p.sheet,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        title: Text(title, style: text.titleLarge),
        // As wide as a few lines read well, not as the window.
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(body, style: text.bodyMedium!.copyWith(color: p.fgSoft)),
        ),
        actions: [
          TextButton(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: () => Navigator.pop(context, false),
            child: Text(stay),
          ),
          TextButton(
            style: p.button(brand.Tone.ink, brand.ButtonSize.sm),
            onPressed: () => Navigator.pop(context, true),
            child: Text(act),
          ),
        ],
      );
    },
  );
  return sure ?? false;
}

/// What removing [feed]'s RSS feed does: its show stays, its audio goes.
String cloudLeaving(Feed feed) => feed.source == null
  ? 'It stays yours on all your devices and plays from YouTube. Its audio stops counting toward your storage, '
    'and its RSS feed link stops getting episodes.'
  : 'You keep following it on all your devices, and it plays from YouTube. Its audio stops counting toward your storage.';

/// Asks, then removes [feed]'s RSS feed: takes it out of the listener's Cloud.
Future<void> takeOutOfCloud(BuildContext context, Feed feed) async {
  final feeds = Services.of(context).feeds;
  if (!await confirm(context, title: 'Remove the RSS feed of “${feed.title}”?', body: cloudLeaving(feed), act: 'Remove RSS feed')) return;
  try {
    await feeds.takeOut(feed);
    if (context.mounted) tell(context, '“${feed.title}” has no RSS feed now.');
  } catch (e) {
    if (context.mounted) tell(context, failure('Couldn’t remove its RSS feed', e, other: 'Try again.'));
  }
}

/// Whether the listener's Cloud has [feed] from some point on, not all of it:
/// it went in at its latest episodes, or older ones left a full storage. Not
/// one that keeps only its latest: it has no older ones to add.
bool startsLate(Feed feed) => feed.inCloud && feed.keep == null && (feed.latest != null || feed.startsAfter != null);

/// Asks, then has the listener's Cloud take all of [feed], which it has from
/// its latest episodes on.
Future<void> addOlderEpisodes(BuildContext context, Feed feed) async {
  final feeds = Services.of(context).feeds;
  final sure = await confirm(
    context,
    title: 'Add older episodes of “${feed.title}”?',
    body: 'Its RSS feed has this show from its latest episodes on. Adding the older ones uploads the whole channel '
      'from your devices, which can take hours and a lot of your storage. '
      'When your storage fills up, the oldest episodes leave to make room for new ones.',
    act: 'Add older episodes',
  );
  if (!sure) return;
  try {
    await feeds.takeWhole(feed);
    if (context.mounted) tell(context, 'Adding the older episodes of “${feed.title}”.');
  } catch (e) {
    if (context.mounted) tell(context, failure('Couldn’t add the older episodes', e, other: 'Try again.'));
  }
}

/// The podcast apps this device can open feeds in, asked once.
final podcastApps = installedPodcastApps();

DateTime? _time(String? date) => date == null ? null : DateTime.tryParse(date);

/// What syncing is doing with a feed, in a line, and whether it failed. Once
/// it's done, when that was, or with [size], how much of the listener's storage
/// it takes instead.
(String, bool) feedStatus(Feed feed, FeedSync? sync, {bool size = false}) {
  String episodes(int n) => n == 1 ? '1 episode' : '$n episodes';
  switch (sync) {
    case FeedSync(phase: FeedPhase.failed, error: PlanLimit(storageFull: true), :final waiting):
      return (waiting > 0 ? 'Storage full · $waiting waiting to upload' : 'Storage full', true);
    case FeedSync(phase: FeedPhase.failed, error: PlanLimit()):
      return ('Paused: takes an RSS plan', true);
    case FeedSync(phase: FeedPhase.failed, :final error) when unreachable(error):
      return ('Offline · syncs when you’re back online', false);
    case FeedSync(phase: FeedPhase.failed, :final error) when notAPerson(error):
      return (notConfirmed, true);
    case FeedSync(phase: FeedPhase.failed, :final error) when wantsApp(error, youtube: true):
      return (browserYouTubeNote(error), true);
    case FeedSync(phase: FeedPhase.failed, :final error) when wantsYouTube(error):
      return (youTubeSignInNote(error), true);
    case FeedSync(phase: FeedPhase.failed, error: SignInRequired(signedIn: true)):
      return ('YouTube wants to confirm you’re not a bot, though you’re signed in. Trying again later.', true);
    case FeedSync(phase: FeedPhase.failed, error: RateLimited()):
      return ('YouTube is limiting this computer for now. Trying again in an hour.', true);
    case FeedSync(phase: FeedPhase.upToDate, episodes: 0) when feed.source == null:
      return ('No episodes yet', false);
  }
  return switch (sync?.phase) {
    null || FeedPhase.waiting => ('Waiting to sync', false),
    FeedPhase.scanning => ('Checking YouTube…', false),
    FeedPhase.syncing => (
      [
        if (sync!.current case final title?)
          '${sync.stage ?? 'Syncing'} “$title”${sync.fraction == null ? '' : ' ${(sync.fraction! * 100).floor()}%'}',
        '${sync.queued} to go',
      ].join(' · '),
      false,
    ),
    FeedPhase.upToDate => (
      [
        if (size) 'Up to date',
        episodes(sync!.episodes),
        if (size)
          if (feed.heldBytes case final held? when held > 0) formatBytes(held),
        if (!size)
          ...switch (syncStamps(changed: _time(feed.changedAt), checked: sync.checkedAt ?? _time(feed.checkedAt))) {
            [] => ['up to date'],
            final stamps => stamps,
          },
        if (sync.skipped > 0) '${sync.skipped} unavailable',
      ].join(' · '),
      false,
    ),
    FeedPhase.failed => ('Couldn’t sync: ${sync!.error}', true),
  };
}

/// A feed's sync, short enough for a Library tile; null when there is
/// nothing to say, so the tile says who makes the show.
(String, bool)? feedTileStatus(Feed feed, FeedSync? sync, {required bool playable}) => switch (sync) {
  FeedSync(phase: FeedPhase.failed, error: PlanLimit(storageFull: true)) => ('Storage full', true),
  FeedSync(phase: FeedPhase.failed, error: PlanLimit()) => ('Paused: takes an RSS plan', true),
  FeedSync(phase: FeedPhase.failed, :final error) when unreachable(error) => ('Offline', false),
  FeedSync(phase: FeedPhase.failed, :final error) when wantsYouTube(error) => (youTubeSignInShort, true),
  FeedSync(phase: FeedPhase.failed) => ('Couldn’t sync', true),
  FeedSync(phase: FeedPhase.scanning) => ('Checking YouTube…', false),
  FeedSync(phase: FeedPhase.syncing, :final stage?, :final fraction?) => ('$stage ${(fraction * 100).floor()}%', false),
  FeedSync(phase: FeedPhase.syncing, :final queued) => ('Syncing · $queued to go', false),
  FeedSync(phase: FeedPhase.upToDate, episodes: 0) => ('No episodes yet', false),
  _ when !playable => ('Waiting to sync', false),
  _ => null,
};

/// The plan's storage is full and episodes wait: make room, or move to a
/// bigger plan.
final class StorageFullNotice extends StatelessWidget {
  const StorageFullNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final s = Services.of(context);
    final user = s.account.user;
    if (user == null) return const SizedBox.shrink();
    final waiting = s.feeds.waitingForRoom;
    final bigger = biggerPlan(user);
    return Notice(
      danger: true,
      title: switch (user.storageLimitBytes) {
        final limit? => 'Your ${formatBytes(limit)} is full',
        null => 'Your storage is full',
      },
      body: [
        if (waiting > 0) waiting == 1 ? '1 episode is waiting to upload.' : '$waiting episodes are waiting to upload.',
        'Remove some RSS feeds${bigger == null ? '' : ', or move to a bigger plan'}, and they upload by themselves.',
      ].join(' '),
      actions: [
        if (bigger != null)
          TextButton(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: () => manageBilling(context),
            child: Text('Move to ${bigger.name.replaceFirst('Listenjar ', '')}'),
          ),
        TextButton(
          style: p.button(brand.Tone.ink, brand.ButtonSize.sm),
          onPressed: () => unawaited(showMakeRoom(context, account: s.account, feeds: s.feeds)),
          child: const Text('Make room'),
        ),
      ],
    );
  }
}

/// Settings' Listenjar account: how to sign in, while nobody is; then who is,
/// their plan and storage, and what to do with them (making room, the
/// plan, syncing now). Signing out and deleting the account close the page,
/// under the ways to sign in ([AccountExits]).
final class AccountPanel extends StatefulWidget {
  const AccountPanel({super.key});

  @override
  State<AccountPanel> createState() => _AccountPanelState();
}

final class _AccountPanelState extends State<AccountPanel> {
  void _plans({String title = 'Whole channels, with a plan'}) => unawaited(showPlans(context, from: PlansFrom.settings, title: title));

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([s.account, s.feeds, s.library]),
      builder: (context, _) => switch (s.account.user) {
        null => brand.panel(padding: 24, child: _signIn(text, s.account)),
        final user => _signedIn(text, s, user),
      },
    );
  }

  /// Who and what plan, in a card: the storage it holds when it has some.
  /// Then the plan's rows, and what syncing does under them.
  Widget _signedIn(TextTheme text, Services s, User user) {
    final p = brand.Surface.of(context);
    final soft = text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5);
    final limit = user.storageLimitBytes;
    final used = user.storageUsedBytes ?? 0;
    final full = limit != null && used >= limit;
    final name = user.name.isEmpty ? user.email : user.name;
    // Under a name that's only the email, the plan's name takes the
    // email's line; under a real name, it heads the plan's part.
    final planUnderName = name == user.email;
    final weekEnds = trialEnds(user);
    // A free week starts with a channel to follow; from then on, with plans.
    final findsChannel = weekEnds != null && !s.library.podcasts.any((p) => p.followed && p.kind == PodcastKind.youtubeFeed);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      brand.panel(
        padding: 20,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            accountAvatar(context, user, size: 48),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(
                  planUnderName ? planName(user) : user.email,
                  style: soft,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 20),
          if (!planUnderName) ...[
            Text(planName(user), style: text.titleMedium!.copyWith(fontSize: 15)),
            SizedBox(height: limit == null ? 4 : 6),
          ],
          if (limit != null) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Expanded(
                child: Text(
                  formatBytes(used),
                  style: text.titleLarge!.copyWith(
                    fontSize: 28,
                    height: 1.1,
                    color: full ? p.danger : p.fg,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Text(
                'of ${formatBytes(limit)}',
                style: soft.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ]),
            const SizedBox(height: 10),
            StorageMeter(used: used, limit: limit, width: double.infinity),
            const SizedBox(height: 12),
            Text(
              switch ((full, biggerPlan(user))) {
                (true, _?) => 'Your storage is full. Make room, or move to a bigger plan.',
                (true, null) => 'Your storage is full. Make room, and what waits goes up by itself.',
                (false, _) => 'Only YouTube audio counts. Classic podcasts play from their publishers and don’t use your storage.',
              },
              style: soft.copyWith(color: full ? p.danger : p.fgSoft),
            ),
          ] else ...[
            Text(
              switch ((user.plan, weekEnds)) {
                (Plan.free, _) => 'Podcasts and single YouTube videos, on this device.',
                (_, final ends?) => trialOn(ends),
                _ => 'Playlists, channels and podcasts of your own, on this device.',
              },
              style: soft,
            ),
            // The free week sells Local YouTube here, not in the portal.
            if (user.plan == Plan.free || weekEnds != null) ...[
              const SizedBox(height: 16),
              Wrap(spacing: 10, runSpacing: 10, children: [
                if (findsChannel)
                  brand.accentShadow(
                    enabled: true,
                    child: TextButton.icon(
                      style: p.button(brand.Tone.accent, brand.ButtonSize.md),
                      onPressed: () => Navigation.of(context).openSearch(youtube: true),
                      icon: const GlyphIcon(Glyphs.search, size: 18),
                      label: const Text('Find a YouTube channel'),
                    ),
                  ),
                brand.accentShadow(
                  enabled: !findsChannel,
                  child: TextButton(
                    style: p.button(findsChannel ? brand.Tone.quiet : brand.Tone.accent, brand.ButtonSize.md),
                    onPressed: _plans,
                    child: const Text('See plans'),
                  ),
                ),
              ]),
            ],
          ],
        ]),
      ),
      const SizedBox(height: 16),
      rowsPanel([
        // Open at any time, not only once it's full: the RSS feeds, shared
        // videos too, by what each holds (plans.dart).
        if (limit != null)
          _row(
            title: 'Make room',
            body: 'What uses your storage, biggest first',
            trailing: GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
            onPressed: () => unawaited(showMakeRoom(context, account: s.account, feeds: s.feeds)),
          ),
        if (user.plan != Plan.free && weekEnds == null)
          _row(
            title: 'Manage plan',
            trailing: GlyphIcon(Glyphs.external, size: 20, color: p.fgSoft),
            onPressed: () => unawaited(manageBilling(context)),
          ),
        _row(
          title: 'Sync now',
          body: s.feeds.summary,
          trailing: s.feeds.loading
            ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.fgFaint))
            : GlyphIcon(Glyphs.sync, size: 20, color: p.fgSoft),
          onPressed: s.feeds.loading ? null : s.feeds.syncNow,
        ),
      ]),
      // A note under the rows, as Sign-in methods has one: on a plan whose
      // library syncs (backend_sync.dart).
      if (user.plan == Plan.paid) ...[
        const SizedBox(height: 10),
        Text('Your library, classic podcasts too, is the same on every device you sign in on.', style: soft),
      ],
    ]);
  }

  Widget _signIn(TextTheme text, Account account) {
    final p = brand.Surface.of(context);
    if (account.restoring) return Text('Signing in…', style: text.titleMedium);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SignInForm(account: account, describe: (error) => failure('Couldn’t sign in', error, other: 'Try again.')),
      if (account.signingIn == null) ...[
        const SizedBox(height: 20),
        Divider(color: p.line, height: 1),
        const SizedBox(height: 16),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 8, children: [
          Text(
            'This device fetches videos from YouTube and uploads them; the plans pay for the storage.',
            style: text.bodySmall!.copyWith(color: p.fgSoft),
          ),
          TextButton(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: () => _plans(title: 'Listenjar plans'),
            child: const Text('See plans'),
          ),
        ]),
      ],
    ]);
  }
}

/// The end of the account's page: signing out ([signOut]), and deleting the
/// account with all its RSS feeds ([deleteAccount]).
final class AccountExits extends StatelessWidget {
  const AccountExits({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: rowsPanel([
        _row(title: 'Sign out…', onPressed: () => unawaited(signOut(context))),
        _row(
          title: 'Delete account…',
          body: 'Deletes everything Listenjar keeps for you.',
          danger: true,
          onPressed: () => unawaited(deleteAccount(context)),
        ),
      ]),
    );
  }
}

/// Asks, then signs out: the library on this device goes with the account
/// (main.dart), as the next account to sign in here starts with none. On a
/// plan their shows and places come back when they sign in again; on Free
/// they're only here.
Future<void> signOut(BuildContext context) async {
  final s = Services.of(context);
  final user = s.account.user;
  if (user == null) return;
  final after = user.plan == Plan.paid
    ? 'Your shows and where you are in them come back when you sign in again.'
    : 'On Free they’re saved only here, so they’ll be gone for good.';
  final sure = await confirm(
    context,
    title: 'Sign out of Listenjar?',
    body: 'The shows you follow, Up Next and your downloads leave this device. $after',
    act: 'Sign out',
    stay: 'Cancel',
  );
  if (sure) await s.account.signOut();
}

/// A row of the account's page that acts: a [TextButton] laid out as
/// Settings' rows are (settings_page.dart's settingRow), its [title] over a
/// line of [body], and what it opens or does at the end.
Widget _row({required String title, String? body, Widget? trailing, bool danger = false, VoidCallback? onPressed}) =>
  Builder(builder: (context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final color = danger ? p.danger : p.fg;
    return TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
        alignment: Alignment.centerLeft,
        foregroundColor: color,
        overlayColor: p.fg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        minimumSize: const Size.fromHeight(52),
      ),
      onPressed: onPressed,
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: text.titleMedium!.copyWith(fontSize: 15, color: color)),
            if (body != null) ...[
              const SizedBox(height: 3),
              Text(body, style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5)),
            ],
          ]),
        ),
        if (trailing != null) ...[const SizedBox(width: 16), trailing],
      ]),
    );
  });

/// The Google account's picture, or the listener's initial without one:
/// Settings' account card and its page.
Widget accountAvatar(BuildContext context, User user, {double size = 40}) {
  final p = brand.Surface.of(context);
  final name = user.name.isEmpty ? user.email : user.name;
  final initial = Container(
    alignment: Alignment.center,
    color: brand.accent,
    child: Text(
      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
      style: Theme.of(context).textTheme.labelLarge!.copyWith(color: brand.white, height: 1, fontSize: size * 0.375),
    ),
  );
  return Container(
    width: size,
    height: size,
    foregroundDecoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: p.line)),
    child: ClipOval(
      child: switch (user.pictureUrl) {
        null => initial,
        final url => Image(
          image: netImage(url, cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round()),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => initial,
          frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : initial,
        ),
      },
    ),
  );
}

/// Asks, saying what goes with the account, and deletes it (account.dart)
/// only once the listener types its email exactly, as nothing after this
/// button stops or undoes it:
/// the server cancels the plan and deletes the feeds, their audio and
/// artwork, and every way in. Then this device forgets the Cloud shows and
/// what their sync kept, and is signed out. Nothing on this device that
/// isn't the account's (shows followed here, downloads, Up Next) changes:
/// it's the device's again, and the next account to sign in takes it along.
Future<void> deleteAccount(BuildContext context) async {
  final s = Services.of(context);
  final user = s.account.user;
  if (user == null) return;
  // Taken now: signed out, the account's page asks to sign in instead, and
  // this row, [context], goes with it.
  final messenger = ScaffoldMessenger.maybeOf(context);
  final deleted = await showDialog<bool>(
    context: context,
    builder: (context) => _DeleteAccountDialog(account: s.account, user: user),
  );
  if (deleted != true) return;
  await s.feeds.forget();
  await s.podcasts.forgetCloud();
  s.library.owner = null;
  if (messenger case final messenger? when messenger.mounted) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Your Listenjar account is deleted.')));
  }
}

final class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({required this.account, required this.user});
  final Account account;
  final User user;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

final class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _typed = TextEditingController();
  bool _deleting = false;
  String? _error;

  /// The email typed letter for letter: spaces around it are forgiven, a
  /// changed letter or case isn't.
  bool get _confirmed => _typed.text.trim() == widget.user.email;

  @override
  void initState() {
    super.initState();
    _typed.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    if (_deleting || !_confirmed) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await widget.account.deleteAccount();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _error = failure('Your account wasn’t deleted', e, other: 'Nothing was lost. Try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final body = text.bodyMedium!;
    final soft = body.copyWith(color: p.fgSoft);
    Widget point(String line) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, right: 10),
          child: Container(width: 5, height: 5, decoration: BoxDecoration(color: p.danger, shape: BoxShape.circle)),
        ),
        Expanded(child: Text(line, style: soft)),
      ]),
    );
    return PopScope(
      canPop: !_deleting,
      child: AlertDialog(
        backgroundColor: p.sheet,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        title: Text('Delete your Listenjar account?', style: text.titleLarge),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: widget.user.email, style: body.copyWith(fontWeight: FontWeight.w600)),
                  const TextSpan(text: ' and everything in it go for good:'),
                ]),
                style: body,
              ),
              const SizedBox(height: 4),
              point('your RSS feeds and podcasts of your own, with their audio, so podcast apps stop getting new episodes'),
              point('your artwork, passkeys, password, and the Google account and Apple Account you sign in with'),
              point('your sign-in on every device, the website’s too'),
              if (widget.user.plan == Plan.paid) ...[
                const SizedBox(height: 12),
                Text(
                  widget.user.appStoreBilling ?? false
                    // Apple bills it, and only the listener can stop that.
                    ? 'Apple bills your plan, so it keeps renewing until you cancel it in $appleSubscriptions.'
                    : 'Your plan is cancelled now, with no refund for the time left.',
                  style: body,
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Shows you follow on this device, your downloads and Up Next stay. This can’t be undone.',
                style: body.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 18),
              Text('To delete it, type your email:', style: body),
              const SizedBox(height: 8),
              TextField(
                controller: _typed,
                autofocus: true,
                enabled: !_deleting,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _delete(),
                style: body,
                cursorColor: p.danger,
                decoration: InputDecoration(
                  hintText: widget.user.email,
                  hintStyle: body.copyWith(color: p.fgFaint),
                  filled: true,
                  fillColor: p.well,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.line),
                  ),
                  disabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.danger.withValues(alpha: 0.6), width: 1.5),
                  ),
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 14),
                Text(error, style: body.copyWith(color: p.danger)),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: _deleting ? null : () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: p.button(brand.Tone.danger, brand.ButtonSize.sm),
            onPressed: _deleting || !_confirmed ? null : _delete,
            child: Text(_deleting ? 'Deleting…' : 'Delete account'),
          ),
        ],
      ),
    );
  }
}

/// What failed, said as [what], and what the listener can do about it: check
/// their connection when the network failed, wait when Listenjar's server
/// did, and [other] otherwise.
String failure(String what, Object error, {required String other}) => switch (error) {
  CancelledException() => '$what. Check your connection, then try again.',
  _ when unreachable(error) => '$what. Check your connection, then try again.',
  ApiStatusException(:final statusCode) when statusCode >= 500 =>
    '$what. Something went wrong on our side, so try again in a minute.',
  _ => '$what. $other',
};
