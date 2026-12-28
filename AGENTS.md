# Desktop app

- follow the `impeccable` skill for UI work
- [DESIGN.md](DESIGN.md) is the app's layer on the brand core in the listenjar root's DESIGN.md: artwork-led sleeve pages, glass controls, morphs driven by the finger's motion. Where the two differ, this layer wins
- every key goes through [keys.dart](packages/desktop/lib/keys.dart): give a widget `Keys`, never `Shortcuts`, `CallbackShortcuts` or `Focus.onKeyEvent`
- verify in the desktop build, for speed; build for mobile only when a check is specific to it: iOS in a simulator, Android in `apksim`, which IS PART OF THE ANDROID CLI, the `android` command of the SDK [mise.toml](mise.toml) pins (below). Never install, download or start Google's Android emulator or its system images
- `apksim`: `MISE_EXEC_AUTO_INSTALL=0 ANDROID_CLI_APKSIM=1 mise exec -- android apksim -- <apk> --renderer software --anr-timeout 0` (without that variable it stays hidden; `-- --help` for the rest).
  - Give it a release APK: a profile one crashes as Flutter starts. Point a test build at your own servers with `--dart-define=LISTENJAR_API=…`, `LISTENJAR_WEB`, `LISTENJAR_RSS` and `LISTENJAR_ERRORS`, or it talks to production, and sign it with your debug key (`ANDROID_KEYSTORE_PATH=~/.android/debug.keystore ANDROID_KEYSTORE_PASSWORD=android ANDROID_KEY_ALIAS=androiddebugkey`)
  - Type with `input <instance> key A B AT PERIOD`: `input text` never reaches Flutter's fields, and `4` is Android's Back
  - A WebView's page runs there and takes taps, but is never painted: its look needs a real phone
- native code outlives Dart: follow the `dart` skill's FFI rules and DEVELOPMENT.md's Native code; never give it a `NativeCallable` or `Pointer.fromFunction`, and read a package's native half before adding or upgrading it
- never use SQLite triggers: the writes that must keep rows in step do it themselves, in [library.dart](packages/desktop/lib/library.dart)
- a framework's bug is worked around only as a last resort, to avoid patching Flutter or Shorebird, and only in a `Workarounds` file: [macOS](packages/desktop/macos/Runner/Workarounds.swift). Each workaround names the framework version it's for and the fix it waits for; when you upgrade that framework, delete the ones it fixes and update the version on the rest
- TestFlight keeps one version, and only its build number goes up: 0.3.0 (149), 0.3.0 (150). Apple reviews the first build of a version in full, so never raise X.Y in `packages/desktop/pubspec.yaml` unless the user asks. Say an iPhone's build as TestFlight does, 0.3.0 (149), not by its release, 0.3.1
- a push to master ships nothing. A release or a patch goes out only on the user's yes in chat: show them what `moon run app:ships` says, and once they say yes to it, run `moon run app:release -- <commit>` with that commit. All of master before it goes too, so what isn't ready stays off master
- every release gets its iOS build to testers by itself ([DEVELOPMENT.md](DEVELOPMENT.md)'s Releases): when one doesn't get there, fix the workflow, not just the build
