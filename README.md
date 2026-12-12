# Listenjar

A podcast player for Mac, Windows, Linux, Android, iPhone and iPad, from [listenjar.com](https://listenjar.com).
Free, and you don't need an account.

![A show's page in Listenjar on a Mac: Planet Money's artwork glowing green behind its episodes, the shows you follow in the sidebar, and the mini player at the bottom](resources/screenshot.webp)

## Get it

- **Mac, Windows, Linux and Android:** download it from the [latest release](https://github.com/listenjar/app/releases/latest).
  - Mac: the `.dmg`.
  - Windows: the `x64` installer for most PCs, the `arm64` one for Windows on Arm (no video there
    yet: the `x64` one has it).
  - Linux: the `x64` `.tar.gz` for most PCs, the `arm64` one for Arm. It needs mpv's library to play: `libmpv2` on Debian and Ubuntu,
    `mpv-libs` on Fedora, `mpv` on Arch.
  - Android: the `arm64-v8a` APK for most phones.
- **iPhone and iPad:** join the beta on [TestFlight](https://testflight.apple.com/join/HHHDHV2a).

On Mac, Windows and Android the app updates itself; on iPhone and iPad, TestFlight does. Small fixes
arrive by themselves on all of them, and on x64 Linux.

## What it does

- **Any podcast.** Search Apple's podcast directory and its charts, or paste a show's RSS link.
  Bring your shows over from another app with an OPML file, and take them with you the same way.
- **Your shows at a glance.** Each show's page leads with its artwork, lit by its own colours,
  and on a computer the shows you follow sit in the sidebar, a click away.
- **Listening.** Up Next, playback speed, a sleep timer, and skipping back and forward. Your
  keyboard's media keys, your headphones' buttons and the lock screen control it too.
- **Video.** Video podcasts and YouTube videos play with their picture, in Now Playing, full screen or
  the mini player, as sharp as your screen and network allow. Each show remembers whether you watch or
  listen; close the window or lock your phone, and the sound plays on.
- **Downloads.** Download episodes to listen offline, with their video if you like. See which shows take the most space, cap
  downloads at a size you pick, and have finished episodes deleted on their own.
- **YouTube videos as episodes.** Paste a YouTube video's link and it plays like any episode.
  Go on to its channel, with its videos, Shorts, live streams, playlists and podcasts. Channels and
  playlists open at once, to play from; downloading from YouTube, and following
  and queueing channels and playlists, take a plan.
- **Share to it.** Share a YouTube or podcast link to Listenjar from another app and it opens
  there. On Android, turn on "Open supported links" in the app's settings for YouTube links to
  open in Listenjar.

## Listenjar Cloud

Sign in to turn YouTube playlists and channels, or any videos you gather, into podcasts of your
own. Listenjar hosts them as podcast feeds, so new episodes reach the app and any other podcast
app you use. The [paid plans](https://listenjar.com) pay for their storage.

## Privacy

The app fetches each show's feed and episodes from the show's own host, searches Apple's podcast
directory and YouTube, and talks to Listenjar when you're signed in. The releases from listenjar.com
also count use, on Listenjar's own server: that the app was opened and something played, under a
random ID of the install. Never what: no titles, links or searches. They ask first where the law wants
a yes (the EU, the EEA and the UK), and Settings → Share usage turns it off anywhere and deletes what
was sent ([what we count](https://listenjar.com/privacy#use)). They also tell Listenjar
when something goes wrong, whatever that switch says: the kind of error and where in the code, with
links, IDs, file names and titles removed and no ID of you or the install. They get small fixes from
[Shorebird](https://shorebird.dev/privacy), which sees a random ID of the install, its version and
platform, and whether each fix works. Builds from source do none of it. No ads or other trackers. A log of what the app did lately stays on your device, and leaves it only if you save it from
Settings and send it to someone.

## Support

Write to [hello@listenjar.com](mailto:hello@listenjar.com), or from the app: Settings → Email support.

## For developers

How to build, run and release it is in [DEVELOPMENT.md](DEVELOPMENT.md). The app is open source
under the [Mozilla Public License 2.0](LICENSE): anyone may use, change and share it, and
changes to its files stay open under the same license.
