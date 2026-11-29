#!/usr/bin/env bash
# `flutter`, with what it compiles native code from the same in every shell
# (moon's macOS tasks run it). Dart's build hooks recompile all native code,
# cnativeapi's minute of C++ included, when PATH, TMPDIR or a compiler's
# variable differs from the build before (hooks_runner's
# includeHookEnvironmentVariable): they do between a terminal, an agent's
# shell and an IDE, with no source changed. Proxies pass through.
set -euo pipefail

flutter="$(mise which flutter 2>/dev/null || command -v flutter)"
PATH=/usr/bin:/bin:/usr/sbin:/sbin
TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)"
export PATH TMPDIR
unset TMP TEMP ANDROID_HOME ANDROID_NDK ANDROID_NDK_HOME ANDROID_NDK_LATEST_HOME ANDROID_NDK_ROOT GOPATH LIBCLANG_PATH
for name in $(compgen -e); do
  case "$name" in
    CARGO_* | CCACHE_* | CONAN_* | DOTNET_* | NIX_* | NUGET_* | RUSTUP_*) unset "$name" ;;
  esac
done
exec "$flutter" "$@"
