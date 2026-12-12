// YouTube's search on the page of a podcast of the listener's own
// (show_page.dart): a field at the page's very top, and what YouTube found
// in the page's place, each video one press from being in the podcast. The
// field stays with its query after each, so a podcast fills in one go.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show SourceKind;
import 'keys.dart';
import 'library.dart' show PodcastEpisode;
import 'links.dart';
import 'marks.dart';
import 'shared_links.dart' show OwnPodcast, addVideoToOwnPodcast, explainNoOwnPodcast;
import 'shell.dart' show pageRoute;
import 'show_page.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'youtube.dart';
import 'youtube_results.dart';

/// The field, on the glass [SleevePage.field] gives it.
final class OwnSearchField extends StatelessWidget {
  const OwnSearchField({super.key, required this.search, required this.field, required this.focus});
  final YouTubeSearch search;
  final TextEditingController field;
  final FocusNode focus;

  void _clear() {
    field.clear();
    unawaited(search.ask(''));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(height: 1.2);
    return ListenableBuilder(
      listenable: Listenable.merge([search, focus]),
      builder: (context, _) {
        final focused = focus.hasFocus;
        return AnimatedContainer(
          duration: brand.quick,
          curve: brand.easeOutExpo,
          padding: const EdgeInsets.only(left: 14, right: 4),
          decoration: ShapeDecoration(
            shape: StadiumBorder(side: BorderSide(color: brand.accentLight.withValues(alpha: focused ? 0.7 : 0), width: 1.5)),
          ),
          child: Row(children: [
            SizedBox.square(
              dimension: 20,
              child: search.busy
                ? const Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2, color: brand.accentLight))
                : search.link != null
                  ? const GlyphIcon(Glyphs.link, size: 20, color: brand.accentLight)
                  : GlyphIcon(Glyphs.search, size: 20, color: focused ? brand.accentLight : brand.snowSoft),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Keys(
                focus: focus,
                bindings: [
                  (
                    on: const SingleActivator(LogicalKeyboardKey.escape),
                    run: () {
                      _clear();
                      focus.unfocus();
                    },
                    typing: true,
                  ),
                ],
                child: LayoutBuilder(
                  builder: (context, box) => TextField(
                    controller: field,
                    focusNode: focus,
                    textInputAction: TextInputAction.search,
                    autocorrect: false,
                    onTapOutside: (_) => focus.unfocus(),
                    onChanged: (query) => unawaited(search.ask(query)),
                    onSubmitted: (query) => unawaited(search.ask(query, now: true)),
                    style: text.copyWith(color: brand.snow),
                    cursorColor: brand.accentLight,
                    decoration: InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: switch (box.maxWidth) {
                        < 240 => 'Search YouTube',
                        < 360 => 'Search YouTube to add videos',
                        _ => 'Search YouTube or paste a link to add videos',
                      },
                      hintMaxLines: 1,
                      hintStyle: text.copyWith(color: brand.snowSoft),
                    ),
                  ),
                ),
              ),
            ),
            if (search.query.isNotEmpty)
              // Part of the field: clearing keeps the keyboard up.
              TextFieldTapRegion(
                child: SizedBox.square(
                  dimension: 36,
                  child: IconButton(
                    tooltip: 'Clear',
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(hoverColor: brand.inkTile, highlightColor: brand.inkTile),
                    onPressed: () {
                      _clear();
                      focus.requestFocus();
                    },
                    icon: const GlyphIcon(Glyphs.close, size: 18, color: brand.snowSoft),
                  ),
                ),
              )
            else
              const SizedBox(width: 10),
          ]),
        );
      },
    );
  }
}

/// What YouTube found, to add to the podcast called [title].
final class OwnSearchResults extends StatefulWidget {
  const OwnSearchResults({super.key, required this.search, required this.title, required this.own, required this.has, required this.onDone});
  final YouTubeSearch search;
  final String title;

  /// Where videos go; null while the podcast's feed isn't here, signed out.
  final OwnPodcast? own;

  /// The sources of the videos it has ([canonicalSourceUrl]).
  final Set<String> has;
  final VoidCallback onDone;

  @override
  State<OwnSearchResults> createState() => _OwnSearchResultsState();
}

final class _OwnSearchResultsState extends State<OwnSearchResults> {
  final _life = CancellationToken();

  /// Videos being added, and looked up to play, by link.
  final _adding = <String>{};
  final _opening = <String>{};

  /// Added to a feed with no show here yet, which lists it once it loads.
  final _added = <String>{};

  @override
  void dispose() {
    _life.cancel();
    super.dispose();
  }

  Future<void> _add(YouTubeLink link, SearchResult found) async {
    final own = widget.own;
    if (own == null) return explainNoOwnPodcast(context, widget.title);
    if (!_adding.add(link.url)) return;
    setState(() {});
    final target = await addVideoToOwnPodcast(context, link.url, own, title: found.title, duration: found.length);
    if (!mounted) return;
    setState(() {
      _adding.remove(link.url);
      if (target?.feed != null) _added.add(canonicalSourceUrl(link.url));
    });
  }

  Future<void> _play(YouTubeLink link, SearchResult found) async {
    doneTyping();
    if (!_opening.add(link.url)) return;
    final s = Services.of(context);
    final known = videoEpisode(context, link);
    try {
      await s.player.playEpisode(known ?? s.podcasts.youtubeVideoNow(link, found));
    } catch (e) {
      if (mounted) tell(context, 'Couldn’t play that video: $e', e);
    } finally {
      _opening.remove(link.url);
    }
  }

  /// Opens it over this page, which keeps its results.
  void _open(YouTubeLink link, SearchResult found) {
    doneTyping();
    unawaited(Navigator.of(context).push(pageRoute(youtubePage(context, link, found: found))));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    final search = widget.search;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
            'Add to “${widget.title}”',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.titleLarge!.copyWith(color: p.fg),
          ),
        ),
        const SizedBox(width: 12),
        TextButton(style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm), onPressed: widget.onDone, child: const Text('Done')),
      ]),
      const SizedBox(height: 16),
      switch ((search.results, search.error)) {
        (final found?, _) when found.isEmpty => Text(
          'Nothing found on YouTube for “${search.query}”.',
          style: text.bodyMedium!.copyWith(color: p.fgSoft),
        ),
        (final found?, _) => rowsPanel([for (final r in found) _row(context, r)]),
        (_, final error?) => Row(children: [
          Expanded(child: problem(context, search.link == null ? 'Couldn’t search YouTube.' : 'YouTube didn’t say what that link is.', error)),
          const SizedBox(width: 8),
          TextButton(
            style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
            onPressed: () => unawaited(search.ask(search.query, now: true)),
            child: const Text('Try again'),
          ),
        ]),
        _ => ResultsSkeleton(rows: search.link == null ? 5 : 1, shape: ResultShape.frame),
      },
    ]);
  }

  Widget _row(BuildContext context, SearchResult found) {
    final link = parseYouTubeLink(found.url);
    final video = found.kind == SourceRefKind.video;
    final episode = videoEpisode(context, link);
    final kind = switch (found.kind) {
      SourceRefKind.video => null,
      SourceRefKind.playlist => found.podcast ? 'YouTube podcast' : kindLabel(SourceKind.playlist),
      SourceRefKind.channel => kindLabel(SourceKind.channel),
    };
    final published = switch ((episode, found.live)) {
      (final e?, _) when e.publishedAt != null => spokenPublished(e),
      (_, LiveState.live || LiveState.upcoming) => null,
      _ when found.publishedAt != null => spokenDate(found.publishedAt!),
      _ when found.published != null => spokenRoughDate(found.published!),
      _ => null,
    };
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < compactRow;
      return ResultRow(
        onTap: switch (link) {
          null => null,
          final link => () => _open(link, found),
        },
        leading: ResultThumbnail(result: found, width: compact ? 120 : 160, episode: episode),
        title: found.title,
        subtitle: [?kind, ...found.details, ?published].join(' · '),
        trailing: link == null
          ? null
          : !video
            ? const GlyphIcon(Glyphs.chevronRight, size: 20, color: brand.snowSoft)
            : Row(mainAxisSize: MainAxisSize.min, children: [
                _addButton(link, found),
                if (!compact && found.live == null) ...[const SizedBox(width: 8), _playButton(link, found, episode)],
              ]),
      );
    });
  }

  Widget _addButton(YouTubeLink link, SearchResult found) {
    final source = canonicalSourceUrl(link.url);
    final title = widget.title;
    if (widget.has.contains(source) || _added.contains(source)) {
      return Semantics(
        label: 'In “$title”',
        excludeSemantics: true,
        child: SizedBox(
          height: 38,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 12),
            const GlyphIcon(Glyphs.check, size: 18, color: brand.accentLight),
            const SizedBox(width: 8),
            Text('Added', style: Theme.of(context).textTheme.labelLarge!.copyWith(color: brand.snowSoft, fontSize: 14)),
            const SizedBox(width: 12),
          ]),
        ),
      );
    }
    if (_adding.contains(link.url)) return const ResultSpinner();
    return Semantics(
      button: true,
      label: 'Add to “$title”',
      excludeSemantics: true,
      child: TextButton.icon(
        style: brand.button(brand.Tone.accent, brand.ButtonSize.sm),
        onPressed: () => unawaited(_add(link, found)),
        icon: const GlyphIcon(Glyphs.plus, size: 18),
        label: const Text('Add'),
      ),
    );
  }

  Widget _playButton(YouTubeLink link, SearchResult found, PodcastEpisode? episode) => episode != null
    ? PlayButton(episode: episode)
    : SizedBox.square(
        dimension: 40,
        child: IconButton(
          tooltip: 'Play',
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(backgroundColor: brand.white, foregroundColor: brand.ink, hoverColor: brand.paperDeep),
          onPressed: () => unawaited(_play(link, found)),
          icon: const GlyphIcon(Glyphs.play, size: 22),
        ),
      );
}
