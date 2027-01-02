# Developing Listenjar

How the [Listenjar](https://listenjar.com) app is built, run and released. For what it does, see
the [README](README.md).

It talks to the Listenjar API described in [public.yaml](public.yaml) (OpenAPI 3.2), through
a Dart client that [oasmith](https://github.com/responsibleapi/oasmith) generates into the
Git-ignored `packages/desktop/lib/backend`.

## Layout

A [pub workspace](https://dart.dev/tools/pub/workspaces) ([pubspec.yaml](pubspec.yaml)):

| Path | What |
| --- | --- |
| [packages/desktop](packages/desktop) | The Flutter app |
| [packages/youtubei](packages/youtubei) | [listenbox/YouTube.js](https://github.com/listenbox/YouTube.js) in embedded QuickJS, for Dart |
| [packages/passkeys_darwin](packages/passkeys_darwin) | pub.dev's passkeys_darwin, with one change: its errors say the whole of what Apple said |
| [packages/youtubejs](packages/youtubejs) | Git submodule of the YouTube.js fork (`master`), which youtubei bundles |

The app ships the bundle built from the pinned fork, and every push to the fork's `master`
reaches listeners without an app release: the fork's Bundle release workflow publishes a signed
`bundle-v<ABI>.<N>` release, and [youtubejs_updates.dart](packages/desktop/lib/youtubejs_updates.dart)
lists those tags every ten seconds (Git's ref listing, which has no hourly limit), verifies the
manifest against the pinned Ed25519 key, the ABI and the bundle's digest, keeps it in
`youtubejs/` in the app's support directory and starts the next YouTube session with it. A
release older than the bundle in use, or one that fails to evaluate, is never run.

## Player

| File | What |
| --- | --- |
| [library.dart](packages/desktop/lib/library.dart) | Shows, episodes, Up Next and settings, in SQLite (`library.sqlite`) |
| [library_rows.dart](packages/desktop/lib/library_rows.dart) | What library.dart does a row at a time: kept apart, as a change to it takes a release, so a change to the rest can be a patch (Patches) |
| [rss.dart](packages/desktop/lib/rss.dart) | Fetches and parses RSS and Atom feeds and OPML, from the address as given (`http` too, as AntennaPod does) |
| [podcasts.dart](packages/desktop/lib/podcasts.dart) | Following, refreshing (conditional GETs) and OPML import and export |
| [youtube_listing.dart](packages/desktop/lib/youtube_listing.dart) | A YouTube playlist or channel looked at and not followed: its videos, a page at a time as the listener scrolls |
| [channel_tabs.dart](packages/desktop/lib/channel_tabs.dart) | A channel's tabs. Shorts and Live are playlists YouTube keeps of them, each a show of its own in the library that only the channel's page shows; Playlists and Releases are asked for and not kept |
| [video_page.dart](packages/desktop/lib/video_page.dart) | A YouTube video's page: a show of its own single episode, described by one player request |
| [free_plan.dart](packages/desktop/lib/free_plan.dart) | What Free may do with YouTube: the one-episode question, and the plans for queueing and downloading |
| [directory.dart](packages/desktop/lib/directory.dart) | Search for shows and episodes, and top charts, from Apple's podcast directory, as AntennaPod uses |
| [player.dart](packages/desktop/lib/player.dart) | What plays and what's next, behind [audio_service](https://pub.dev/packages/audio_service): the lock screen, notification, headphones and media keys |
| [sound.dart](packages/desktop/lib/sound.dart) | The sound: one libmpv ([media_kit](https://pub.dev/packages/media_kit)) for the app's life, with no picture |
| [watch.dart](packages/desktop/lib/watch.dart) | The picture: which one, how sharp, when, and in step with the sound; [picture.dart](packages/desktop/lib/picture.dart) is the libmpv that draws it, [watch_view.dart](packages/desktop/lib/watch_view.dart) its widgets and the whole screen of it |
| [video.dart](packages/desktop/lib/video.dart) | What there is to watch of an episode: YouTube's formats, a feed's files, an HLS stream's variants |
| [stream_server.dart](packages/desktop/lib/stream_server.dart) | Loopback servers libmpv reads YouTube's streams and feeds' video files from, one for each thing that plays, gone with it |
| [downloads.dart](packages/desktop/lib/downloads.dart) | Episode downloads ([background_downloader](https://pub.dev/packages/background_downloader)), YouTube's through youtubei, its sound and picture as a file each, and the storage rules (`tidyDownloads`) |
| [card.dart](packages/desktop/lib/card.dart) | Downloads on an Android phone's SD card: they arrive on the phone as everywhere, and `settleDownloads` moves each finished one to the app's folder on the card, or back; a card that's out keeps its downloads |
| [storage_page.dart](packages/desktop/lib/storage_page.dart) | Settings → Storage: the space downloads take, show by show, the rules for it, and the SD card |
| [notifications.dart](packages/desktop/lib/notifications.dart) | New episodes' [notifications](#notifications), for the shows the listener turned them on for: in the note right after they follow it ([follow_note.dart](packages/desktop/lib/follow_note.dart)), on the show's page or in Settings → Notifications ([notifications_page.dart](packages/desktop/lib/notifications_page.dart)) |

The media session is the platform's own: Android's and iOS's through audio_service, macOS's
Now Playing, MPRIS on Linux ([audio_service_mpris](https://pub.dev/packages/audio_service_mpris))
and the System Media Transport Controls on Windows ([windows_media.dart](packages/desktop/lib/windows_media.dart)).
Everything plays through libmpv, on every platform but the web: the same version, which we build from its
authors' sources ([packages/libmpv](packages/libmpv/README.md)) for a newer FFmpeg than media_kit's packages
have, and so that a Linux needs none of its own.

Video is two players. Turning a picture on or off in one libmpv stops its sound for up to seconds, so
the sound has one, and the picture another, with no sound, that `Watch` keeps in step: it plays up to
15% slower or 40% faster when it's off by a little, and is sought when it's off by more. The sound never
waits for it but where the listener jumps: both go to the same moment at once, and the sound plays on as
the picture gets there, or after a second and a half without it. A jump asks the stream server for what's
there before libmpv can, which waits for what it asked for last. What makes a jump slow is mostly a new
connection, so the stream server keeps those it has ([its header](packages/desktop/lib/stream_server.dart)
says how).

After a jump in an HLS stream, FFmpeg loses the times of the sound it fetches there, which then plays from
up to a segment too soon: ours is patched for that. No test plays through libmpv: with another build of it,
jump around a podcast's HLS video in the app.

What the sound, the picture and the pace between them are doing is a sealed class each (`_File`, `_Turn`,
`_Trip`, `_Film`, `_Pace`): what only one state has is a field of it, and a new state doesn't compile until
every switch has it.

The picture exists only while its window is open: with it closed or minimized, a phone's app in the
background, or on the Audio tab, nothing of it is fetched or decoded. Other windows over a computer's
change nothing: the app goes on drawing (`_Drawing` in [main.dart](packages/desktop/lib/main.dart)), where
Flutter on macOS would stop. The Video and Audio tabs are remembered per show. Offline, only a downloaded
picture counts.

Auto picks by what the picture covers on the display and by the network, and changes while it plays;
the menu can pin any resolution. Auto takes only what the hardware decodes, which on Apple's it's told is
H.264 alone (`_software` in [watch.dart](packages/desktop/lib/watch.dart)): YouTube has that up to 1080p, so
1440p and 4K there are the menu's. An Apple silicon Mac decodes those in hardware too, as VP9: a third to a
half of the processor time, but a jump waits for each frame since the last keyframe, one by one, which at 4K
takes seconds. Auto stays at 1080p there too, by choice. Windows on Arm shows no pictures: media_kit's renderer there is for x64 only ([video.dart](packages/desktop/lib/video.dart)'s `showsPictures`,
[windows/CMakeLists.txt](packages/desktop/windows/CMakeLists.txt)). The x64 app does, emulated.

YouTube's video stays on the device: it's never uploaded, hosted or put in a feed. A YouTube picture
is a `PictureStream`, which no upload takes, where sound is a `MediaStream`; and the uploader
([uploads.dart](packages/desktop/lib/uploads.dart)) reads what it's given, and refuses any file with a
picture in it. A hosted episode made from YouTube plays its hosted audio with YouTube's picture;
where YouTube refuses the picture, the audio goes on.

Storage works like Telegram's Storage Usage. A ring shows the shows whose downloads take the
most space (the five largest, then the rest as one part); untick shows to delete only the rest.
Downloads can be capped at 2, 5, 10 or 25 GB (no limit by default): past the cap, the downloads
played or downloaded longest ago go first. Played episodes' downloads go right away (the
default), after a day or a week, or stay; downloads unplayed for a week, a month or three
months can go too. The episode playing and Up Next always stay, and a running download is never
touched. The rules run when the app starts, every hour, after a download finishes or an episode
ends, and when they change; each deletion logs on the `storage` logger with its reason.

SQLite comes from [`package:sqlite3`](https://pub.dev/packages/sqlite3)'s build hook. QuickJS
is compiled by youtubei's build hook. Neither needs a system library. `app:engine-macos`,
`app:engine-ios` and `app:engine-linux` prebuild QuickJS into `packages/youtubei/native/engine/`,
which the hook links instead of compiling it again; moon caches them on QuickJS's sources, in a
cache every worktree shares, so each QuickJS version compiles once per machine. Android and
Windows compile it in the hook.

## In a browser

The same app runs at app.listenjar.com, compiled to WebAssembly. Almost none of it knows: a browser
gets what it lacks put under the app before it starts ([platform_start_web.dart](packages/desktop/lib/platform_start_web.dart)),
and native-only code has a stand-in beside it, picked at compile time
(`import 'x.dart' if (dart.library.js_interop) 'x_web.dart'`).

| What a browser lacks | What stands in |
| --- | --- |
| Files | [web/files.dart](packages/desktop/lib/web/files.dart): `dart:io`'s `File` and `Directory` over an in-memory file system kept in IndexedDB (IOOverrides). For small files: everything is in memory |
| Large files | [web/big_files.dart](packages/desktop/lib/web/big_files.dart): a `File` under `episodes/` or a journal's `downloads/` is one of the browser's own (the Origin Private File System), written and read in pieces, never in memory. A download plays from a blob address of it ([local_file_web.dart](packages/desktop/lib/local_file_web.dart)) |
| A system downloader | [downloads.dart](packages/desktop/lib/downloads.dart)'s `_feedFile`: a feed's file is fetched in the page, through the app's `HttpClient`, while the tab is open |
| Sockets | [web/http.dart](packages/desktop/lib/web/http.dart): `dart:io`'s `HttpClient` (HttpOverrides). Hosts known to allow any origin go through the browser's fetch; the rest, YouTube included, through the backend's tunnel, with [libcurl.js](https://github.com/ading2210/libcurl.js) speaking TLS in the page ([web/tunnel.dart](packages/desktop/lib/web/tunnel.dart)) |
| SQLite over FFI | [db_web.dart](packages/desktop/lib/db_web.dart): package:sqlite3's WebAssembly build over IndexedDB, synchronous as on the other platforms |
| QuickJS | [engine_web.dart](packages/youtubei/lib/src/engine_web.dart): a web worker runs the same YouTube.js scripts on the browser's own JavaScript engine ([worker.js](packages/youtubei/native/worker.js)) |
| libmpv | [sound_web.dart](packages/desktop/lib/sound_web.dart) and [picture_web.dart](packages/desktop/lib/picture_web.dart): the browser's own players, an `<audio>` element and a muted `<video>` under Flutter's canvas, fed plain addresses. Only the pictures the browser says it decodes are offered (`playsCodec`) |
| The loopback stream server | [web/stream_host.dart](packages/desktop/lib/web/stream_host.dart) and [sw.js](packages/desktop/web/sw.js): the page's service worker answers the player's range requests with what the app fetches |
| `Platform`, isolates | [os.dart](packages/desktop/lib/os.dart): a `Platform` that answers in a browser, and `offThread` |
| Turnstile in a WebView | [turnstile_web.dart](packages/desktop/lib/turnstile_web.dart): the widget in the page itself |
| A loopback port for Google | [google_return_web.dart](packages/desktop/lib/google_return_web.dart): the page itself goes to Google, for the "Listenjar web" client (`client: web`), which comes back to the page's own address, `https://app.listenjar.com/?code=…&state=…` |
| Another window for Stripe | [stripe_page_web.dart](packages/desktop/lib/stripe_page_web.dart): the page itself goes to Checkout and the billing portal, as a new tab opened after the API answered is blocked, and Stripe sends it back to the app's address; back, it asks for the plan |
| An address of the listener's own for YouTube's captions | [transcripts.dart](packages/desktop/lib/transcripts.dart): every browser asks YouTube from Listenjar's server, which YouTube's caption server turns away, so a track it refuses is read from listenjar.com's copy (`GET /captions`, which answers the web app alone). The installed apps never read it |
| The platform's passkey prompt | [passkey_prompt_web.dart](packages/desktop/lib/passkey_prompt_web.dart): WebAuthn, for listenjar.com's passkeys from app.listenjar.com |
| A window with no address | [addresses.dart](packages/desktop/lib/addresses.dart): Flutter's Router keeps the address bar and Back and Forward. Each show, episode and section has a path ([links.dart](packages/desktop/lib/links.dart), listenjar.com's where it has the page), the shell says which is in front, and one opened, typed or gone back to opens what it names. Files beside the app load from the page's base, not its address ([web/assets.dart](packages/desktop/lib/web/assets.dart)) |

An upload leaves a browser by itself too, straight to the bucket ([upload_put_web.dart](packages/desktop/lib/upload_put_web.dart)), so the
media bucket has to allow the page's origin to `PUT` (CORS).

```sh
moon run app:sqlite-wasm app:tunnel-client app:scripts-web   # what the page serves beside the app
cd packages/desktop
flutter build web --wasm --profile --dart-define=LISTENJAR_API=http://localhost:8787
```

Serve `build/web` from a static server that answers an address it has no file for with
`index.html`, as Cloudflare Pages does, with `backend:dev` running for the API and the tunnel.
`moon run app:web` builds what app.listenjar.com serves into `build/site`
([tool/web.ts](tool/web.ts)), which every release and patch deploys ([Releases](#releases)). The
monorepo's `apps/app-web` serves it as Pages does, and tests it in Chrome.

## Syncing

There are two:

| Sync | Files | What | When |
| --- | --- | --- | --- |
| With Listenjar's backend | [backend_sync.dart](packages/desktop/lib/backend_sync.dart) | One call (`POST /me/sync`): the account, its feeds and, on a paid plan, the shows followed and where the listener is in each episode | The app has reason to: launch, sign-in, coming to the front or going away with changes, back online, a change to what's followed, a pause, every five minutes of playback, every hour in front, Sync now |
| With YouTube | [schedule.dart](packages/desktop/lib/schedule.dart), [feeds.dart](packages/desktop/lib/feeds.dart), [sync.dart](packages/desktop/lib/sync.dart) | Local: the library and the device, against YouTube. RSS plans: each feed's RSS in its bucket, against YouTube; the backend is called to change something, and once a round to say what was checked | Every hour, in the tray and Android's background job too; on coming to the front, unless it did in the last 15 minutes; on iOS, also when the system wakes the app ([Woken by iOS](#woken-by-ios)); a feed the network failed again after 5 seconds, doubling to 15 minutes |

The server pushes one thing, to an iPhone: that a show in the listener's Cloud has something new
([Woken by iOS](#woken-by-ios)). What plays, Up Next, downloads and settings are each device's own. The
newest change of a show or an episode wins, by the server's say; a place pulled from another device
never moves the episode loaded on this one.

The library on a device is the account's that signed in there last (`Library.owner`). Signing out
asks first, then empties it: the shows, their episodes and places, Up Next, what plays and the
downloads; settings stay. A session that ends by itself (revoked or expired) leaves it for the same
account to sign in to again, and another account signs in to an empty one. A library from before
any sign-in, or one a deleted account left, goes along with the next account to sign in, and on a
paid plan merges into theirs.

### Woken by iOS

iOS suspends the app seconds after the listener leaves it, and its timers with it. What gets new
episodes into their RSS feeds then is [BackgroundRefresh.swift](packages/desktop/ios/Runner/BackgroundRefresh.swift),
which has Dart (`WokenSchedule`) do the same refresh and sync each time, or bring what's named first:

| iOS gives | For | When |
| --- | --- | --- |
| `BGAppRefreshTask`, `<bundle id>.refresh` | About half a minute | As it sees fit, an hour after the last at the soonest, while the listener follows a show that refreshes |
| `BGProcessingTask`, `<bundle id>.sync` | Minutes | While the device isn't in use, at night most often, while they have an RSS feed of a YouTube show |
| `beginBackgroundTask` | About half a minute | As they leave the app with a sync under way |
| A push that shows nothing ([Pushes.swift](packages/desktop/ios/Runner/Pushes.swift)) | About half a minute | Our server saw a new video of a show in their Cloud, and names its RSS feed |
| The end of its transfers ([Transfers.swift](packages/desktop/ios/Runner/Transfers.swift)) | About half a minute | All the downloads, or all the uploads, that iOS went on with are done |
| The end of a tiny download, `Transfers.wakeAgain` | About half a minute | The time above wasn't enough and iOS transfers nothing that would wake the app; at most three times in a row |

Half a minute is too short for a long episode, so on an iPhone iOS downloads and uploads the audio
itself, in a background `URLSession`, and goes on with the app suspended or not running
([system_transfers.dart](packages/desktop/lib/system_transfers.dart)): a download in pieces just under
the 10 MB past which the media servers slow down, then the upload whole. The journal keeps what's
handed over, so any wake goes on from there and asks YouTube nothing again. What's asked for while the
app is in the background iOS may leave for Wi-Fi and a charger, so what doesn't move for four seconds
the app moves itself while it's awake, but for an upload past 20 MB while it's behind: cut off, it
would have been for nothing. The media servers give the first megabyte even of an address
they refuse, to a network they've grown wary of, so the app checks an address to its end before iOS gets
it. They also give a video only to the address on the internet that asked YouTube for it. iOS goes over
IPv6 where there is any, so there the app asks YouTube over IPv6 too
([ipv6_first.dart](packages/desktop/lib/ipv6_first.dart)); what iOS is refused all the same, the app
downloads itself.

The backend looks at the shows of paying listeners with an iPhone every ten minutes or so, by YouTube's
public listings, and publishes what's uploaded without the app (`apps/backend/src/watch.ts` and
`landed.ts`, in the monorepo). It pushes at most every 30 minutes, less often the longer an episode is
missing. The app says it looked at a show only once each new video there is an episode or is left out:
iOS may stop it before, and the server goes on waking it. After three hours without the episode a
notification says so, never at night, and a tap brings it.
[pushes.dart](packages/desktop/lib/pushes.dart) gives the server the device's address at Apple's push
service and its time zone, until sign-out.

With Background App Refresh off, neither task runs and no push wakes the app: what's left is the time
iOS gives as they leave, its transfers, and the notification. Once the listener swipes the app away, none but
the notification comes until they open it again. When iOS takes the time back, Dart lets go at once (`SyncEngine.stop`): a connection doesn't outlive a
suspended app, and waiting on a dead one would take up the next wake. The next sync goes on from the
partial downloads, feeds with one of those first, then the ones checked longest ago. An episode may be
down by then and not on its way up yet, with nothing left for iOS to wake the app for: so it's asked to
fetch a few bytes of ours, half a minute later at the soonest, and wakes the app for those. Fetched at
once they'd be there before the app sleeps, and wake nothing.

A simulator runs neither task, and `simctl push` drops a push that shows nothing after waking the app
for it; one sent through Apple with a debug build's address should arrive. On an iPhone, with the app started from Xcode and then sent to the
background, pause it and have iOS run one, then take its time back:

```
e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"<bundle id>.sync"]
e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateExpirationForTaskWithIdentifier:@"<bundle id>.sync"]
```

`ui_test/rss_asleep_test.dart` has the Dart side, with a stand-in for iOS.

## Run

Flutter 3.50 and [oasmith](https://github.com/responsibleapi/oasmith), and [aube](https://aube.dev)
for the YouTube.js bundle, all pinned in [mise.toml](mise.toml). Initialize submodules recursively first.

```sh
moon run app:dev       # macOS against backend:dev on :8787, hot reloads on save (tool/dev.dart)
moon run app:build     # release macOS app in packages/desktop/build/macos
moon run app:reinstall # it, Developer ID signed, into /Applications
moon run app:diagnose  # what the installed app is doing, and its log
moon run app:check     # flutter analyze, then the UI tests
moon run app:ui-test   # the UI tests alone
```

`app:codegen` (public.yaml → `lib/backend`, duckfunnel.yaml → `lib/duckfunnel`, [pricing](pricing) → `lib/pricing`), `app:scripts` (packages/youtubejs →
`packages/youtubei/native/youtubejs.js` → `native/scripts.g.c`) and the platform's `app:engine-*`
run before each of those, and moon caches them on their inputs. For other platforms run `moon run app:codegen
app:scripts`, then `flutter run -d windows|linux|ios|<android device>` in `packages/desktop`.

- Windows builds QuickJS with MSYS2's MinGW-w64 compiler (MSVC can't build it): UCRT64's GCC on
  x64, CLANGARM64's Clang on arm64; see [packages/youtubei](packages/youtubei). The media
  controls (smtc_windows) build with [Rust](https://rustup.rs). Flutter builds for the machine it
  runs on, so build and run arm64 on Windows on Arm (a Windows 11 Arm VM on an Apple silicon Mac
  works), with Flutter cloned at mise.toml's tag (Flutter publishes no arm64 Windows SDK), Visual
  Studio's ARM64 C++ tools, Rust and MSYS2 with `pacman -S mingw-w64-clang-aarch64-clang`. It
  plays video's sound only (see [Player](#player)). Windows on Arm also installs and runs the x64
  installer, emulated.
- Linux builds with the packages [tool/linux-libraries.sh](tool/linux-libraries.sh) installs. To run, the
  app needs GTK 3, and what sound and video take: ALSA's, PulseAudio's (or PipeWire's in its place) and
  VAAPI's libraries.
- iOS needs Xcode.
- iPhone Duo: run it on Xcode's simulator of one (iOS 27.1 or later) with `dart tool/dev.dart <udid>`;
  Xcode's Device menu opens, half closes and turns it. What iOS says of its bars and its fold comes from
  [Duo.swift](packages/desktop/ios/Runner/Duo.swift), until Flutter says it. As the phone opens, the fade to
  the other screen is where a wrong layout flashes by: record it with `xcrun simctl io <udid> recordVideo
  --display=3` (1 is the outer screen). `ui_test/duo_test.dart` lays the app out in every pose on a Mac.
- libmpv takes each platform's first build minutes longer, once per machine: `moon run app:libmpv-<platform>`
  ([packages/libmpv](packages/libmpv/README.md)). Windows' is built on a Mac or Linux: copy it from there.

Off their platforms, two checks type-check the native runners:

- `moon run app:swift-check` (Linux): the iOS and macOS AppDelegates against stub UIKit,
  Cocoa and Flutter modules, with [Swift for Linux](https://www.swift.org/install/linux/)
  ([tool/swift-check](tool/swift-check)).
- `moon run app:windows-check` (Linux, macOS): the Windows runner's C++ against the Flutter
  engine's headers, WinSparkle's and WebView2's, with `zig c++ -target x86_64-windows-gnu` (and the
  updater for aarch64)
  ([tool/windows-check](tool/windows-check)).

[mise.toml](mise.toml) installs Swift (Linux only) and Zig for them.

Android runs in [Redroid](https://github.com/remote-android/redroid-doc) on a Linux machine with
the binder module (`sudo modprobe binder_linux devices="binder,hwbinder,vndbinder"`):

```sh
docker run -itd --rm --privileged --name redroid -p 5555:5555 redroid/redroid:14.0.0_64only-latest
adb connect localhost:5555
flutter run -d localhost:5555
```

On a Mac, OrbStack's kernel has binder too, but its `/dev/*binder` are root's alone: open them up
in OrbStack's machine before Redroid starts, and reach adb at the container's own address, as
`localhost:5555` stays offline:

```sh
docker run --rm --privileged --pid=host alpine nsenter -t 1 -m -- chmod 666 /dev/binder /dev/hwbinder /dev/vndbinder
docker run -itd --rm --privileged --name redroid redroid/redroid:14.0.0_64only-latest androidboot.use_memfd=true
adb connect "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' redroid):5555"
```

There it installs, runs and opens links (`am start -d`, `cmd package resolve-activity --user 0`),
but its screen seldom draws: System UI stops responding under software rendering.

## UI tests

[packages/desktop/ui_test](packages/desktop/ui_test) drives the Mac app headless, in `flutter test`'s
own engine: no window opens, no sound plays, and it needs no internet.

`moon run app:ui-test` runs them all inside the test env, e2eenv, which is the listenjar monorepo's
(`packages/e2eenv`), so UI tests run in the monorepo, with its `compose.yaml` up (the task starts it),
not in a checkout of this repo alone. It runs `flutter test` with the way to everything in its
environment ([ui_test/env/addresses.dart](packages/desktop/ui_test/env/addresses.dart)), in UTC and
en_US, and stops everything after:

- Listenjar's API is the real backend (the monorepo's `apps/backend`), one for each test: the
  [harness](packages/desktop/ui_test/harness/harness.dart) asks e2eenv for it as the test starts, and
  it runs on a database of its own, copied from a migrated template, until the test ends. So a test
  shares no account, feed or storage with another, and what the backend does is what production
  does. What a test needs there first (an account on a plan, its feeds, another device's audio) e2eenv
  makes in that database or through the backend's API
  ([ui_test/env/backend.dart](packages/desktop/ui_test/env/backend.dart)): the backend has no
  endpoints for tests. Google is the monorepo's google-oauth-mock, where each sign-in is a new person.
- From the [mock-servers](https://github.com/meoyawn/mock-servers) submodule (`packages/mock-servers`),
  one of each for the run:
  [duckfunnel-mock](https://github.com/meoyawn/mock-servers/tree/master/duckfunnel-mock), what
  [duckfunnel.yaml](duckfunnel.yaml) takes;
  [podcast-host-mock](https://github.com/meoyawn/mock-servers/tree/master/podcast-host-mock), a
  podcast's host and Apple's directory; and
  [youtube-web-mock](https://github.com/meoyawn/mock-servers/tree/master/youtube-web-mock), an HTTPS
  proxy that answers for YouTube's hosts. What the first two don't have answers 501 and fails the
  run: add it there when a test needs it. What tests tell them is in
  [ui_test/env](packages/desktop/ui_test/env), in the models generated from the two specs.

The app in a browser runs its own tests in the same env: `moon run app-web:test` in the monorepo
(apps/app-web's `test/`), in Chrome, on the release web build.

Test files run side by side, each on its own backend, and against the same mocks with what it names
its own there: a show's title, a playlist's id. The
[harness](packages/desktop/ui_test/harness/harness.dart) runs the app's own services and widgets in a
temporary directory, with a [player](packages/desktop/ui_test/harness/silent_player.dart) that plays to
nobody and a [picture](packages/desktop/ui_test/harness/silent_picture.dart) that draws nothing, and
refuses any other host. A test waits for what it waits for, never for a time. The native
runners, libmpv, the tray and the system's media controls aren't in it: look at those in `app:dev`.
Each `*_test.dart` holds one `uiTest`; run one with
`moon run app:ui-test -- ui_test/space_test.dart`. A run waits for another in the same checkout, which
would replace the native libraries under it, recompiles no native code that didn't change, whichever
shell runs it ([tool/flutter-macos.sh](tool/flutter-macos.sh)), and runs nothing when no source did.

## Releases

A push to master ships nothing. [check.yaml](.github/workflows/check.yaml) analyzes its last commit's
Dart and compiles the iOS, macOS and Windows runners off their platforms (`app:analyze`,
`app:swift-check`, `app:windows-check`); the UI tests need the monorepo and a Mac.

A release is asked for, by the user's yes to one commit of master:

- `moon run app:ships` ([tool/ships.sh](tool/ships.sh)) says what waits there: the release notes, the
  commits, and whether it goes out as a [patch](#patches) of the release that's out or as the next
  release, and why. `-- HEAD` says it of a commit that isn't pushed yet.
- `moon run app:release -- <commit>` ([tool/send.sh](tool/send.sh)) sends that commit with all before it,
  and nothing pushed since. It takes a hash, never a name, and refuses a commit whose checks failed.
  `--full` makes a release where a patch would do. GitHub's Actions page can start it too: Version, Run
  workflow, with the full hash.
- `moon run app:out` says what each platform has by now, and what still waits on master.

All of master before the commit goes with it: what isn't ready stays off master, or behind a flag
([features.dart](packages/desktop/lib/features.dart)).

1. [version.yaml](.github/workflows/version.yaml) first waits for the commit's checks and for a release
   or patch still building (a build is never cancelled; a newer one asked for takes the place of one
   still waiting), then runs [tool/release-tag.sh](tool/release-tag.sh), which decides against what's
   out by then, and for a release takes the next version: the next patch above
   the newest `vX.Y.Z` tag, or the `version:` in [packages/desktop/pubspec.yaml](packages/desktop/pubspec.yaml)
   when that is newer, with the next build number (Android's versionCode, and what the updaters
   compare). It commits the bump as `Release vX.Y.Z` on top of the commit, with a
   `Source-commit:` trailer, and pushes only the tag; master never moves. Raise the pubspec's
   version for a new minor or major. It goes only forward, and tags something or fails.
2. It then dispatches [release.yaml](.github/workflows/release.yaml) on that tag (one pushed by hand
   starts nothing), which builds
   every platform on its own runner into `build/release/`: `app:package-macos` (a Developer
   ID signed, notarized DMG; [tool/package-macos.sh](tool/package-macos.sh)),
   [tool/package-windows.ps1](tool/package-windows.ps1) (an Inno Setup installer each for x64
   and arm64, on a runner of that architecture),
   `app:package-linux` (a tar.gz each for x64 and arm64, as on Windows) and `app:package-android` (an APK per ABI, arm64-v8a,
   armeabi-v7a and x86_64, cut from one of all three and each signed with the permanent release
   key, which [tool/release.dart](tool/release.dart) checks). [tool/build.ts](tool/build.ts) has
   Shorebird build each, so that it takes patches, but for Linux on arm64, which Flutter alone
   builds (see [Patches](#patches)).
3. [tool/release.ts](tool/release.ts) signs the DMG and the installers for the updaters
   (Ed25519), writes `appcast-macos.xml`, `appcast-windows-x64.xml` and `appcast-windows-arm64.xml`,
   attests each package's build provenance (`gh attestation verify <file> --repo
   listenjar/app`), uploads all eight with
   their manifests, and only then makes the release the latest, whose appcasts the apps read
   (Android's reads its ABI's `manifest-android-<abi>.json`, and installs only an APK signed with its own key).

   GitHub drops a job it has had no machine free for in 15 minutes, macos and ios most often, and
   publish needs all but ios. [retry.yaml](.github/workflows/retry.yaml) then runs what was dropped
   again once the run is over, after a pause that grows from 5 minutes to an hour, until it's built,
   a newer version is tagged or two days are over. It never runs a job that failed by itself. For a
   release from before it, or one it gave up on: `gh workflow run retry.yaml -f run=<run>`. A dropped
   patch isn't run again, as a full release of its commit takes its place. It does the same for
   [libmpv.yaml](.github/workflows/libmpv.yaml) on master, until that has a newer run.

   When the macos job can't wait, a Mac with `~/.secrets/listenjar/desktop-signing` can do it
   from a clean checkout of the tag: [tool/macos-signing.sh](tool/macos-signing.sh) `setup`, `app:package-macos` and
   `release.ts prepare macos`, with the job's environment; `gh run download <run> -p 'release-*'` for
   the other packages; and `release.ts publish <directory> --mac-built-here`, whose notes say where the
   DMG was built. Cancel the Retry run first: Shorebird takes a version once. Such a release has no
   attestations, and the website's download page says so of v0.3.35.
4. Beside them, the ios job sends the release to TestFlight for iPhone and iPad. It runs on
   GitHub's `xcode-27` image, as App Store Connect takes only iOS 27 SDK builds from April 2027:
   `app:package-ios` ([tool/package-ios.sh](tool/package-ios.sh)) builds an IPA signed for
   the App Store, and [tool/testflight.ts](tool/testflight.ts) uploads it and waits for App Store
   Connect to process it.

   [testflight.yaml](.github/workflows/testflight.yaml) takes it from there
   (`node tool/testflight.ts deliver`), and stays until testers have it: it waits for Apple to
   decide on a build before it, adds it to the external **Public** group, submits it to Beta App
   Review and sees it reach them. A build that waits keeps its place: taken out for each newer
   release, none got reviewed on a day with several. Deliver looks every five minutes at where Apple
   has the builds and does what comes next, so it can die anywhere and be started again. Every
   release and patch starts it, a run that ends before testers have the build starts the next,
   whether its time was up, it failed or its machine died, and every push to master starts one if
   none is running, as GitHub's hourly schedule does when it runs at all. It stops only once testers
   have the newest build or Apple has rejected it, and then the run is red. `moon run app:out` says
   which build testers have, beside the newest GitHub release and each platform's patch; by hand,
   `gh workflow run testflight.yaml` starts it if it isn't running.

   TestFlight keeps one version, and only its build number goes up: the build is X.Y.0+N for
   every release X.Y.Z+N ([tool/build.ts](tool/build.ts)), so release 0.3.1 is 0.3.0 (149) there. Apple
   reviews the first build of a version in full, for about a day, and says the rest of that version's
   may not need it. So X.Y goes up in the pubspec only when the owner asks, and `moon run app:ships`
   says so when it does. The build is told its release (`LISTENJAR_VERSION`), which Settings and
   support emails say; TestFlight and Shorebird know it by its build number, and
   `node tool/release.ts tag-of N` names its release.

   Anyone joins with the group's public link, up to 10,000 testers:
   <https://testflight.apple.com/join/HHHDHV2a>; each build reaches them, and TestFlight tells
   them of it, once Apple approves it, and expires after 90 days. The internal **Internal**
   group, for App Store Connect users, gets every build as soon as it's processed, with no
   review: add a team member to it in App Store Connect's TestFlight tab. The GitHub release
   doesn't wait for the ios job. macOS stays on the DMG above, one download link and Sparkle
   updates.
5. The web job builds app.listenjar.com (`app:web`) and deploys it to the Cloudflare Pages project
   `listenjar-app` (`app:deploy-web`), from patches too: Shorebird has nothing to patch on the
   web, so each tag is a new build there, which a browser takes on its next visit. It waits for
   no other platform.

A release's notes are the `Release-note:` trailers of the commits since the newest release published
on GitHub before it (`node tool/release.ts notes`, which asks `gh`), written for listeners: a commit
that changes what they see or do ends with one per change, and other commits carry none. A release
cancelled before it was published leaves its notes to the next one. The GitHub release lists them.
TestFlight's What to Test lists the notes since the build its testers last got instead
(`node tool/release.ts notes-since`), as they skip every build Apple didn't review. Commit
subjects are written for developers and never reach listeners.

TestFlight tells testers of every build Apple approves. It gives an external group a build only by
telling its testers: one approved without that waits at Approved, behind App Store Connect's Notify
Testers, and reaches no one. As one build at a time waits for Beta App Review, that's as often as
Apple approves one, not every release.

Secrets live only in GitHub and, on a Mac, in `~/.secrets/listenjar`; never in this repo. On
GitHub they are in the `desktop-release` environment, which only `v*` tags can use, so the
jobs that build and publish run only on a release's or a patch's tag; `moon run desktop-signing:restore`
in the listenjar monorepo fills it from `~/.secrets/listenjar/desktop-signing`.

- Secrets: `MACOS_CERTIFICATE_P12_BASE64`, `MACOS_CERTIFICATE_PASSWORD`, `MACOS_NOTARY_KEY_P8_BASE64`,
  `MACOS_NOTARY_KEY_ID`, `MACOS_NOTARY_ISSUER_ID` (Developer ID signing and notarization),
  `MACOS_UPDATE_SEED_BASE64`, `WINDOWS_UPDATE_SEED_BASE64` (each updater's Ed25519 private seed),
  and `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD` (the APK release key, a PKCS12
  keystore whose store password is also the key's), and `IOS_DISTRIBUTION_P12_BASE64`,
  `IOS_DISTRIBUTION_PASSWORD`, `IOS_PROVISIONING_PROFILE_BASE64`,
  `IOS_SHARE_PROVISIONING_PROFILE_BASE64` (the Apple Distribution certificate and the App Store
  profiles of the app and its share extension, renewed yearly), `APP_STORE_CONNECT_KEY_P8_BASE64`,
  `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID` (an Admin App Store Connect API
  key, for TestFlight), and `SHOREBIRD_TOKEN` (a Shorebird API key, given only to the steps that
  build; without it releases are built by Flutter alone, and take no patches).
- Variables: `MACOS_SIGNING_IDENTITY`, `MACOS_TEAM_ID`, `MACOS_UPDATE_PUBLIC_KEY`,
  `WINDOWS_UPDATE_PUBLIC_KEY` (the matching public keys, which the builds compile in), and
  `ANDROID_KEY_ALIAS` (the APK release key's alias).

Android updates an installed app only with an APK signed by the same key, so that key never
changes, and release builds are signed with nothing else: debug builds with the debug key,
release builds ([build.gradle.kts](packages/desktop/android/app/build.gradle.kts)) with the
keystore `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD` and `ANDROID_KEY_ALIAS` name, or on
a Mac without them with `~/.secrets/listenjar/desktop-signing/android`'s; with neither, a release
build fails. The app's Gradle build resolves everything from Google's repositories
([settings.gradle.kts](packages/desktop/android/settings.gradle.kts)): Maven Central only through
Google's mirror, as Maven Central turns Gradle away (429 on GitHub's runners, 403 on some
networks). `cp tool/maven-mirror.gradle ~/.gradle/init.d/` does the same for every other Gradle
build, as the release workflow does. `app:package-android` also refuses an APK whose certificate isn't the one
[passkeys.ts](passkeys.ts) lists.

This repo builds on its own, without the monorepo: [mise.toml](mise.toml) pins every tool the
DMG and the APK need (Flutter, Node, aube, oasmith, moon, Java and the Android SDK; Xcode aside),
[.moon](.moon) is a workspace of this one project, and the plans and prices come from the
committed [pricing](pricing) catalog, which `moon run root:pricing-sync` in the monorepo writes.

## Shared links

A YouTube or podcast link shared to the app opens the page of what it names: a video's, a playlist's
or a channel's, on the tab it leads to; anything else is searched
([shared_links.dart](packages/desktop/lib/shared_links.dart)). Nothing is added or played. So does one of the app's own
addresses ([links.dart](packages/desktop/lib/links.dart)): a link to app.listenjar.com, or on the five installed
platforms the same path at the app's scheme, `listenjar://podcasts/youtube/video/<id>`,
`listenjar://podcasts/youtube/channel/<id>`, `listenjar://podcasts/youtube/playlist/<id>`,
`listenjar://podcasts/<slug>-<id>` (a public podcast Listenjar hosts) or
`listenjar://podcasts/feed/<feed address>`, `?episode=<guid>` for one of its episodes; debug builds take
`listenjar-dev://`. Each platform hands links over on the `listenjar/links` channel:

| Platform | How a link arrives |
| --- | --- |
| Android | The share sheet (`text/plain`) and YouTube's https links ([MainActivity.kt](packages/desktop/android/app/src/main/kotlin/com/listenjar/desktop/MainActivity.kt)); since Android 12, links open in the app only once its "Open supported links" setting is on, as the app can't verify youtube.com |
| iOS, macOS | The share sheet and Share menu: a share extension ([ios/ShareExtension](packages/desktop/ios/ShareExtension), [macos/ShareExtension](packages/desktop/macos/ShareExtension)) that opens `listenjar://open?url=…`, which the website and shortcuts can open too, and the scheme's addresses (AppDelegate.swift) |
| Windows | Command-line arguments, forwarded to the running instance with `WM_COPYDATA` ([instance.cpp](packages/desktop/windows/runner/instance.cpp)) |
| Linux | Command-line arguments |

A Windows share target (which needs MSIX packaging) is still to come.

## Notifications

A show the listener turned notifications on for (`podcasts.notify`, this device's own choice) tells
them of its new episodes: `Podcasts.refresh` hands what it found to `tellOfNew`
([notifications.dart](packages/desktop/lib/notifications.dart)), which leaves out what came out before the
show's newest, and says nothing while the app is in front. One episode is a notification of its own,
several of a show are one. There's no server in it: they come as the schedule's refresh finds them.

One other comes from our server, on iPhone and iPad alone: "New episode of X. Tap to add it to your RSS
feed." for a show with an RSS feed whose new episode is still missing hours later, as iOS didn't let the
app bring it ([Woken by iOS](#woken-by-ios)). Nobody is asked for it: until the listener has said yes to
notifications for a show, iOS shows it quietly, in Notification Center alone.

A notification carries a link into the app, and a click on it opens that as any other
[shared link](#shared-links). The system is asked whether Listenjar may notify when the listener turns on
their first show, never at launch. `setNotify` is the one way to turn a show on, wherever they do, and counts
where. Each platform posts them on the `listenjar/notifications` channel, but for Android:

| Platform | How | When |
| --- | --- | --- |
| iOS | `UNUserNotificationCenter` ([Notifications.swift](packages/desktop/ios/Runner/Notifications.swift)) | As iOS sees fit: a `BGAppRefreshTask` ([BackgroundRefresh.swift](packages/desktop/ios/Runner/BackgroundRefresh.swift)) runs the app's engine with no window for up to half a minute, the shows that notify first |
| macOS | `UNUserNotificationCenter` ([Notifications.swift](packages/desktop/macos/Runner/Notifications.swift)) | Every hour while it runs, its window closed too |
| Windows | A toast from an unpackaged app, whose name and icon are in the registry ([notifications.cpp](packages/desktop/windows/runner/notifications.cpp), `RegisterNotifier`) | Every hour while it runs, its window closed too |
| Linux | `GNotification` ([my_application.cc](packages/desktop/linux/runner/my_application.cc)) | Every hour while it's open |
| Android | A channel of its own, "New episodes" ([Notifications.java](packages/desktop/android/app/src/main/java/com/listenjar/desktop/Notifications.java)), over JNI: the hourly job has no activity to answer a method channel | Every hour, by the background job |

[Woken by iOS](#woken-by-ios) says how to have iOS run one.

## Debugging

Each part of the app logs through a `Logger` of its own ([log.dart](packages/desktop/lib/log.dart)):
`youtube`, `youtube.http`, `youtube.js` (YouTube.js's own log), `youtube.bundle` (YouTube.js releases), `podcasts`, `rss`, `player`,
`downloads`, `storage`, `links`. Outside release builds, records of level FINE and up print to
`flutter run`'s console and go to DevTools' Logging view.

Release builds can be asked too. Every build keeps records of level FINER and up on the device, in
`logs/listenjar.log` in the app's support directory (2 MB, and the 2 MB before it in
`listenjar.1.log`), with links' queries cut off. `moon run app:diagnose` has the installed macOS app
write what it's doing (the answer of `ext.listenjar.state`, and traced work not finished) and prints
that and the end of the log; `-- dev` asks the debug app, and `LINES=1000` prints more. It asks with
SIGUSR1, which any app on macOS or Linux answers in `logs/state.json`. On a phone, Settings → Support →
Save a diagnostic log shares both.

What fails to play says why there: the stream server logs each try at what the network failed to
bring (`stream`), a refused link logs which IP version it was for and went over (`transfer`), and the
player logs the cause behind libmpv's "loading failed".

A phone's app sleeps. iOS takes its sockets, the ones it listens on too, and says nothing: libmpv finds
its server gone. So play and seek ask first whether it's still there, and load again if not. Networks
change, too, and connections over the old one are silent forever: none is waited for longer than
`silence` ([net.dart](packages/desktop/lib/net.dart)). What the network stopped while it played is tried
again by itself for five minutes, and when the app comes back in front, unless the listener did
anything meanwhile.

libmpv's threads outlive Dart when the engine goes first: the system is ending the app, or a hot restart
began. What each would call next, media_kit's callback, is deleted with its isolate and calling it ends
the process, so a native finalizer, which runs just before, takes the callback from libmpv and stops it
([player_end.dart](packages/desktop/lib/player_end.dart),
[native/player_end.c](packages/desktop/native/player_end.c), compiled by
[hook/build.dart](packages/desktop/hook/build.dart)). Debug builds read events another way: look at
this in release.

`traced()` wraps slow work (each YouTube request, resolving a video, a feed refresh): it logs how
long the work took and how it ended, shows it as a task in DevTools' Performance view and the
VM timeline (Chrome trace JSON), and warns every 10 s while it waits.

Debug builds answer service extensions, which the Dart MCP server's `vm_service callMethod` and
DevTools can call:

| Extension | Answer |
| --- | --- |
| `ext.listenjar.log` | Recent records; `since` a sequence number, `level` (default FINE), `logger` a name prefix |
| `ext.listenjar.running` | Traced work not finished yet, oldest first |
| `ext.listenjar.state` | Account plan, what plays, Up Next, downloads, links waiting, the YouTube.js release in use (no names or email) |
| `ext.listenjar.control` | Drives the app by `action` (play, mute, open, tap, key, drag, scroll, window, signIn, checkout…; [log.dart](packages/desktop/lib/log.dart) lists them all), then answers as `state` does |
| `ext.listenjar.screenshot` | The window as drawn now, a PNG; `scale` (1 for logical pixels); answers its `path` |

To drive a running debug build from the Dart MCP:

1. `dtd connect` with the URI `app:dev` prints (`--print-dtd`), or `vm_service connect` with the
   VM service's `ws://` address. `vm_service callMethod getVM` names the `main` isolate, which
   every `ext.listenjar.*` call takes.
2. `control {action: mute}` before anything plays: the listener's own mute, which the speaker shows
   and the app keeps. `player.muted` in its answer says whether it's silent.
3. `hot_reload` after an edit, with the same `appUri`. A change to how a sheet or dialog
   opens (its route) shows once it opens again.
4. `screenshot` writes inside the sandbox's container, not the temp directory a shell sees:
   `~/Library/Containers/com.listenjar.desktop.dev/Data/tmp/listenjar-screenshot.png`.

`tap` finds a button by its tooltip or the text on it, where this layout put it. `key` reaches
what has focus even with the window behind others: it puts back the focus Flutter parked as the
window lost it, and lets go of keys Flutter still believes held (Command, after Command-Tab).

SEVERE records and uncaught async errors are reported as Flutter errors, so they show where
runtime errors show (the MCP's `get_runtime_errors`).

## Native code

Native code lives as long as the process; Dart lives as long as Flutter's engine, which every platform
ends before the process as the app quits, and a hot restart replaces. What native code calls after that
mustn't end the process.

iOS takes the scene of an app in the background, too, and a `FlutterViewController`'s own engine goes
with it. So the app's one engine is the app delegate's
([AppDelegate.swift](packages/desktop/ios/Runner/AppDelegate.swift)), and the scene's window only shows
it ([SceneDelegate.swift](packages/desktop/ios/Runner/SceneDelegate.swift)): the sound, the lock screen
and the downloads go on without a window, and the next one has the app as it was left.

- It tells Dart something through a Dart port, which does nothing once Dart is gone: FFIgen's
  `listener` blocks on iOS ([native/runner_ios.g.m](packages/desktop/native/runner_ios.g.m)), JNIgen's
  `$async` methods on Android, and method channels on the rest.
- What tells Dart otherwise is taken back as its isolate ends, by a native finalizer
  ([player_end.dart](packages/desktop/lib/player_end.dart)).
- What waits for Dart (a shared link) stays in the runner until Dart takes it, and the next Dart does if
  this one is gone.

`moon run app:callbacks` ([tool/callbacks.dart](tool/callbacks.dart)) refuses the rest, in the app and in
the packages it ships, and so does every release. A package it names needs its native half read before
it's added there with what makes it safe.

## Icons

[resources/icon.svg](resources/icon.svg) is the one source. `moon run app:icons` renders it
for macOS, Windows, Android and Linux: as is for release and profile builds, and with a red
DEBUG ribbon for debug builds, the tray's included, so a dev build never passes for the
installed app. iOS gets one opaque, full-bleed 1024 px icon, without the ribbon, as iOS rounds
the corners itself. The web gets its favicon (the tile alone, edge to edge), the manifest's icons
as the desktop's, and full-bleed maskable ones, which iOS also takes for the home screen.

## Configuration

There are two configurations, in [config.dart](packages/desktop/lib/config.dart), and no
settings besides them:

- Debug builds call a local backend on `http://localhost:8787` and sign in through the local
  website on `http://localhost:3000`.
- Release builds call `https://api.listenjar.com` and sign in through `https://listenjar.com`.

What is built but not offered is behind a flag in [features.dart](packages/desktop/lib/features.dart).

## Design

The app wears listenjar.com's design system, recorded in the listenjar monorepo's
DESIGN.md, with this repo's [DESIGN.md](DESIGN.md) as the app's own layer on it: artwork-led
show pages, glass controls, motion driven by the finger. The tokens live in
[theme.dart](packages/desktop/lib/theme.dart) (tokens, type, buttons, panels) and
[marks.dart](packages/desktop/lib/marks.dart) (the logo and icons, drawn from the website's
paths). Change a token on the website, change it here.

## Signing in

The app signs in by itself ([signin.dart](packages/desktop/lib/signin.dart), public.yaml), in
listenjar.com's three ways: an email and password, a passkey through the platform's own prompt,
or Google, which follows [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252): the app listens on
a random `127.0.0.1` port, opens Google in the default browser, and trades the one-time code
Google brings back for its own token, proving with PKCE that it started the sign-in. The page
the browser lands on opens `listenjar://sign-in` (`listenjar-dev://` in debug builds), which
each platform's runner registers, to bring the app back to the front. iOS suspends an app seconds
after Safari covers it, and takes the port it listens on; so there Google's page is over the app
instead, in the system's sign-in browser, which has Safari's cookies
([SignInPage.swift](packages/desktop/ios/Runner/SignInPage.swift)), and an app that slept while the
person went for a code listens on the port again. The token lives in the system credential store
(Keychain, Credential Manager, Secret Service or the Android Keystore); "Sign out" revokes and
forgets it, and empties the library ([Syncing](#syncing)).

The macOS app runs on macOS 13.0, the oldest Flutter compiles native code for, but the passkeys
plugin needs 13.5: below it the runner registers none
([AppDelegate.swift](packages/desktop/macos/Runner/AppDelegate.swift)) and the app offers the
other two. A new minimum goes in three places: `MACOSX_DEPLOYMENT_TARGET` in the Xcode project,
`minimumSystem` in [release.ts](tool/release.ts), which Sparkle reads, and the website's
download page (`apps/web/src/lib/downloads.ts` in the monorepo).

## Signing in to YouTube

YouTube shows some videos, and at times any video, only to people who are signed in: "Sign in to
confirm you're not a bot". Where it says so, the app has a button, and Settings has the account
([youtube_sign_in.dart](packages/desktop/lib/youtube_sign_in.dart)). The approach is
[ytm-rs](https://github.com/grapedjuice/ytm-rs)'s, in code of our own (its licence is the GPL, ours the MPL).

The listener signs in on Google's own page, in the system's web view, and the app takes the cookies
that page leaves for youtube.com once `SAPISID` is among them. It never sees the password, and the web
view keeps nothing after:

| Platform | The web view |
| --- | --- |
| iPhone, iPad, Mac, Android | webview_flutter's, in the app, emptied before and after |
| Windows | WebView2, InPrivate, in a window of the runner's ([youtube_sign_in.cpp](packages/desktop/windows/runner/youtube_sign_in.cpp)), with Edge's device-bound sessions off: they'd tie the cookies to that browser |
| Linux | WebKitGTK 4.1, ephemeral, in a window of the runner's ([youtube_sign_in.cc](packages/desktop/linux/runner/youtube_sign_in.cc)), loaded only then; without it the app says which package to install |
| A browser | None: a page can't read youtube.com's cookies |

Google asks for a passkey first where the browser has them. An iPhone's or a Mac's web view says it
does, though iOS and macOS keep passkeys for browsers and for a site's own app, so that step only fails:
`YouTubeSignIn.swift` in both runners takes `PublicKeyCredential` away before the page's scripts run, and
Google asks for the password or another device. Android's web view and WebKitGTK say they have none, and
WebView2 has Windows Hello's.

The cookies live in the system credential store ([youtube_account.dart](packages/desktop/lib/youtube_account.dart))
and go to YouTube and Google alone. [youtube.dart](packages/desktop/lib/youtube.dart) uses them as little
as it can:

- Everyone's session, signed out, is asked first. The account, in a YouTube.js session of its own, is
  asked only for what that one was refused, and first for ten minutes after a bot check.
- It plays as YouTube's TV app does (`TV_DOWNGRADED`, then `TV`), as a signed-in web client gets no
  plain streams. The TV app has a player script and signature timestamp of its own, and the fork solves
  its challenges apart from the web's (`TvPlayerScript.ts`), reading the script a few statements at a
  time: the syntax tree of all 3.4 MB is more than a phone's engine may hold (384 MB, `engine.dart`).
  youtube-web-mock's script is tiny, so a change there needs trying on YouTube's own. It takes 10 to
  20 seconds on a Mac, once for each player YouTube releases, so the app does it at launch for who's
  signed in, and right after they sign in (`warmUpAccount`).
- Without YouTube Premium the media servers answer 403 until the ads before the video would be over,
  so its start waits for that, at most 45 seconds.
- YouTube replaces the cookies as it answers, and Google on asking (`RotateCookies`), before a request
  that comes ten minutes after the last time. What they send is kept.
- YouTube has signed the account out only once its own page says so twice, a minute apart. The app
  then asks to sign in again.

Signing out of Listenjar, or in as someone else, forgets the YouTube account too.
[youtube_sign_in_test.dart](packages/desktop/ui_test/youtube_sign_in_test.dart) goes through it all against
youtube-web-mock, with a stand-in for the web view.

## Patches

[Shorebird](https://docs.shorebird.dev/code-push/) changes the Dart of the release that's out where
it's installed, on every platform but Linux on arm64: Mac, Windows, x64 Linux, Android, and iPhone and iPad by TestFlight. A commit
asked for patches it when all that changed since that release is Dart (`packages/*/lib`,
`public.yaml`, `duckfunnel.yaml`, `diagnostics.yaml`, `pricing/`), ships in no build (docs, UI tests), or is a newer
Shorebird, which builds the patch and changes nothing the release runs, or is what makes and sends a
release (`.github`, tool/release-tag.sh, tool/testflight.ts); tool/patchable.sh names the paths and
decides, for `moon run app:ships`, which says it beforehand, as for the release itself.
Anything else takes the next release: native code, an asset (a SQL migration is one, and an icon of
Material's the release doesn't use: Shorebird patches assets on Android and iOS alone, and a patch
goes to every platform), a package, a tool, the YouTube.js or QuickJS submodule, and the
Dart that is hot, which that script lists too (a changed string there is a changed function, so wording takes a release as well). iOS runs no code Apple hasn't signed, so there what a patch
changed runs in an interpreter, many times slower: slow enough to notice where a byte, a sample, a
pixel or a row at a time is worked through, or every frame of a gesture. New code like that joins the
list. It takes a release, too, until all of the newest version's run has succeeded (published, and
sent to TestFlight, which the GitHub release doesn't wait for), and 60 days after the last release, as
TestFlight's builds last 90.

Linux on arm64 takes no patches: Shorebird builds Linux for x64 only
([issue](https://github.com/shorebirdtech/shorebird/issues/3373)). Its installs get what a patch
changed with the next release they download.

iPhone and iPad run the version Apple has approved last, often an older one than is out, and a patch
is of one version. So testers get the patches of a release once Apple has approved it: they update to
it, and its patch runs from its second start. A patch made before that waits for them. The ios job
makes none of a release that isn't on TestFlight, that Apple rejected or whose build has expired (`node tool/testflight.ts
reaches`): the next release is made instead. The builds from before Shorebird take none.

What to compare with is always the release that's out, never the patch before. A patch is all the Dart
since it, on top of nothing else, and takes the place of the patch before. So when a newer commit takes the
place of one still waiting, its patch has all of their changes, or its release has.

1. tool/release-tag.sh tags `vX.Y.Z-patch.N`, on a commit that has the release's own version, and
   dispatches [release.yaml](.github/workflows/release.yaml) on it as for a release.
2. Each platform's job builds with `node tool/build.ts patch`, on the same image and with the same tools as
   its release. Shorebird sends the difference to its staging track, where no install looks. It
   refuses one with native code or assets that differ, which the paths miss when an image's Xcode has
   moved on, say, and an iOS one that leaves more than 5% of the app to the interpreter
   ([tool/build.ts](tool/build.ts)).
3. Once every platform's is there, the promote job puts them on the stable track. If any was refused, or
   GitHub had no machine for it, none is, and version.yaml makes the next release of the same commit
   instead, under the same yes.

The app's engine looks for a patch as it starts, and downloads it beside whatever else it does; the
app runs it from its next start, which Library and Settings offer as "Restart to update" on a Mac,
Windows, Linux and Android, whose runners start the app again (`restart` on `listenjar/updates`); an
iPhone or iPad can't, and says to close the app and open it again. [patches.dart](packages/desktop/lib/patches.dart) looks every hour
too, as the app stays open for weeks in the tray. Settings' updates and a support email say which patch runs,
as `0.2.33 (patch 4)`, and `ext.listenjar.state` which is next. The Settings switches for new
versions don't stop patches. An engine that can't start a patch goes back to the one before.

A new version on Android is a dialog once a day, then a card on Listen Now, Library and Settings until it's
installed or skipped ([patch_notice.dart](packages/desktop/lib/patch_notice.dart)). Update there looks
for the newest release first, so a listener told that a fix is out gets that release and not the one found this
morning ([apk_updates.dart](packages/desktop/lib/apk_updates.dart)).

Undo one with `mise exec -- shorebird patches rollback --release-version X.Y.Z+N --patch-number P` (iOS's is a patch of X.Y.0+N)
in `packages/desktop`, once per platform's patch: installs drop it as they would take one. Then fix
master, and release that: the next patch carries all of it again. `shorebird patches list` and the
[console](https://console.shorebird.dev) show what is out.

A release is built by Shorebird's own copy of the Flutter that mise.toml pins, so a new Flutter needs
one Shorebird has (`shorebird flutter versions list`). mise installs Shorebird
([tool/mise-shorebird](tool/mise-shorebird)), only ever the version and commit its
[pin.lua](tool/mise-shorebird/lib/pin.lua) names, which mise.toml names too: on Windows mise asks for
the newest Shorebird, whatever mise.toml says, so the plugin offers no other. Only GitHub Actions' tagged builds use it: what
`moon run` builds on your machine takes no patches. Shorebird takes a version once on each platform, so a
release that failed after its build isn't rerun: `moon run app:release` with the same commit gives it the
next version.

Shorebird refuses to make a patch with a Shorebird too old for the release's Flutter: macOS on Flutter
3.50.1 needs 1.6.153 or newer, as Apple Silicon runs its patches linked. That fails the patch, and
version.yaml makes a release instead. So raise pin.lua with mise.toml and mise.lock when a patch says
`cli_flutter_incompatible`, or a few times a year as Shorebird stops taking old ones: that alone is a patch.

The app's ID at Shorebird ([shorebird.yaml](packages/desktop/shorebird.yaml)) is in every release, and no
secret. The API key is (`SHOREBIRD_TOKEN`, above): who has it can change every install's code. Shorebird signs
patches with a key it keeps, and the app checks that signature as it downloads one and at every start: one
changed on disk since, which other programs on a desktop can do, isn't run.

On a Mac that takes the entitlement to run code no signature of Apple's covers
([Release.entitlements](packages/desktop/macos/Runner/Release.entitlements)), as Shorebird's engine maps
the patch itself: without it macOS kills the app that starts one, and `allow-jit` or
`disable-library-validation` don't do instead. Only the app's own executable has it, and it stays in the
sandbox, with library validation.

## What the app talks to

Feeds and episode files come from each podcast's own host. Podcast search and the charts go to
Apple's directory (`itunes.apple.com`, `rss.marketingtools.apple.com`), and YouTube search and
videos to YouTube, and to Google (`accounts.google.com`, `accounts.youtube.com`) for a listener who
[signs in to YouTube](#signing-in-to-youtube). The Listenjar API only when you're signed in. A release counts its use on
Listenjar's duckfunnel ([analytics.dart](packages/desktop/lib/analytics.dart)), which
[duckfunnel.yaml](duckfunnel.yaml) describes: `packages/analytics/api/openapi.yaml` in the monorepo,
copied by `moon run root:analytics-sync`. GitHub Actions builds its client in (the `LISTENJAR_ANALYTICS`
secret, `https://<id>:<secret>@<host>`); a build without one counts nothing, asks nothing and has no
switch. To try it, give a build a duckfunnel of your own:
`LISTENJAR_ANALYTICS=http://<id>:<secret>@localhost:8080 moon run app:dev`. An event says no more than
the website's privacy page does. A release also asks Shorebird for its [patches](#patches)
(`api.shorebird.dev`, `cdn.shorebird.cloud`) as it starts and every hour, sending its version, platform
and patch and a random ID of the install, and tells it whether a patch it downloaded works. It also reports,
whatever the listener said of counting, the errors it logs to `kaput.listenjar.com`, the error tracker
Listenjar runs itself ([kaput](https://github.com/meoyawn/kaput);
[diagnostics.dart](packages/desktop/lib/diagnostics.dart)): their kind, where, and the stack, scrubbed of
what could name a show or a person, with no install ID. The tracker files them under issues, and reads a
build's stacks with what its release told it ([tool/kaput.ts](tool/kaput.ts): the commit, and a web build's
source maps, which the site doesn't serve). A build from source reports nothing.
Nothing else: no other tracing or crash reports; the log stays on the device. The [README](README.md#privacy) says
the same for listeners.
