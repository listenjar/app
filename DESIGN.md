---
name: Listenjar app
description: The app's layer on Listenjar's brand core; at rest each show's artwork leads like a record sleeve, and on scroll the chrome folds into glass.
colors:
  # Mirrors of the brand core (root DESIGN.md); change them there first.
  ink: "#0a0b0f"
  snow: "#f3f4f7"
  snow-soft: "#a5a8b6"
  accent: "#5165ee"
  accent-light: "#8f9cff"
  ink-tile: "rgb(255 255 255 / 0.05)"
  mist: "#eef0fd"
  glass-dark: "rgb(14 15 20 / 0.82)"
  glass-light: "rgb(255 255 255 / 0.80)"
  glass-clear: "rgb(14 15 20 / 0.40)"
  ink-raised: "#15161c"
  ink-float: "#1d1e27"
  ink-line: "rgb(255 255 255 / 0.09)"
  # The app's own.
  glass-on-ink: "rgb(255 255 255 / 0.12)"
  glow-fallback: "#6a55f0"
typography:
  sleeve-title:
    fontFamily: "system-ui"
    fontSize: "28px"
    fontWeight: 700
    lineHeight: 1.1
    letterSpacing: "-0.03em"
  sleeve-title-wide:
    fontFamily: "system-ui"
    fontSize: "40px"
    fontWeight: 700
    lineHeight: 1.08
    letterSpacing: "-0.03em"
  sleeve-kicker:
    fontFamily: "system-ui"
    fontSize: "14px"
    fontWeight: 600
    lineHeight: 1.3
  bar-title:
    fontFamily: "system-ui"
    fontSize: "17px"
    fontWeight: 700
    lineHeight: 1.2
    letterSpacing: "-0.02em"
  tab-label:
    fontFamily: "system-ui"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: 1
rounded:
  artwork-row: "12px"
  artwork-shelf: "18px"
  artwork-header: "18px"
  sheet: "22px"
  full: "9999px"
spacing:
  chrome-inset: "16px"
  chrome-gap: "8px"
  control: "44px"
  tab-pill: "64px"
  tab-folded: "52px"
  accessory: "56px"
  bar: "52px"
  fold-travel: "56px"
  bar-travel: "48px"
  wide: "760px"
components:
  glass-button:
    backgroundColor: "{colors.glass-clear}"
    textColor: "{colors.snow}"
    rounded: "{rounded.full}"
    size: "44px"
  glass-cluster:
    backgroundColor: "{colors.glass-clear}"
    textColor: "{colors.snow}"
    rounded: "{rounded.full}"
    height: "44px"
    padding: "0 6px"
  title-bar:
    backgroundColor: "{colors.glass-dark}"
    textColor: "{colors.snow}"
    typography: "{typography.bar-title}"
    height: "52px"
  play-pill:
    backgroundColor: "{colors.accent}"
    textColor: "#ffffff"
    rounded: "{rounded.full}"
    height: "48px"
    padding: "0 20px 0 16px"
  sleeve-circle:
    backgroundColor: "{colors.ink-tile}"
    textColor: "{colors.accent-light}"
    rounded: "{rounded.full}"
    size: "48px"
  tab-pill-ink:
    backgroundColor: "{colors.glass-dark}"
    textColor: "{colors.snow-soft}"
    typography: "{typography.tab-label}"
    rounded: "{rounded.full}"
    height: "64px"
  tab-pill-ink-selected:
    backgroundColor: "{colors.ink-tile}"
    textColor: "{colors.accent-light}"
  tab-pill-paper:
    backgroundColor: "{colors.glass-light}"
    typography: "{typography.tab-label}"
    rounded: "{rounded.full}"
    height: "64px"
  tab-pill-paper-selected:
    backgroundColor: "{colors.mist}"
    textColor: "{colors.accent}"
  tab-folded:
    rounded: "{rounded.full}"
    size: "52px"
  mini-player-accessory:
    rounded: "{rounded.full}"
    height: "56px"
    padding: "0 6px 0 8px"
  mini-player-folded:
    rounded: "{rounded.full}"
    height: "52px"
---

# Design System: Listenjar app

This is a layer, not a second system. The brand core in the [root DESIGN.md](../../DESIGN.md) holds for the app: its colours, the one periwinkle accent, the platform's own face set heavy and tight, the corners, the shadow, glass and motion vocabularies, the Two-Tone and Opaque Fade rules, and the menus. This file adds what only a listening app needs and wins where the two differ. Tokens above that mirror the core are marked; the core is their source.

## Overview

**Creative North Star: "The Record Sleeve, Folding Into Glass"**

At rest, a show is its sleeve: the artwork runs full-bleed to the top of the screen, under the status bar, and the ink below is lit by a glow in the artwork's own colour, so every show's page looks like that show and no other. The only chrome on a sleeve at rest is a few small glass controls floating over the picture: back, share, more. Then the listener scrolls, and the sleeve folds away: the artwork slides up under a glass title bar that grows out of those same controls, and the tab bar folds around the mini player. Scroll back to the top and it all unfolds in reverse, exactly.

The two states are one design driven by the listener's finger. The artwork owns the page while the listener is looking; the glass takes over while they are reading, scrolling or choosing. What drives a morph is the finger's motion (which way it moves, how far, how fast), not where the page happens to be and not a timer. Push the content up and the chrome folds as far as the finger has pushed; pull it back and it unfolds; let go and it settles with the finger's own speed into the state the motion was heading for.

The app keeps the core's split of ink and paper, and adds the sleeve. Sleeve pages (a show, an episode, Now Playing) are the core's ink, lit by their artwork's glow. Paper pages (Home, Library, Search, Downloads, Settings) stay on the core's working surfaces, the dashboard's paper side; in dark mode they're ink too, with no glow (Light and dark). The tab bar and the controls carry glass over both, and switch tone with the page under them.

**Key Characteristics:**
- Full-bleed artwork at the top of every show and episode page, under the status bar, fading into ink lit by a glow in the artwork's colour.
- Clear-glass controls over the artwork at rest; a dark-glass title bar once the hero has scrolled away.
- A floating glass tab pill with the mini player above it; on scrolling down they fold into two circles with the mini player between them.
- Morphs follow the finger's motion: they move with it while it's down and settle with its speed when it lets go.
- Things that exist in two places move between them: the artwork flies from a list into the hero, the mini player grows into Now Playing.

### Named Rules
**The Finger Rule.** A morph is driven by the finger's motion, never by the scroll position or a clock. While the finger is down, the morph moves by the distance the finger moves, in its direction, and reverses the moment the finger does. When the finger lets go, the morph settles with a spring that starts at the finger's release speed, toward the state that speed points to (or the nearer state, if the finger stopped). Momentum scrolling after a flick counts as the finger still moving. Timed curves are only for what no finger drives: a tap that opens something, the play-pause icon, a glass changing tone.
- The same on all five platforms: one design drawn by Flutter, under each OS's own back gesture, safe areas and media controls.

## Colors

The core's palette, plus one light per show, sampled from its artwork.

### Primary
- **Periwinkle** (accent): unchanged from the core. The play pill and every other action, on sleeves as on paper; the artwork's colour never replaces it.
- **Light Periwinkle** (accent-light): the accent on sleeves: links in show notes, the show link's chevron, selected tab on ink glass, the icons in secondary circle buttons.

### Neutral
- **Ink** (ink): the ground of every sleeve page, as on the core's ink panels. Never tinted: darkening an artwork's colour into a page ground turns most covers to mud.
- **Glow** (sampled per show): the artwork's most vivid hue, as light on the ink. Read the artwork at 20×20, sort its pixels into twelve 30° hue buckets, weight each by its saturation away from black and white, and take the heaviest bucket's average; lift it to saturation 0.55–0.85 and lightness 0.50–0.62, and shine it at 32% in a wide radial glow from behind the artwork, with the core's faint violet across from it. A greyscale cover glows periwinkle; a lettered cover glows its violet. Sample once, after the artwork decodes, so a second visit opens lit at once; the glow fades in from its own colour at alpha 0.
- **Sleeve fallback** (ink): the sleeve while there's no artwork or before the first sample. When the sample arrives, the ground fades from ink to the sleeve over the core's tone speed (300ms).
- **Glass** (glass-clear, glass-dark, glass-light): the core's glass. Clear over artwork, dark over sleeves and ink, light over paper.
- Text on sleeves is snow, snow-soft and accent-light, as on the core's ink. No other colours are needed.

### Light and dark
The app is light or dark as the device is, or as the listener chose in Settings' Appearance: System, Light or Dark, kept on that device. On a Mac the same page has a panel of its own under them for one switch, Stay in the Dock: on, as it is until turned off, the Dock icon is there for as long as Listenjar runs, its window closed too; off, it goes with the window and leaves the menu bar icon. Dark mode isn't a third set of colours: a paper page, panel, sheet, dialog or menu draws with the ink palette sleeves already use, so every part has the two tones it had. What's always ink (sleeves, Now Playing, video, the plans sheet, shared cards) is the same in both modes.

| Role (`Palette` in theme.dart) | Paper | Ink |
|---|---|---|
| Page ground (`ground`) | paper | ink |
| Sheet and dialog (`sheet`) | white | ink-raised |
| Sheet that holds panels (`panelSheet`) | paper | ink-raised |
| Panel, card (`panel`) | white, soft shadow | ink-tile, no shadow |
| Field, inset box (`well`) | paper | ink-tile |
| Menu, tooltip, message | white, shadow | ink-float, ink-line hairline |
| Text (`fg`, `fgSoft`) | fg, fg-soft | snow, snow-soft |
| Link, chosen icon (`link`) | accent | accent-light |
| Tint and its label (`tint`, `onTint`) | mist, accent-hover | accent at 26%, accent-light |
| Dark button, play circle | ink, white label | snow, ink label |

- **Depth on ink is lightness, never shadow:** ink, then ink-raised, then ink-float. The mini player is on ink-float with an ink-line hairline over a dark page, its glows the same; over a light one it stays ink.
- **The change is at once,** everywhere, also in a sheet, dialog or menu that's open; only the sidebar's glass crossfades, as it does between pages.
- **The accent button, switches and artwork** are the same in both.
- **The storage ring's colours** are chosen for each ground, at least 3:1 on it, never one set dimmed.
- **What the system draws** follows the app's mode: the title bar, its menus and share sheet, and the ground a window opens on.

### Named Rules
**The Artwork Is Light Rule.** A show's colour is only ever light on ink: its glow. It never fills a ground, a panel, a button, a chip, a progress bar or text: actions stay periwinkle on every sleeve, so the app looks like one app across a thousand shows.

**The Surface Rule.** Nothing on a page, sheet or dialog names a paper colour: it asks `Surface.of(context)` for the palette, from its own context, never its opener's (a sheet opened from a sleeve is still the page's mode). A colour with no role gets one in `Palette`, with both tones.

**The Sampled-Not-Picked Rule.** Every glow comes from the same sampling and lifting, never a per-show choice or a fixed list. If a glow looks wrong, fix the rule.

## Typography

The core's face and voice: the platform's own UI face, headings at 700 tracked -0.03em. The app's sizes follow the user's text-size setting (Dynamic Type on iOS, font scale on Android): every size below scales with `MediaQuery.textScaler`, and layouts give way (titles wrap, rows grow) instead of clipping.

### Hierarchy
- **Sleeve title** (700, 28px, 1.1, -0.03em; 40px at wide widths): the show's or episode's title under the hero. Wraps freely; never truncated.
- **Sleeve kicker** (600, 14px, 1.3): the line above the title, in snow-soft: a date and a label ("July 24 · Video"), or a show's author.
- **Bar title** (700, 17px, 1.2, -0.02em): the title in the glass title bar once the hero has gone; one line, truncated with an ellipsis.
- **Tab label** (600, 12px): under each tab icon in the unfolded pill. The folded pill has no labels.
- Everything else (rows, show notes, settings) keeps the core's body, label and panel-title sizes.

### Named Rules
**The Title Passes Through Rule.** The sleeve title and the bar title are the same words in two places. The bar title fades in only as the sleeve title passes under the bar, so the name is never on screen twice at full strength.

## Layout

Two widths, split at 760px (`wideWidth` in shell.dart), and an iPhone Duo's poses (below).

**Phones and narrow windows (below 760px).** Edge to edge. The sleeve hero is as wide as the screen and as tall, but no taller than 70% of the screen's height (a shorter one crops the square's centre), starting at the very top of the screen, behind the status bar. Floating controls sit inside the safe area: 16px from the sides, 6px below the top inset. Below the hero, content runs in a 16px gutter. The tab pill floats 16px from the sides and 8px above the bottom inset; the mini player accessory floats 8px above the pill. Pages pad their bottom by the height of everything floating there, so the last row can scroll clear of it.

**Wide windows (760px and up).** The sidebar floats as a glass panel over the page's left (see Sidebar), and there is no tab pill. Pages fill the window and run on under it, padding their content past its edge, so a sleeve's ink and glow carry on behind the glass. The sleeve becomes a header in the content column, as it does on any page at least 534px wide (`wideSleeve` in sleeve.dart), so on an iPhone Duo held open upright too: the artwork as a square with 18px corners on the left (240px with room, down to 160px, so the title and actions never wrap first), with a long dark shadow, kicker, title and actions to its right, top-aligned with it. No box and no blurred copy behind it: the glow is the only backdrop. The floating controls sit over ink here, so their glass is a white lift (12%) instead of a dark tint. The glass title bar and its scroll behaviour are the same, from the sidebar's edge across the top of the page. The mini player is the core's ink bar, floating at the bottom of the column over the page, which pads its end by the bar's height so the last row scrolls clear.

**iPhone Duo.** By where iOS puts an app's bars and where the fold is ([duo.dart](packages/desktop/lib/duo.dart)), never by the device's name. An Android foldable's fold parts Now Playing and full screen video the same way.
- **Closed, and open in landscape:** iOS keeps an 84px strip on the camera's side for bars. The tabs stand at its foot, by the thumb: a 56px-wide glass pill, 28px corners, four icons 52px apart with no labels, the held one on the sidebar's soft pill. They stay there as the phone opens and closes. Every page, the mini player and the notes pad that side by the strip; a sleeve's artwork and ink run on under it.
- **Open in landscape:** the sidebar comes on the other side, with the shows followed and nothing else (no mark, sections or Settings: the tabs have them), in 44px rows with 30px artwork. Following nothing, there's no sidebar. A show picked there opens in Library, in place of what was open in it, so it's still in front, a step from Library, once the phone is closed. Now Playing has its two columns, as in any window from 840px.
- **Open upright:** the phone layout, its tab bar at the foot, a sleeve as a header.
- **Half closed as a book:** the sidebar is the left page and what's open the right one, with the phone's mini player; in Now Playing the player is left, its tabs right.
- **Half closed as a laptop:** Now Playing's frame stands above the fold, and everything to touch lies below it. So does video in full screen, whose controls then stay.
- **Nothing lies on the fold** while it's bent: sheets take the bottom or right half, dialogs and menus one half. Lying flat, the fold counts for nothing.

**Shelves and rows.** Artwork is the main image wherever a show appears: 160px squares with 18px corners in horizontal shelves (search results for shows), 56px with 12px corners in episode and show rows and on Listen Now's cards. Library's wall of covers on a phone is three across, about 110px, with 12px corners: the shelf's proportions at a smaller size. Nothing that shows a podcast is drawn without its artwork.

**Spacing.** Floating controls are 44px; the space between floating things is 8px; the sleeve's content starts 20px below the hero; sections on a sleeve are 32px apart, as on paper.

## Elevation & Depth

The app has three depths, from the bottom: the page (paper, or a sleeve with its artwork), the glass floating on it, and sheets and menus over both. Glass is the core's three kinds; only the floating controls, the title bar, the tab pill and the mini player accessory use it. Sheets and menus keep the core's solid surfaces and shadows.

### Named Rules
**The Paper Sheet Rule.** A sheet is paper: white, 22px corners, whatever page it opens over; in dark mode it's ink-raised, plain, with no glow. The one exception is the plans sheet and its steps (choosing a plan, signing in to get it), which are the core's ink panel with its two glows and a hairline, since ink carries what sells listening and every other sheet is work. A component shown in both, like the sign-in form, draws in its surface's tone (`Surface`), as menus do.

**The One Layer of Glass Rule.** Glass never sits on glass. When the back button and the action cluster become part of the title bar, they lose their own clear glass and the bar's glass carries them. When the mini player folds into the tab pill, they share one glass row, not two stacked.

**The Blur Is For Chrome Rule.** Only floating chrome blurs what's behind it. List rows, cards and sheets are solid. Keep the blur passes few: the pieces of one cluster (the folded tab circles and the mini player) share one blur pass (`BackdropGroup`), and nothing blurs while it is invisible.

## Shapes

The core's corners, plus the shapes glass takes. Every glass control is a full circle (one icon) or a full pill (several icons, or the mini player). The title bar is the one square-cornered piece of glass: it spans the screen edge to edge. Artwork is square, with corners by size (12px in rows, 18px in shelves and wide headers, none in the full-bleed hero). The hero's lower edge isn't a line: its bottom 25% fades into the ink.

**Icons.** The core's one drawn set and nothing else: a 24 grid, 1.8 round strokes in the icon colour (`Glyphs` in marks.dart, drawn from the website's Icon.tsx paths, with the app's additions in the same hand). Never Material's icon font: its filled, heavier shapes are what made the app look unlike the website. Play, pause and the more dots are filled shapes stroked at the same 1.8, so their corners round alike. A skip button carries its seconds inside the arc. Share is the one icon that follows the OS (a box and arrow on Apple's, three joined dots elsewhere), since it opens the OS's own sheet. Settings is a gear, never sliders: sliders read as a filter.

## Components

### Floating controls (glass)
Small, round and out of the picture's way.
- **Back:** a 44px clear-glass circle at the top-left, a chevron in snow. On pages that open from a root it isn't there; the edge-swipe back gesture (iOS) and predictive back (Android) keep working alongside it.
- **Action cluster:** one 44px clear-glass pill at the top-right holding up to two icons (share, more). Share opens the paper Share dialog (local artwork/title header, Share…, Copy link, Copy RSS feed link or Get RSS feed when applicable, source copy/open actions, and Public/Private for a podcast of your own). More holds only listening and library management actions, and hides when a page has none. The RSS feed's controls live in the sheet the sleeve's RSS pill opens, and its sync status under the sleeve's buttons.
- **Over light artwork:** if the artwork's top 20% has an average luminance over 0.6, these controls use dark glass instead of clear, so the icons keep 3:1.
- **Press:** the core's press, plus the glass brightening one step (ink-tile over it) for 150ms.

### Sleeve hero (signature)
The page's opening at rest. The full-bleed artwork, its lower 25% fading into ink lit by its glow, the floating controls over it. Below, in order: the kicker, the sleeve title, the show link (for an episode: the show's 32px artwork, its name in snow-soft and a light-periwinkle chevron), then the action row.
- **Show page actions:** the play pill playing the newest unplayed episode, then sleeve circles for follow or unfollow, download and the episode filter.
- **Episode page actions:** the play pill for this episode, then sleeve circles for add to Up Next and download.
- **The status bar** turns light over a sleeve and dark over paper (System bars).

### Glass title bar (morph)
Grows out of the floating controls as the finger pushes the sleeve away (the Finger Rule):
- **Folding in:** once the sleeve title has reached the floating controls, every pixel the finger moves the content up carries the fold forward, completing over 48px of travel: the bar's dark glass fades in from glass-dark at alpha 0 (the Opaque Fade Rule), the back button and cluster drop their own glass, the bar title fades in, and at the end an ink-line hairline appears along the bar's bottom edge.
- **Folding out:** the finger pulling the content back down reverses it at the same rate. Back at the top of the page, the bar is always gone and the sleeve is whole.
- **Letting go mid-fold:** it settles with the finger's release speed, to folded if the finger was pushing up, to unfolded if pulling down.
- **The one limit:** while content sits under the controls, the bar can't fold away completely; it rests at its glass, so the controls stay readable over text.
- Height: the top inset plus 52px. The bar title is centred between the back button and the cluster.

### Search in a podcast of your own
A podcast of the listener's own has YouTube's search at its very top: a 44px glass pill among the floating controls, over the page's column on a wide window and between back and the cluster on a phone (dark glass there, since it holds text over a picture).
- **Folding:** it gives the bar to the title, fading as the title fades in, and is back as the bar unfolds. Being typed in, it keeps the bar and the title stays away; its own glass still goes, to an ink tile with a hairline. On a phone it then takes the cluster's room too.
- **Results** take the page's place, under the podcast's name, and stay after each Add, so a podcast fills in one go. They're Search's video rows on ink: Add is the accent button and becomes a check and "Added"; a playlist or channel opens over them. Done, the field's clear, Escape and Back return to the page where it was scrolled to.

### Play pill
The one primary action on a sleeve: periwinkle, 48px tall, a full pill, the core's accent shadow. Its label tells you what pressing it does:
- **Unplayed:** a play icon and the length ("1h", "42m"). On a show's sleeve, "Play": it plays one of many episodes, and a length there would read as the whole show's.
- **Started:** a play icon and the time left ("23m left"), with the played part washed in accent-hover from the left. On a show's sleeve, "Resume", and "Pause" while it plays.
- **Playing:** a pause icon, and the same label. The icon morphs between play and pause (`AnimatedIcons.play_pause`, 150ms).
- **Played:** a check and "Played"; pressing plays it again.
- The pill's width follows its label (200ms, ease-out-expo).

### Sleeve circles
Secondary actions on a sleeve: 48px circles of ink-tile with a light-periwinkle icon, hovering one step brighter. Every one has a tooltip and a screen-reader label.

### RSS pill
Beside a show's follow tick, on an RSS plan for a YouTube playlist, channel or podcast of your own, and on Local YouTube for a YouTube playlist or channel: a 48px pill of ink-tile, the RSS glyph in light periwinkle and "RSS" in snow, about 84px wide, so Play, the tick, RSS and refresh share one row on a phone. Once the show has an RSS feed it's tinted (accent at 26%, a light-periwinkle hairline). While its first episode uploads, a ring of that upload's progress takes the glyph's place and its percentage the word's. Its tooltip says "Get RSS feed" or "RSS feed". It opens the RSS feed sheet. Where the action row is under 320px wide (beside the artwork on a smaller Mac window), it's a 48px circle of the glyph alone, tinted and ringed the same, so refresh stays on the row; its tooltip names it.

### YouTube's sign-in
Where YouTube asks the listener to sign in, it's YouTube asking, not the app failing and not something to play: never Play's solid accent, never the danger colour.
- **The card** takes the error's place under a sleeve's buttons, on a page's banner, in Now Playing and in the transcript: an ink-tile with 18px corners and the ink-line hairline, up to 420px wide, all of it one button. A 44px circle of the accent at 26% holds the app's YouTube mark in light periwinkle; beside it "Sign in to YouTube" in snow over why in snow-soft ("It asks you to confirm you’re not a bot."); a chevron ends it, since it leads to Google's page. The Listenjar account's card in Settings is built the same. On paper it's mist, its circle white.
- **The button** is for where the card has no room: the mini player ("Sign in" on a phone), over a video and in Settings. 44px with 14px corners, the same mark and tint, no shadow; on paper mist with an accent-hover label. The mini player's line beside it stays snow-soft.

### RSS feed sheet
White, from the bottom on a phone, a 460px dialog on a wide window; the show's artwork, a title and a line under it head it. What it holds follows the show:
- **No RSS feed yet, on an RSS plan:** "Get an RSS feed for …", what uploads (a channel's 10 newest episodes, a playlist's videos) and that any podcast app can then follow it, the storage used on a meter, then the accent Get RSS feed, 50px tall. The sheet stays open and turns into the next state.
- **First episode uploading:** in a paper box where the link will be, that episode's progress ring, its title and its percentage, then "Its link shows up here once the first episode is up."
- **RSS feed ready:** its sync line with a dot ("Up to date · 23 episodes · 1.6 GB"), the link on paper, the accent Copy RSS feed link (it reads "Copied" for two seconds), then the three Apple Podcasts steps, numbered, which stay on screen while the listener goes to paste.
- Below a line: Keep (a YouTube playlist or channel), Sync now, Add older episodes (when it starts at the latest ones and keeps all that fit), and Remove RSS feed in the danger colour, 48px rows. Keep ends in a mist pill with an accent-hover label and the unfold glyph: "All that fit", or "Latest 5".
- **Keep:** a white sheet of its own over this one, "Episodes to keep", with one paper list of 48px rows between hairlines: Latest 5, 10, 25 and 50, and All that fit, an accent check on the one chosen. Picking closes it. Only when episodes would leave right away it asks first, centred: how many leave, the space that frees, that they still play here from YouTube, and that the link stays the same; Keep latest 5 in accent over a quiet Cancel, both 50px and full width.
- **Local YouTube:** "Listen to … in any podcast app", what RSS 10 GB adds, its prices and hours on mist, and See RSS plans, which opens the plans with only the RSS ones.

### RSS welcome
Right after paying for an RSS plan, once: a sheet that says which plan it is and what it gives, then every YouTube channel and playlist already followed, each with Get RSS feed (a check once it has one), or with none followed, how to get one. Find a YouTube channel goes to Search on YouTube; Done closes it. Local YouTube gets its one-line message instead.

### Free week
Right after Local YouTube's free week starts: a white sheet that says it's on, until which day, and that there's nothing to pay now. A well holds its two dates, Today (follow a YouTube channel) and the last day (it ends by itself, and what keeping it costs). One accent button leads on: Find a YouTube channel, or, when following one is what asked for the plan, Follow and its name. Done closes it. Until the week ends, Settings and the plans say the same words before they sell anything.

### Plan prices
Every plan on the plans sheet leads with its price by the month, as the pricing page does, and says what is billed under it: "$2.50 / month" over "$29.99 billed yearly". Local YouTube reads the same under Monthly and Yearly. The App Store build shows each price as Apple bills it, since Apple wants the billed amount the most prominent.

### Sleeve link
Where the kicker would be, when it leads somewhere: a video's channel, a playlist's owner. Light periwinkle with a chevron, on a tile of its own when hovered or focused.

### Channel tabs
A YouTube channel's Videos, Shorts, Live, Playlists and Releases, under its sleeve: one ink pill with the open tab on an inner pill, scrolling sideways where it doesn't fit. Tabs the channel has nothing in aren't there, and with only Videos there's no pill. Playlists are rows of a 16:9 thumbnail, its badge the count, with a chevron.

### Live
A LIVE tag (a danger dot and the word in an ink tile's pill) where a row's play button would be, and where a video's date and length would be. An upcoming one says Upcoming beside a clock, and when it starts. On a video's sleeve, Open on YouTube takes the play pill's place, its shape and its accent.

### Tab pill and mini player (morph)
The phone's navigation: Listen Now, Library, Search and, always last, Settings, so it's in one place on every page. Up Next is in Now Playing, on every width. Labels follow the text size only as far as each stays on one line in its tab.
- **Unfolded (at rest):** a 64px glass pill, icons over 12px labels. The selected tab sits on an inner pill: ink-tile with light-periwinkle icon and label on dark glass, mist with periwinkle on light glass. When something has played, the mini player rides 8px above the pill as a 56px glass accessory: artwork, title and show, play or pause, skip forward.
- **Folded:** as the finger pushes the content up, the pill folds by the distance it travels, completing over 56px: the selected tab shrinks to a 52px circle at the left, Search to a 52px circle at the right, the other tabs and all labels fade out, and the mini player drops into the space between them as a 52px pill with its artwork, one line of title and play or pause. With nothing playing, only the two circles remain.
- **Unfolding:** the finger pulling the content back down unfolds it at the same rate, anywhere on the page, not only at the top. It doesn't matter how far down the page is: a short pull shows the tabs again.
- **Letting go and flicks:** on release it settles with the finger's speed toward the way it was moving; a flick folds or unfolds it in one go, and momentum scrolling carries on driving it. A finger that stops mid-fold leaves it to settle to the nearer state.
- **Taps:** tapping the folded tab circle, or changing pages, unfolds it on a timed 360ms ease-out-expo, the one timed path, since no finger is moving.
- **Tone:** dark glass over sleeves, Now Playing and every page in dark mode, light glass over paper, swapping at the core's tone speed.
- Tapping the mini player in either state opens Now Playing.
- **Playback stops with Now Playing open:** it closes, from under whatever is over it (an episode's notes), which stays.
- **Nothing loaded, episodes waiting** (queued before anything plays, or left by the sleep timer), on every width: the mini player is the first of them, its artwork and title under "Up Next · 5", with play, which starts it, and no scrubber. A tap or a swipe up opens the list in a paper sheet headed Up Next, since there's no Now Playing to hold it; a tap on an episode there plays it and closes the sheet.

### Mini player to Now Playing (morph)
The mini player becomes Now Playing, not a sheet that covers it. On opening, the accessory's pill grows into the full screen (its corners easing from full to the sheet's 22px, then to the screen's own), its artwork flies to Now Playing's cover, and its title and buttons crossfade into Now Playing's. 420ms, ease-out-expo. Dragging Now Playing down follows the finger and shrinks it back toward the mini player; let go past halfway or on a flick (400px/s, as today) and it lands there, otherwise it springs back open.

### Follow note
Following one show by hand says so in a card over the page, "Following “Discovery”.", with the show's name semibold and an accent button, a bell and "Notify me", 44px tall. The ground is ink-float with a hairline and 16px corners, in both modes, 12px from the phone's edges and 10px above whatever floats at the page's foot: the mini player, or the tabs with nothing playing. On a wide window it's in the middle of the page beside the sidebar, 480px at the widest. Text larger than the button's row has room for puts the button under the words, as wide as the card. It goes by itself after 8 seconds (with a screen reader on, once it's dismissed); taken up, "We’ll tell you when “Discovery” has a new episode." takes its place for 4, its last four words always on one line. A show that notifies already, can't, or is followed in a browser gets the words alone, in the bar every other note is.

### System bars
The status bar and Android's navigation bar have no colour of their own, on every version: every page and sheet runs on under them, to the screen's edges, and pads its start and end by them so its first and last lines clear them. Never a page cut off at them (a `SafeArea` around a scroll view). Their icons are light over ink, dark mode's pages with it, and dark over paper, and it's the ground that says so (`bars` in theme.dart): the ink surface, the sleeve, the paper page, the tab bar, the sheet. No page sets them by hand.

### Now Playing
Narrow, it fills the screen edge to edge, as a sleeve does: its page runs on under the status bar, its top bar and the home indicator, and pads its start and end by them, so the player stays clear of them in the first screenful and the last line scrolls clear. The status bar is light.
- **Top bar:** the top inset plus 52px, bare icons on ink. Close at its start; an episode with video's Video and Audio tabs in its middle, on every width; at its end, Share, then More — matching a sleeve's Share and More pair. Share folds only when there is no room beside More, and appears once in More (never duplicated). Saving a YouTube video to Library or adding it to a podcast of the listener's own lives in More as one row that opens a paper picker sheet. The tabs drop their labels, to two 44px icons, only when More alone wouldn't fit beside them. It holds no title: its icons leave no room for one.
- **Frame:** the cover, or an episode's video ("Video in Now Playing"), 4px under the bar and as wide as the page, no taller than leaves the title, scrubber and controls in the first screenful; the title 16px under it, then 12px to the scrubber.
- **Tabs:** Transcript, Chapters, Show notes and, always last, Up Next, with how many episodes wait after its name (three quarters of the title's size, periwinkle while it's open): titles, the one open in snow, the rest faint, opening where the listener last left them, each 44px tall. The same on both widths: one line, the first title over the words under it, from 20px down to 13.5px, as large as lets all four fit. That size is the same whichever of them an episode has, and the space between them (12–24px) takes up what's left, so on a phone all four run from edge to edge. Only where the smallest don't fit (a tiny phone, very large text) does the line scroll sideways, the open one in sight.
- **Up Next:** how much waits ("5 episodes · 3 h 8 min") with Clear at its end, then the episodes: a drag handle, the 52px artwork, the show and how long it takes over the title (15px, two lines), and ✕. A long show name gives way to the length, which is always in sight; the date isn't there. The handle and ✕ are each 44px. A tap on an episode plays it, since a row has no room for a play button; a right-click or a long press opens its notes, and a swipe to the left removes it. Then what the show playing goes on to ("After those, from …"), unless it's waiting there already. Empty, it says how episodes get there.
- **Tabs (narrow):** 8px under the controls. Brought up to the strip, they pin under it and join its glass, its hairline moving to their foot; a tab chosen there starts under them. The transcript is as tall as the strip and the tabs leave of the screen and scrolls on its own: a drag up on the words folds the page first, then scrolls them; down, they scroll back to their start, then the page unfolds; following what's said moves only the words. The chapters, the notes and Up Next scroll with the page.
- **Strip (morph):** pushed up, the frame shrinks with the finger into a strip pinned under the bar: the frame 64px tall at the page's start, then 12px to the title (700, 15px, -0.02em, two lines while the text size leaves room) and the show under it, and the 44px play at the end. The frame only ever scales, so nothing in it is asked for again. Once the page passes under the strip, the bar and strip turn to one dark glass (from alpha 0, the Opaque Fade Rule) over its first 20px, with the hairline along the bottom, and the strip's title and play fade in as the page's title passes under it (the Title Passes Through Rule). A tap on the strip takes the page back to the top (420ms, ease-out-expo; instant with reduced motion); pulled down, the frame grows back with the finger. So the picture stays in view through the tabs.

### Video in Now Playing
An episode with video has one 16:9 frame on both tabs, with the cover's 24px corners and shadow: its picture on Video, its cover on Audio, so switching never moves anything on the page. What's in the frame shows whole, never cropped: a square cover sits in its middle, as tall as it, on Video on black and on Audio on the page's ink; a picture of another shape sits in it on black. The layout is the episode's, not the tab's: the player's column takes two thirds of a wide window (8:4 against the notes) for an episode with video on either tab, the frame no taller than leaves the title, scrubber and controls in the first screenful.
- **Tabs:** Video and Audio as one ink-tile pill, like Search's source switch: icon and label, the chosen one snow on a thumb of white at 12% that slides between them (300ms, ease-out-expo; instant with reduced motion), the other soft; just the icons where the bar has no room for labels ("Now Playing"). Centred in the top bar, on every width; not there at all for an episode without video. Switching never interrupts the sound.
- **Frame:** a mouse's click plays or pauses, two go full screen. The pointer over it, or a tap, brings up one dark-glass pill at its bottom right (a tap's is gone 3 seconds later): how sharp it is (a menu: Auto, or any resolution) and full screen.
- **On its way, or refused:** the cover stays in the frame until the first picture, which fades in over it (200ms); a wait long enough to notice gets a small spinner. A picture that doesn't come says so on a small dark-glass notice over the cover, with Try again; the player goes on as ever.
- **Full screen:** black, nothing but the picture. The pointer or a tap brings up the controls over black scrims at the top and bottom, which fade after 3 seconds of rest (not while paused or choosing), and the pointer with them. F and Esc, the window's own button, or back leave it.
  - **On a computer:** the title at the top; at the bottom the scrubber, then one row of speed, transport, sharpness and leaving.
  - **On a phone or tablet:** it stays as the device is held and turns as it turns (a wide video upright is a band across the middle until the phone is turned), within the system's rotation lock. The title is at the top; back, play and forward sit in the middle of the picture, which dims to 65% under them; at the very bottom the bar, under one row of the time ("12:04 / 48:10", then the chapter), speed and sharpness as plain words, and leaving. Every target is 44 points at least. Speed or sharpness opens its choices as one strip of 44-point chips over that row (wrapping where it's narrow, since a menu doesn't fit a phone held sideways), the transport fading out of its way; a choice, its button again or a tap elsewhere closes it.
  - **Swipe down (upright only):** the picture follows the finger in any direction, shrinking to 60% as it goes down, its corners rounding to the frame's, and the black thins to show Now Playing under it. Let go heading down faster than 400px/s, or past a fifth of the screen, and it lands in Now Playing's frame with the finger's speed, on a spring with no overshoot, and full screen is gone; otherwise it springs back. From the moment the finger takes it, the frame shows the cover, so the picture comes home to an empty frame.
- **Mini player:** once Now Playing has shown a picture, the mini player shows it too in place of the artwork, until playback stops.

### Jumps on the seek bar
Skipping back or forward says how far on every seek bar in sight, whatever it was done with: the buttons, keys, headphones or the lock screen ([jump_pill.dart](packages/desktop/lib/jump_pill.dart)).
- **Pill:** white, 20px tall, 12px ink text at 600 in tabular figures, over the bar's head and never past the bar's ends. It grows out of the head and goes back into it (150ms, ease-out-expo; instant with reduced motion).
- **What it says:** the jumps made in a row, added up, back ones taken off: "+30", then "+1:00", then "+45". Seconds up to 59, then minutes and seconds, and "0" back where they began. It counts how far the episode moved, so it stops at the start and the end. 1.2 seconds after the last jump it's gone, and the next one counts anew; dragging the bar, a chapter or another episode ends it at once.
- **Mini player:** the line thickens as it does under a pointer, and the pill sits on the middle of it, 7px past the bar's bottom edge, clear of the buttons.
- **Full screen with the controls away:** the scrubber comes up alone, where it is among the controls, for as long as the pill is there, and captions rise out of its way.
- **Digits:** in Now Playing and full screen, 0 to 9, the number pad's too, go to that many tenths of the episode, as on YouTube: 0 to its start, 5 to its middle. Each goes there as a click on the bar does, with no pill: how far it was means nothing. In full screen with the controls away, the scrubber comes up for as long as after a skip.

### Transcript
An episode's words, lit as they're said, the way Apple Podcasts reads along, in the app's ink. Free for every episode that has one: its feed's (`podcast:transcript`), YouTube's captions, and on a Mac Apple Podcasts', lined up with the ads this copy has.
- **Where:** wide, a tab before Chapters and Show notes beside the player, the tabs as titles on top (the one open in snow, the rest faint); the panel opens where the listener last left it, so a reader stays in the transcript from one episode to the next. With chapters, the chapter playing sits over the words in a 52px bar (snow at 8%, 12px corners: its title, "Chapter 3 of 10", a menu of them all). Narrow, the same tab under the controls ("Now Playing", Tabs): the chapter bar with the round search and globe beside it, then the words, 24px from the edges, filling the screen under the strip and the tabs once the page has folded.
- **Words:** the app's own face, 600, 21px, 1.42, on the ink itself with no card, at most 30 ems wide, fading out at the top (56px) and bottom (72px). The paragraph being said eases up over 450ms: its words snow as they're said, each filling in over at most a third of a second, the rest of it at 62%; every other paragraph at 40%. A transcript timed by line lights its line whole. A pointer over a paragraph lays white at 7% under it (14px corners): a click plays from the word under it. Untimed, it reads in snow, with a line saying it can't follow; while what plays isn't in it (an ad Apple's copy hasn't), a line says so.
- **Following:** opened, it starts where it's being said; each new line being said glides to 30% from the top (650ms, ease-in-out). A scroll of the listener's stops it; a dark-glass Follow pill at the bottom, its arrow pointing to where the words are, brings it back. A tap on a word plays from it, and follows.
- **Search:** ⌘F (Ctrl+F) or the bar's search opens a pill field with "3 of 12", previous and next (Return, Shift+Return), every match on light periwinkle at 28% and the one gone to on periwinkle; Esc closes it.
- **Choosing:** a quiet line names the transcript shown and where it's from ("English (US) · Apple Podcasts"), the round search button at its end; with more than one, a round globe button is a menu of them.
- **Quotes:** selected words copy, or Share quote sends them with the episode's link at their moment.
- **Captions:** over a video, in its frame and full screen, the line being said in white on black at 72%, centred near the bottom and rising out of the controls' way. Off until the listener turns them on (the captions button beside sharpness, or C), and kept so.

### Artwork flight (morph)
When a show or episode opens from a list or a shelf, its artwork flies from there into the sleeve hero, its corners easing to none, while the page arrives under it; going back flies it home. 420ms, ease-out-expo, and on an edge-swipe back it follows the finger (`Hero` with `transitionOnUserGestures`). Every section's navigator gets its own hero controller for this; the shell currently turns heroes off.

### Cover to sleeve (morph)
A show opened from Library, as a cover or a row, grows out of its cover: the cover is the sleeve's own artwork, scaled down (the full-width hero on a phone, the square beside the title on a wide window). The page grows from the cover, the artwork's square widening to the window and its corners easing from the cover's own (18px, or 12px on a phone's wall and in a row) to none, the tile's cover fading into the artwork on the way; the tile stays empty while its page is up, since the page is it, moved. 420ms, ease-out-expo (a tap: the one timed path); Back (the button, ⌘[, Android's back) closes it the same way into the tile.
- **Taking it back:** a swipe toward the back anywhere on the page (on a touch screen, with two fingers on a trackpad, or dragged with a mouse), or a drag down once its content is at the top (on a touch screen or with a mouse), takes the whole page under the finger. Scrolling down with two fingers on a trackpad never does: it only scrolls the content. It moves with the finger in any direction and shrinks as it travels, to 70% at most, about the point the finger took it by; its corners round to 40px and the page behind lightens as it goes. A pull brought back up above where it began hands the finger back to the content, which scrolls on.
- **Letting go:** heading away faster than 350px/s, or let go more than 28% of the window's short side out, it flies home into the tile with the finger's speed, on a spring with no overshoot; otherwise it springs back.

### Sidebar (glass)
Wide windows only; an iPhone Duo's has the shows alone (Layout). A glass panel 216px wide until the listener makes it wider or narrower, inset 10px from the window's top, left and bottom edges, with 18px corners and a hairline; it floats over the page rather than standing beside it, so there is no seam between two grounds.
- **Tone follows the page.** Light glass (white at 72%, the paper hairline, a faint shadow) over paper; dark glass (ink at 45%, the ink hairline, a deeper shadow) over a sleeve, so its glow shows through, and over every page in dark mode. Pages say which they are while in front (`Shown` in shell.dart); the panel crossfades over 300ms (instantly with reduced motion).
- **Width.** Its right edge drags it from 180px to 400px, under a resize cursor; double-clicked, it's 216px again. The page beside it keeps at least the 544px it has in the narrowest wide window, so a narrow window shows less of a wide sidebar, and all of it once widened. The edge stays under the pointer, and the width is kept on this device. At rest there's no handle: hover or a drag shows a 4×36px pill in the faint colour, just past the panel, in the page's gutter.
- **Top.** On macOS the window buttons sit in the panel's top, which is also the window's handle; elsewhere a 20px mark. No large logo.
- **Rows.** 34px rows with 10px corners: an 18px icon (or the show's artwork at 22px with 5px corners) and a 13.5px label in the primary colour, weight 500. The row in front gets a soft held pill (ink at 7% on paper, white at 12% on ink), weight 600 and a periwinkle icon; hover is half that pill. No white tile, no shadow. The count (Downloads) is a plain tabular number in the faint colour, never a chip.
- **Following.** Under the sections, a quiet "Following" label and every followed show by its artwork. A row opens its show the way a section opens: in place of the page in front, on no stack, so there's no Back and no section stays lit. A show opened from inside a section (Library's grid, search) is that section's page: it takes the pill, and its section keeps only its periwinkle icon, so one row is ever held.
- **Rows replace, never stack.** Picking a sidebar row swaps the middle of the window; it never pushes a page. Picking the row already in front goes back to its first page.
- **Keyboard.** ⌥↑ and ⌥↓ (Alt elsewhere) open the row above or below, sections, shows and Settings alike, around the ends and from a text field too. The list scrolls just enough to show the row, at once.
- **Settings** is the panel's last row.

### Paper pages
Home, Library, Search, Downloads and Settings keep the core's paper surfaces, panels and rows (their ink ones in dark mode), with two changes: artwork leads wherever a show appears (shelves of 160px squares; 56px in rows), and a page's large title at the top folds into the [title bar](#paper-title-bar) on scroll, the same way a sleeve does.
- **Title actions on a phone:** at most two icons beside the large title, held together in one 44px white pill with the paper hairline; the rest go in its More menu. Library's pill is New podcast and More, and More holds the way to Downloads (counting downloads under way, as the sidebar does), then Library's View and Sort by. Importing and exporting shows (OPML) and writing to support live in Settings, a tab of its own. Wide windows reach Downloads and Settings through the sidebar, so Library keeps its labelled New podcast button there, with a More of its own holding View and Sort by.
- **A card's buttons** (`CardActions`): the accent one first. Side by side where there's room for both; on a phone one under another, 12px apart, each as wide as the card and 50px tall like a sheet's, the label in the middle. Never a ragged stack of buttons as wide as their words.
- **An update is a card, on Listen Now, Library and Settings alike,** under the title: a mist notice, so nobody has to look for it. On Android a version that's out ("Listenjar 0.3.31 is out", the version they have and the download's size, Update) stays there once its dialog is answered Not now, until it's installed or skipped; while it downloads, the same card says how far it is, with Stop. Everywhere, one that waits for a restart says so, with Restart to update where the app can start itself again. One card at a time, the version that's out first. Its button is 44px on a phone.
- **Settings is a short list, not one long page.** At the top, the Listenjar account is a card in a panel of its own: the listener's 48px picture, name and plan with how much of its storage is used (that line in the danger colour once full); signed out, a mist circle with a person, "Sign in or create an account" and what that's for. Under it, two panels of rows, each a 20px icon, the part's name, what it's set to now in the soft colour at the row's end where one thing says it, and a chevron: Playback (the speed), Downloads (the space downloads take), Notifications (how many shows have them on; not in a browser), Appearance (System, Light or Dark), Import and export, YouTube account (Signed in, or Signed out by YouTube; not in a browser, which can't sign in); then Updates (the version, where the app updates itself) and Privacy ("Sharing usage" while it is). A value with no room beside its name goes under it, so a large text size wraps rows instead of cutting them. Last, support's panel acts at once rather than opening a page: Email support (the mail app, with Copy address) and Save a diagnostic log.
- **Each part is a page of its own,** pushed over the list on every window size; a wide window never puts the list beside it. Its back button says Settings, and in a browser it has its own address (`/settings/playback`). The card opens the Listenjar account: [making an account or coming back](#making-an-account-and-coming-back) while nobody is signed in, otherwise the account. Every Sign in elsewhere in the app, and coming back from Google, opens that page straight over the list; Settings… in the Mac's menu opens Settings as it was left. Storage opens from the Downloads page in Settings and from the Downloads section, its back saying Downloads either way.
- **The Listenjar account** is one short page: who it is with the plan and its storage, a panel for the plan (Make room, Manage plan, Sync now), and a panel for the account itself (Sign-in methods, Sign out…, Delete account… in the danger colour).
- **Sign-in methods** is a page over the account's, its back saying Account (`/settings/account/sign-in-methods`): one panel with a part each for passkeys, Apple, Google and the password, and under each what's connected, in a mist box with Remove at its end. Remove asks in the same box, Remove and Cancel under the name, and only then lets go. Connecting Google or Apple in a browser comes back to this page.
- **Notifications** starts with what the switches do and when Listenjar looks for new episodes, in the soft colour, then one panel of the shows, each a 48px cover, its name over two lines at most and a switch; the whole row switches. The shows that are on as the page opens come first, and none moves while it's open. Where the system holds them back, a row with the alert glyph above the shows says so and leads to its settings.

### Paper title bar
What every paper page has at its top (`PageBody` in shell.dart draws it: a page says its title and what the page under it is called, and draws neither itself).
- **Back is always in sight.** It stays at the bar's start however far the page is scrolled, says what the page under it is called, and is 44px tall, its arrow on the line the large title starts at. A section's first page has none.
- **At rest it's clear:** the large title sits under Back, or, with no Back, up in the bar's own place. As content goes under it the light glass (dark glass in dark mode) fades in over 16px of travel with the hairline along its bottom, and as the large title goes, the bar title fades in at the middle over 20px. Both follow the finger, and take no time of their own.
- **From the sidebar's edge:** in a wide window the bar starts where the sidebar ends, so glass never sits on glass.
- Height: the top inset plus 58px on a phone, 68px in a wide window. Its words grow with the text size up to 1.5×; the large title grows all the way. What the page scrolls to by itself (a focused field) stops clear of it.
- **Opening a page** looks the same from everywhere. On a phone or a tablet it slides in as the system's own pages do, and iOS's edge swipe or Android's back takes it away. In a window on a computer, a browser's too, it fades in over 220ms from 3% to the right, and out over 160ms, inside the page's own place: a page sliding across the window would smear through the sidebar's glass.

### Making an account, and coming back
One question at a time: which way in, then, only for an email, the email and its password.
- **The page** has no card and no title bar: one column, 400px at most, everything on its one left edge, in the middle of a wide page; the back button is in the column, 44px tall. The title is the page's only one, 30px, with a 17px line in the soft colour under it; "Listenjar account" belongs to someone signed in.
- **The ways in** are under the app's icon (60px): Continue with Google, Continue with Apple, Continue with email, 50px tall with 14px corners, 12px apart, all one size and in sight without scrolling. Google comes first on every platform, as most listeners take it. Google and Apple are ink (snow on ink), email a white tile with the hairline.
- **"Create your account"** on a device nobody has signed in on, with what an account is for and See plans; the free week is said only where the plans say it (`hasFreeWeek`). **"Welcome back"** where someone has, or once their session ends: it adds Use a passkey, and "Last used" sits on the way they took. The link at the end of the page, above the tab bar on a phone, switches between the two.
- **The small print** is one paragraph under the buttons of both, as Google and Apple make accounts from either.
- **With an email** is a page over that one, Back returning to it: the fields under their labels, the email with the focus, one accent button, and what happens next under it. Its own link switches between making an account and signing in, and what's typed stays. "Check your email" and a new password's link are drawn the same way: the address on a line of its own, the one next step, then the rest in small print.
- **In the plans sheet** it's a step of the sheet, on ink, with the sheet's own titles and no icon: the same buttons, and Back inside the sheet.
- **Cloudflare's check that a person is there** is part of the email form, and nobody sees it unless Cloudflare wants a press. Then its box is above the button, at its full size (65px, or 140px in under 300px), scrolls into sight, and the button says "Waiting for Cloudflare’s check…". Windows and Linux open it in the browser, and the form says so.

### Listen Now
What the listener plays next: what they're in the middle of, then what's new. Library is where every show is; Listen Now holds only those two.
- **For a new listener,** who follows nothing yet, a white panel leads with YouTube and keeps podcasts in sight: "Play any YouTube video with your screen off", "Your podcasts play here too. It’s free, with no account.", then Search YouTube on the accent with the app's YouTube mark in white, and a quiet Find a podcast. Only the phone's and tablet's app speaks of the screen: a computer that sleeps stops playing, and so may a browser's page, so there the title is "Play YouTube like a podcast".
- **Continue listening:** one row of cards that scrolls sideways, one card per followed show the listener is in the middle of, the show they played last first; the row is gone when it's empty. A show they go through in order keeps its card with the part they're partway through, else the one after the last they finished, for as long as there is one, however old it is: a serial feed, a YouTube playlist, or any show they last played from its page sorted from its first (`Podcast.inOrder`). Any other show keeps its latest half-heard episode for two weeks after they last played it. A video in several shows is one card.
- **A card** is a white panel with 18px corners and the soft shadow, 300px wide, or 84% of the column on a phone so the next card's edge shows. A series leads with its show's artwork, an episode on its own with its own picture, 56px with 12px corners; beside it the show's name in the soft colour and the episode's title over two lines; under them the play pill and More. In a series the show's line ends with which part it is ("Smart Bear Live · 12 of 31"): a long name is cut, the part never is. The cards in the row are as tall as the tallest. Hovered or focused, a card turns mist and its play pill lavender, so the pill keeps its edge; clicked, it opens the episode.
- **The play pill** is mist, 44px tall, its play glyph and label in accent-hover, and says one thing, the time: how long the episode has left ("1 h 22 min left"), or how long it is ("48 min"). The part already played is washed periwinkle from the left, as on the sleeve's Play pill. The time is never cut: at the largest text sizes it shrinks to fit. A pause while it plays, a spinner while it loads. Not the sleeve's filled Play pill: a row of them would shout.
- **More** is the episode's own menu with Remove from Continue listening first: the show leaves the row until they play any of it again, and nothing is marked played.
- **Arrows:** with a pointer, two 44px chevrons beside the heading page the row by as many whole cards as are in sight, so a card starts at its edge (at once with reduced motion); they're there only while some cards are out of sight.
- **New episodes:** the unplayed episodes of followed shows that came out since the listener followed them, or in the two weeks before, newest first, as rows in one panel. Each stays until it's played to its end or marked as played, however long that takes: neither its age, starting it nor having a card takes it away. Started, its row has its progress line and the time left, moving as it plays. A video in several shows is one row. Add all to Up Next queues the first twenty, without the one that's loaded. With none, "You’re all caught up."
- **Playing on:** a part of a show gone through in order plays on into its next part wherever it was started, as a series app plays the next episode; Up Next still plays first.

### Library
The shelf the listener reaches into for a show they already have in mind; what's new from them is Listen Now's job. It has to stay quick to scan at fifty shows, not only at five.
- **View:** Covers or List, chosen in More and kept on the device. How a screen is drawn is chosen on that screen, where the change shows at once, never in Settings.
- **What each show says**, in both views, as Apple's Podcasts does under a cover: the name (up to two lines); what it is and who makes it; what's wrong or under way, if anything; then when its newest episode came out and how many the listener hasn't heard.
  - **What it is** leads the second line, so a podcast never passes for a playlist: YouTube's things start with the app's YouTube mark and a word, "Playlist · Tim Pool Show", "Channel" (a channel is its own maker) or "Video · its channel"; the listener's own podcasts with the podcast glyph and "Your podcast"; every other podcast with the podcast glyph and its author alone, or "Podcast" with none. Glyph and mark are soft, never YouTube's red; a screen reader hears "YouTube playlist", "YouTube channel" and so on.
  - **When and how many:** "Yesterday · 3 new", or "Updated Nov 30" with none (a day of an earlier year as "Oct 2024"). The count is periwinkle at 600, tabular.
  - **What's wrong or under way** ("Couldn’t refresh" in the danger colour, "New videos paused", what an RSS feed's sync is doing) gets a line of its own above when, since a phone's cover has no room for it beside the count; the line goes when it's over.
  - Nothing sits on the cover but an RSS feed's sync progress along its foot.
- **Covers:** a wall of tiles, the lines under each cover. Three across on a phone, at least, with 12px gaps; on a wide window, about a shelf's 160px and three across at least, with 20px gaps.
- **List:** one panel of rows, the cover (56px on a phone, 64px wide) beside the same lines.
- **Sort by:** Newest episode (the default), Name (a leading "The" doesn't count) or Recently followed, in More beside View. The sidebar's Following list keeps the same order.

### Search
- **Source switch:** Podcasts and YouTube as one 44px segmented pill under the field: a paper-deep track, the chosen source on a white thumb (on ink an ink-tile track and white at 12%, as Now Playing's Video and Audio) that slides between them (300ms, ease-out-expo; instant with reduced motion). The chosen source's icon is periwinkle, its label the primary colour; the other is soft. YouTube is drawn as the app's own mark (`YouTubeMark`: a rounded screen with the play triangle cut out), in periwinkle or soft, never YouTube's red.
- **Kind chips:** under the switch once something is typed, gone for a pasted link: Shows and Episodes for Podcasts; All, Videos, Channels and Playlists for YouTube. Quiet 34px pills, 6px apart, pressed over 48px: the chosen one mist with a periwinkle-deep label and no border, the rest the paper itself with a hairline and a soft label, so they never read as a second switch. They scroll sideways where they don't fit. Choosing a source or a kind keeps the query and asks at once. Search opens on the source, and Shows or Episodes, last asked; YouTube starts at All.
- **Episode rows:** the 60px artwork of the episode, its title over two lines, its show, when and how long; below 480px when and how long get a line of their own. The row opens the episode over its show; play sits beside it, a spinner while the show's feed comes.
- **Video rows:** the frame leads, 16:9 with 12px corners: 160px wide, 120px where the row is under 480px. Its length sits on it as a small ink tag (white, tabular figures, 6px corners) at the bottom right; a playlist's tag carries its size, a playing video's turns periwinkle and says Playing. A started video's progress runs along the frame's foot in periwinkle. Below 480px the row itself plays or opens and only an icon stays beside it, the add menu or a playlist's or channel's follow, so titles keep two lines.
- **Channels alone** lead with a 63px avatar and no frame's room around it.
- **Nothing found** names the kind, and offers the other kind or everything on a white button. A search that failed says who didn't answer and offers Try again.
- **Loading** shows rows of the shape that's coming: squares for shows and episodes, frames for videos and playlists, rounds for channels.

## Do's and Don'ts

### Do:
- **Do** open every show and episode page on its artwork, full-bleed on a phone, fading into ink lit by its glow.
- **Do** drive every fold by the finger's motion: move with its travel while it's down, settle with its release speed when it lets go, and reverse the instant it does.
- **Do** move one object between places (artwork into the hero, the mini player into Now Playing) instead of crossfading two copies.
- **Do** keep periwinkle as the only action colour on every sleeve; the artwork's colour is ground only.
- **Do** keep the OS's own back gesture, safe areas, status bar style and the user's text size working on every page.
- **Do** keep every glass control at least 44px, with a screen-reader label and a tooltip.
- **Do** turn flights into a 150ms crossfade when the system's reduce-motion setting is on, and let folds settle without overshoot; folds still follow the finger, since the listener is moving them.

### Don't:
- **Don't** stand the sidebar beside the page as a slab of its own ground, or mark its selection with a white tile and shadow: it floats over the page as glass, and selection is a held pill.
- **Don't** put glass on glass, or blur anything that isn't floating chrome.
- **Don't** tint the ground, panels, buttons, chips, progress or text with a show's colour; it's light, not paint.
- **Don't** put a box, a frosted panel or a blurred copy of the artwork behind the header; the glow is the backdrop.
- **Don't** show a podcast without its artwork, or draw a sleeve hero smaller than the screen's width on a phone.
- **Don't** put the title in two places at full strength: the bar title waits until the sleeve title is passing under it.
- **Don't** fold chrome by where the page is or on a timer; a fold that fires after crossing a threshold, then plays by itself, is the thing to avoid.
- **Don't** make the app look different per OS: one design everywhere, with each OS's conventions (gestures, menus, media controls) underneath.
