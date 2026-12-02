# Desktop app

- follow the `impeccable` skill for UI work
- [DESIGN.md](DESIGN.md) is the app's layer on the brand core in the listenjar root's DESIGN.md: artwork-led sleeve pages, glass controls, morphs driven by the finger's motion. Where the two differ, this layer wins
- every key goes through [keys.dart](packages/desktop/lib/keys.dart): give a widget `Keys`, never `Shortcuts`, `CallbackShortcuts` or `Focus.onKeyEvent`
- verify in the desktop build, for speed; build for mobile and spawn a simulator or emulator only when a check is specific to iOS or Android
- native code outlives Dart: follow the `dart` skill's FFI rules and DEVELOPMENT.md's Native code; never give it a `NativeCallable` or `Pointer.fromFunction`, and read a package's native half before adding or upgrading it
- never use SQLite triggers: the writes that must keep rows in step do it themselves, in [library.dart](packages/desktop/lib/library.dart)
- a framework's bug is worked around only as a last resort, to avoid patching Flutter or Shorebird, and only in a `Workarounds` file: [macOS](packages/desktop/macos/Runner/Workarounds.swift). Each workaround names the framework version it's for and the fix it waits for; when you upgrade that framework, delete the ones it fixes and update the version on the rest
