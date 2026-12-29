# Listenjar

A free, open-source podcast and YouTube audio player for iPhone and iPad (iOS), Android, Mac,
Windows, and Linux, from [listenjar.com](https://listenjar.com). Listen to podcasts, lectures, and
[YouTube audiobooks](https://listenjar.com/youtube-audiobooks) with audio-only
[background playback](https://listenjar.com/youtube-background-play) — free, with no account.

Like NewPipe, but [on iPhone too](https://listenjar.com/newpipe-for-iphone).

![A show's page in Listenjar on a Mac: Planet Money's artwork glowing green behind its episodes, the shows you follow in the sidebar, and the mini player at the bottom](resources/screenshot.webp)

## Get it

- **Mac, Windows, Linux and Android:** download it from the [latest release](https://github.com/listenjar/app/releases/latest).
  - Mac: the `.dmg`.
  - Windows: the `x64` installer for most PCs, the `arm64` one for Windows on Arm (no video there
    yet: the `x64` one has it).
  - Linux: the `x64` `.tar.gz` for most PCs, the `arm64` one for Arm. Most desktops have the
    sound and video libraries it needs. If yours doesn't: `sudo apt install libpulse0 libasound2t64 libva-drm2 libva-wayland2 libegl1`
    on Debian and Ubuntu, `sudo dnf install pulseaudio-libs alsa-lib libva libglvnd-egl` on Fedora,
    `sudo pacman -S libpulse alsa-lib libva libglvnd` on Arch.
  - Android: the `arm64-v8a` APK for most phones.
- **iPhone and iPad (iOS):** join the open beta on [TestFlight](https://testflight.apple.com/join/HHHDHV2a) (no computer or sideloading).
- **Web:** use it in a browser at [app.listenjar.com](https://app.listenjar.com).

On Mac, Windows and Android the app updates itself; on iPhone and iPad, TestFlight does. Small fixes
arrive by themselves on all of them, and on x64 Linux.

## What it does

- **Any podcast.** Search Apple's podcast directory and its charts, or paste a show's RSS link.
  Bring your shows over from another app with an OPML file, and take them with you the same way,
  your Listenjar RSS feeds included.
- **Your shows at a glance.** Each show's page leads with its artwork, lit by its own colours,
  and on a computer the shows you follow sit in the sidebar, a click away.
- **Listening.** Up Next, chapters, searchable captions, exact-second resume, variable playback
  speed, a fade-out [sleep timer](https://listenjar.com/youtube-sleep-timer), and skipping back and
  forward. Your keyboard's media keys, your headphones' buttons and the lock screen control it too.
- **Notifications you choose.** Turn them on for the shows you never want to miss, and the rest of
  your library stays quiet.
- **Audio-only & background playback.** Video podcasts and YouTube videos play with their picture
  in Now Playing, full screen or the mini player, or in
  [audio-only mode](https://listenjar.com/youtube-audio-only). Each show remembers whether you
  watch or listen; close the window, switch apps, or lock your phone, and background playback keeps
  going.
- **Downloads.** Download podcast episodes to listen offline, with their video if you like. See
  which shows take the most space, cap downloads at a size you pick, and have finished episodes
  deleted on their own.
- **YouTube audiobooks, lectures & channels as episodes.** Paste or share any YouTube video's link
  and it plays like a podcast episode, remembering your exact spot across multi-hour
  [YouTube audiobooks](https://listenjar.com/youtube-audiobooks). Go on to its channel, with its
  videos, Shorts, live streams, playlists and podcasts. Channels and playlists open at once to play
  from; following and queueing whole channels and playlists, and offline downloads from YouTube,
  take a plan.
- **Share to it.** Share a YouTube or podcast link to Listenjar from another app and it opens
  there. On Android, turn on "Open supported links" in the app's settings for YouTube links to
  open in Listenjar.

## Listenjar RSS

Sign in to turn YouTube playlists and channels, or any videos you gather, into
[podcasts of your own](https://listenjar.com/youtube-to-podcast). Listenjar hosts them as
audio-only podcast RSS feeds, so new episodes reach the app and any other podcast app you use. The
[paid plans](https://listenjar.com/pricing) pay for their storage.

## Privacy

The app fetches each show's RSS feed and episodes from the show's own host, searches Apple's podcast
directory and YouTube, and talks to Listenjar when you're signed in. On iPhone and iPad, if you have RSS
feeds made from YouTube, Listenjar's server looks for new videos and has Apple wake the app for them: it
keeps the address Apple gives it for that, and your time zone, until you sign out. If you sign in to YouTube, which
it asks of some people to show that they're not a bot, you do so on Google's own page: that sign-in stays
on your device and goes only to YouTube and Google. The releases from listenjar.com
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

Want to help? Start with [CONTRIBUTING.md](CONTRIBUTING.md). How to build, run and release it is in
[DEVELOPMENT.md](DEVELOPMENT.md). The app is open source under the [Mozilla Public License
2.0](LICENSE): anyone may use, change and share it, and changes to its files stay open under the
same license.
