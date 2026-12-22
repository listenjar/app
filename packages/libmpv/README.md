# libmpv

What plays everything in the app, on every platform but the web: mpv 0.42.0 with FFmpeg 9.1, libplacebo, libass
and dav1d inside, in one library per platform. [build.sh](build.sh) builds each from its authors' own sources,
pinned by their digests, into a local package of the name media_kit's has, which takes that one's place:

| | Package | For |
| --- | --- | --- |
| `moon run app:libmpv-macos` | [media_kit_libs_macos_video](../media_kit_libs_macos_video) | arm64, x64 |
| `moon run app:libmpv-ios` | [media_kit_libs_ios_video](../media_kit_libs_ios_video) | devices, and Apple silicon's Simulator |
| `moon run app:libmpv-android` | [media_kit_libs_android_video](../media_kit_libs_android_video) | arm64-v8a, armeabi-v7a, x86_64 |
| `moon run app:libmpv-windows` | [media_kit_libs_windows_video](../media_kit_libs_windows_video) | x64, arm64; built on a Mac or Linux, by zig |
| `moon run app:libmpv-linux` | [media_kit_libs_linux](../media_kit_libs_linux) | the machine's own architecture, on Linux |

moon caches them, and whatever builds the app for a platform runs its own first. On Windows, which moon's scripts
don't run on, copy `media_kit_libs_windows_video/windows/libmpv` from a Mac or Linux.

## Why our own

media_kit's have FFmpeg 6.0 or a little newer, which decodes YouTube's VP9 and AV1 (all it has above 1080p) in
software on Apple's, and loses its place after a jump in an HLS stream: the sound plays from up to a segment too
soon, or an MP4 segment is read on to the stream's end. A Linux had whichever libmpv it came with, or none. This is
the same everywhere, and lands where it's sent.

mpv and FFmpeg are built without their GPL parts, so all of it is LGPL or more permissive, and stays a library of
its own for that.

## What's patched

- [ffmpeg-hls-lands-where-sent](patches/ffmpeg-hls-lands-where-sent.patch): after a jump in an HLS stream, FFmpeg
  skips what comes before it until a packet with no time, which AAC in MPEG-TS has from its second frame on, so it
  played from the segment's start.
- [ffmpeg-mbedtls-trusts-the-system](patches/ffmpeg-mbedtls-trusts-the-system.patch), Android and Linux: `https`
  there is mbedTLS, which knows no certificates of its own. Apple's and Windows' own TLS has the system's.
- [ffmpeg-ios-10-bit](patches/ffmpeg-ios-10-bit.patch): HDR video in hardware on iPhone and iPad.
- [mpv-ios-session-is-the-apps](patches/mpv-ios-session-is-the-apps.patch): the iPhone's audio session is the app's.
- [mpv-java-vm](patches/mpv-java-vm.patch), Android: how media_kit gives FFmpeg the device's decoders.
- [mpv-gl-without-cocoa](patches/mpv-gl-without-cocoa.patch), macOS, and
  [mpv-vaapi-without-drm](patches/mpv-vaapi-without-drm.patch), Linux: decoding in hardware without mpv's own
  windows, which a library drawing into another app's has no use for.
- [mpv-library-without-resources](patches/mpv-library-without-resources.patch),
  [libplacebo-without-resources](patches/libplacebo-without-resources.patch) and
  [freetype-without-resources](patches/freetype-without-resources.patch), Windows: no icon or version, for which zig
  has no ready compiler.
- [mpv-with-zigs-windows](patches/mpv-with-zigs-windows.patch), Windows: a system library by the name zig has it by,
  and mpv's Direct3D helpers, which its decoding needs too, built without its own Direct3D windows.

## A newer version

Change its line in `build.sh`, and see that the patches still apply. No test plays through libmpv, so in the app, on
each platform: play and jump around a podcast from an `https` host, one with an HLS video, and a YouTube video.

Drop all of this once media_kit's own builds have an FFmpeg that does the same.
