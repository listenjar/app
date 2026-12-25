# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

People who listen to YouTube more than they watch it: interviews, lectures, explainers, audiobooks
posted as video, other people's channels, heard with the screen off, and now and then looked at. Most of them also follow
podcasts, and want both in one player, free and without an account.

## Product Purpose

The Listenjar app is the podcast app for YouTube lovers: any YouTube video plays as an episode,
with the screen off, at any speed and from where you stopped. It is a complete podcast
player too, video podcasts among them: follow any RSS feed or a show from the directory,
refresh, download for offline, Up Next, playback speed, a sleep timer, and the system's media
controls and headphone buttons. All of it, single YouTube videos included, is free and needs no
account, except that nothing from YouTube downloads on Free: only podcasts do.

Every video has its picture: YouTube's, and what a podcast's feed carries. Now Playing opens on it,
with a Video and an Audio tab that each show remembers. Sound comes first: nobody looking (the window
closed, the phone locked) means audio, and the sound never waits for the picture. A video downloads
as audio unless asked for with its picture; watching and downloading follow the same plans as
listening. YouTube's video streams to the device or downloads to it and stays there: it never
reaches Listenjar's storage or any feed.

A YouTube link opens the page of what it names, and the listener goes on from there as on YouTube: a
video to its channel, a channel to its Videos, Shorts, Live, Playlists (its podcasts first) and
Releases, a playlist to its videos and its channel. A video is a podcast of its own single episode:
it can be kept, and nothing of it syncs; not kept, it's forgotten after a day. A video has one place,
one played state and one download, wherever it's opened from. Live streams open too, and play on
YouTube until they've ended. Following a channel brings its videos and finished lives, not its Shorts.

A YouTube playlist or channel opens at once, for anyone, with its videos listed as they scroll.
A playlist keeps the order it has on YouTube, but for Popular: this is a podcast app, so a playlist
YouTube sorts by views lists newest first.
Free plays its episodes one at a time, saying so before each starts; queueing them, playing on
from one to the next, following and downloading take a plan. The same goes for what was followed,
and the listener's own podcasts, once a plan ends: what is already downloaded or queued stays.

Free stays 100% on the device: nothing is uploaded, so nothing a listener adds ever expires.
Paying makes the player YouTube-charged. A paid plan adds YouTube playlists and channels,
followed like any show, YouTube downloads, and podcasts of the listener's own: YouTube videos they
gather under their own name and artwork. A show's videos list at once and stream from YouTube. On
every paid plan the library syncs between the listener's devices: the shows they follow, YouTube
playlists and channels too, and where they are in each episode; what plays and Up Next are each
device's own.

- Local YouTube: that's all. Podcasts of the listener's own stay on the device they were made on.
  A followed YouTube show's page still has RSS, which says what an RSS plan adds and costs.
- Listenjar RSS (RSS 10 GB or RSS 100 GB): podcasts of the listener's own come to every device
  too, and the listener can get a show an RSS feed, asked when they follow it or make it, or later
  from its page (in code, the show goes in their Cloud). The devices upload each of its videos'
  audio to Listenjar, the whole show, for an RSS feed in any podcast app. It stays the same show
  in the app. Removing its RSS feed leaves it followed, streaming from YouTube; unfollowing
  removes it too. The
  plan's storage pays for the audio, counted per listener as if nobody else had any of it.

One RSS feed per YouTube playlist or channel serves every listener who has one for it, with
the same link whenever it comes back. Every signed-in listener plays Listenjar's stored copy of a
video before YouTube's, so the more paying listeners there are, the more plays come from
Listenjar's own storage.

Shows, episodes and stored audio all match by source URL, rewritten to one canonical form per
source (YouTube's short and mobile links become its watch link), so another source than YouTube
fits the same way.

Success: a listener who came for a podcast player stays for one that is quiet, fast and
complete; a Listenjar RSS listener sets their RSS feeds up once and forgets them.

## Positioning

The podcast app for YouTube lovers, not another general podcast app: any video plays free, and
whole YouTube channels (Local YouTube) and RSS feeds for any podcast app (Listenjar RSS) are what people pay
for. Downloads from
YouTube happen on the listener's own device, not on a server. The app is
open source; it counts use, never what anyone listens to, and asks
first where the law wants that; it reports its own errors, which say nothing of anyone. It asks Shorebird for its own patches.

## Operating Context

- Phones, in a pocket or on a lock screen, and computers, beside other work: most listening is
  away from the window, through the system's media controls and headphones.
- Its counterpart is the Listenjar website (listenjar.com), where listeners also manage feeds.
- Talks to each podcast's host, Apple's podcast directory, YouTube (signed in only for a listener who
  signs in to it, where it plays a video no other way), and the API in
  [public.yaml](public.yaml) (`https://api.listenjar.com`) only when signed in.

## Capabilities and Constraints

- Ships on macOS, Windows, Linux, Android and iOS.
- A Flutter app: one Dart codebase drawn by Flutter on every OS. No HTML, and no webview but
  for pages that are someone else's to draw: Google's sign-in to YouTube and Cloudflare's human check. One design language everywhere. Preview it by running the native app
  (`moon run app:dev`).
- `adaptive` above routes design work to the native, source-based reviews instead of browser
  tooling. It does not mean the design changes per OS, and there is no SwiftUI, UIKit or Compose
  here: apply iOS/Android guidance only where it is about platform conventions (shortcuts, menus,
  windows, media controls).
- Behaves like the best open-source podcast players (AntennaPod): the same directory, feed
  handling and defaults, unless there is a reason to differ.

## Brand Commitments

- Name: Listenjar. Logo: [resources/icon.svg](resources/icon.svg) (with `icon.png`), the app icon that ships.
- Visual reference named by the user: [mave.digital](https://mave.digital/). New visual work takes its
  direction from it. Take its feel and structure, not its brand: no copying its name, logo, illustrations
  or copy.

## Evidence on Hand

None yet: no testimonials, reviews or usage numbers. Do not invent them.

## Product Principles

1. A complete podcast player, free: nothing a classic player does sits behind an account.
2. Listening comes first: the player is one press away on every screen, and the system's controls
   work everywhere.
3. Say plainly what happens on the listener's device: what it downloads, where, and that it
   deletes it.
4. Nothing leaves the device except requests to podcast hosts, Apple's directory and YouTube, and,
   signed in, uploads to Listenjar.
