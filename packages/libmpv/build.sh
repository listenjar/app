#!/usr/bin/env bash
# Builds libmpv from its authors' own sources, each pinned by its digest, with
# FFmpeg and the rest inside it, for one platform's media_kit_libs_* package
# (README.md says why it's our own build, and what's in it):
#
#   build.sh macos    on a Mac: arm64 and x64
#   build.sh ios      on a Mac: devices, and Apple silicon's Simulator
#   build.sh android  on a Mac or Linux: arm64-v8a, armeabi-v7a and x86_64
#   build.sh windows  on a Mac or Linux, with zig: x64 and arm64
#   build.sh linux    on Linux, for the architecture and glibc it runs on
#
# `moon run app:libmpv-<platform>` runs it, and caches what it makes.
#
# LGPL: neither mpv nor FFmpeg is built with its GPL parts.
set -euo pipefail

platform="${1:?Usage: build.sh macos|ios|android|windows|linux}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
packages="$(dirname "$root")"
# Not in a package, all of which Flutter copies for Xcode.
work="${LIBMPV_WORK:-$packages/../build/libmpv}"
mkdir -p "$work/downloads"
work="$(cd "$work" && pwd)"
mpv_version=0.42.0
min_macos=12.0
min_ios=15.0
min_android=24
ndk_version=28.2.13676358

sources=(
  "ffmpeg-9.1 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz"
  "mpv-$mpv_version bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd https://github.com/mpv-player/mpv/archive/refs/tags/v$mpv_version.tar.gz"
  "libplacebo-7.387.0 f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5 https://github.com/haasn/libplacebo/archive/refs/tags/v7.387.0.tar.gz"
  "dav1d-1.5.5 ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e https://downloads.videolan.org/pub/videolan/dav1d/1.5.5/dav1d-1.5.5.tar.xz"
  "libass-0.17.5 2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz"
  "freetype-2.15.0 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5 https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz"
  "fribidi-1.0.18 1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f https://github.com/fribidi/fribidi/releases/download/v1.0.18/fribidi-1.0.18.tar.xz"
  "harfbuzz-15.2.0 e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz"
)
# TLS where the system has none for C: Android and Linux.
mbedtls="mbedtls-3.6.8 bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.8/mbedtls-3.6.8.tar.bz2"
# Every other system has it: Windows.
zlib="zlib-1.4 4f11c512053d7bab8d9e9b89bde3575add3e4c50a383b42ef6cb837035fc5a7c https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.xz"
# Only headers. libplacebo reads Vulkan's even where Vulkan is off.
vulkan="vulkan-headers e5c30210ffe513138552c12f5e3cc98224c9982df6ed93a4b7c76e7a8524ac1e https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/vulkan-sdk-1.4.370.0.tar.gz"
nvidia="nv-codec-headers 86d15d1a7c0ac73a0eafdfc57bebfeba7da8264595bf531cf4d8db1c22940116 https://github.com/FFmpeg/nv-codec-headers/archive/refs/tags/n13.0.19.0.tar.gz"
egl="egl-headers 30de85cedb5be74632ac283c9a645705016e2779845fc4e15d8bea0dd0ad44c4 https://github.com/KhronosGroup/EGL-Registry/archive/aa39a34729e6d20b0b982e279c351976a5c91075.tar.gz"
angle="19067ae1c632f194859591f173cb8bc2db562489847b118fc7e61f3ef8831435 https://raw.githubusercontent.com/google/angle/451edde13e986ae91bd72a421743c895b2b82f5b/include/EGL/eglext_angle.h"
# Apple's and Android's C++ libraries can't read a floating-point number from
# text, which libplacebo needs: this one header can.
fast_float="2ddd7c80bd601c65a55d4dff9a82791f030df877311af2c56d12fe21603ba97e https://github.com/fastfloat/fast_float/releases/download/v9.0.1/fast_float.h"
# What media_kit's Dart reaches Android's Java through.
android_helper="5116677cae597015cf0c7481fa6db2b071355f11663fb42840aeec04b528286b https://raw.githubusercontent.com/media-kit/media-kit-android-helper/42054e5d479f39ccbb0ae604862e2bcaf59b74c2/app/src/main/cpp/native-lib.cpp"

meson() {
  uvx --quiet --from meson==1.9.1 --with ninja==1.13.0 --with jinja2==3.1.6 meson "$@"
}
cores="$(getconf _NPROCESSORS_ONLN)"

fetch() { # file digest url
  if ! echo "$2  $1" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -sSL --fail --retry 3 -o "$1.part" "$3"
    echo "$2  $1.part" | shasum -a 256 -c - >/dev/null || { echo "$3 isn't what it was: $(shasum -a 256 "$1.part")" >&2; exit 1; }
    mv "$1.part" "$1"
  fi
}

case "$platform" in
  macos) targets=(macos-arm64 macos-x86_64) ;;
  ios) targets=(ios-arm64 iossimulator-arm64) ;;
  android) targets=(android-arm64-v8a android-armeabi-v7a android-x86_64); sources+=("$mbedtls") ;;
  windows) targets=(windows-x64 windows-arm64); sources+=("$zlib") ;;
  linux)
    case "$(uname -m)" in aarch64 | arm64) targets=(linux-arm64) ;; *) targets=(linux-x64) ;; esac
    sources+=("$mbedtls")
    ;;
  *) echo "No libmpv for $platform." >&2; exit 1 ;;
esac

# Built already, by this same script: CI's cache holds only what it makes.
package="$packages/media_kit_libs_${platform}_video"
[[ $platform == linux ]] && package="$packages/media_kit_libs_linux"
key="$platform $(cat "$root/build.sh" "$root"/patches/*.patch | shasum -a 256 | cut -c1-64)"
[[ "$(cat "$package/libmpv.built" 2>/dev/null)" == "$key" ]] && exit

include="$work/$platform-include"
rm -rf "${work:?}/${platform:?}-include"
mkdir -p "$include/fast_float"
fetching=()
for source in "${sources[@]}" "$vulkan" "$nvidia" "$egl"; do
  read -r name digest url <<<"$source"
  fetch "$work/downloads/$name.tar" "$digest" "$url" &
  fetching+=($!)
done
fetch "$work/downloads/fast_float.h" $fast_float &
fetching+=($!)
fetch "$work/downloads/eglext_angle.h" $angle &
fetching+=($!)
fetch "$work/downloads/android_helper.cpp" $android_helper &
fetching+=($!)
for job in "${fetching[@]}"; do wait "$job"; done
cp "$work/downloads/fast_float.h" "$include/fast_float/"
tar -xf "$work/downloads/vulkan-headers.tar" -C "$include" --strip-components 2 "Vulkan-Headers-vulkan-sdk-1.4.370.0/include"

# What plays: podcasts' and YouTube's formats, and what a listener's own files may be.
ffmpeg_parts=(
  --enable-decoder='aac*,ac3,alac,als,ape,atrac*,dca,dsd*,eac3,flac,gsm*,mp1*,mp2*,mp3*,mpc*,opus,pcm*,ra*,ralf,shorten,tak,tta,vorbis,wavpack,wma*'
  --enable-decoder=av1,h263,h263i,h263p,h264,hevc,libdav1d,mjpeg,mpeg1video,mpeg2video,mpeg4,msmpeg4v1,msmpeg4v2,msmpeg4v3,theora,vp8,vp9,wmv1,wmv2,wmv3
  --enable-parser='aac*,ac3,av1,cook,dca,flac,gsm,h263,h264,hevc,mjpeg,mpeg4video,mpegaudio,mpegvideo,opus,tak,vorbis,vp8,vp9'
  --enable-demuxer='aac,ac3,aiff,ape,asf,au,av1,avi,caf,concat,data,dsf,dts,eac3,flac,flv,h264,hevc,hls,live_flv,loas,m4v,matroska,mjpeg,mov,mp3,mpc*,mpegps,mpegts,mpegvideo,ogg,pcm*,rm,shorten,tak,truehd,tta,wav,wv,xwma'
  --enable-protocol=async,cache,crypto,data,file,http,httpproxy,https,pipe,subfile,tcp,tls
  --enable-filter=equalizer,overlay
)

# What a target is built with: its compilers, FFmpeg's options and mpv's.
# Everything but the system's own libraries goes in libmpv.
describe() { # target
  arch="${1#*-}"
  # Each to the source its name starts with.
  patches=(ffmpeg-hls-lands-where-sent)
  link=(-Wl,--gc-sections -Wl,--exclude-libs,ALL)
  flags=(-fPIC -ffunction-sections -fdata-sections)
  objc=
  system_pc=
  debug=--disable-debug
  case "$1" in
    macos-* | ios-* | iossimulator-*)
      cpu=$arch; [[ $arch == arm64 ]] && cpu=aarch64
      case "$1" in
        macos-*) sdk=macosx; triple="$arch-apple-macos$min_macos"; subsystem=macos ;;
        ios-*) sdk=iphoneos; triple="$arch-apple-ios$min_ios"; subsystem=ios ;;
        *) sdk=iphonesimulator; triple="$arch-apple-ios$min_ios-simulator"; subsystem=ios-simulator ;;
      esac
      objc=1
      cc="$(xcrun -f clang)"; cxx="$(xcrun -f clang++)"
      ar="$(xcrun -f ar)"; ranlib="$(xcrun -f ranlib)"; strip="$(xcrun -f strip)"
      # mpv looks for the Mac's unless it's told.
      MACOS_SDK="$(xcrun --sdk $sdk --show-sdk-path)"; export MACOS_SDK
      flags=(-target "$triple" -isysroot "$MACOS_SDK")
      link=(-Wl,-dead_strip "-Wl,-exported_symbol,_mpv_*" -lc++)
      host="system = 'darwin'
subsystem = '$subsystem'
kernel = 'xnu'"
      # TLS is the system's, which checks certificates against the system's own.
      ffmpeg=(--target-os=darwin --enable-zlib --enable-audiotoolbox --enable-videotoolbox --enable-securetransport
        --enable-hwaccel=av1_videotoolbox,h263_videotoolbox,h264_videotoolbox,hevc_videotoolbox,mpeg1_videotoolbox,mpeg2_videotoolbox,mpeg4_videotoolbox,vp9_videotoolbox)
      ass=(-Dcoretext=enabled)
      # What VideoToolbox decodes goes to media_kit's OpenGL.
      mpv=(-Diconv=enabled -Dzlib=enabled -Dplain-gl=enabled)
      if [[ $1 == macos-* ]]; then
        patches+=(mpv-gl-without-cocoa)
        mpv+=(-Dcoreaudio=enabled -Dgl-cocoa=enabled -Dvideotoolbox-gl=enabled)
      else
        patches+=(ffmpeg-ios-10-bit mpv-ios-session-is-the-apps)
        mpv+=(-Daudiounit=enabled -Dios-gl=enabled)
        # mpv leaves these to its player's own app.
        link+=(-framework AVFoundation -framework OpenGLES)
      fi
      ;;
    android-*)
      ffmpeg=()
      case "$arch" in
        arm64-v8a) triple=aarch64-linux-android; cpu=aarch64 ;;
        armeabi-v7a) triple=armv7a-linux-androideabi; cpu=arm; ffmpeg=(--cpu=armv7-a) ;;
        x86_64) triple=x86_64-linux-android; cpu=x86_64 ;;
      esac
      local bin; bin="$(echo "$ndk"/toolchains/llvm/prebuilt/*/bin)"
      cc="$bin/$triple$min_android-clang"; cxx="$bin/$triple$min_android-clang++"
      ar="$bin/llvm-ar"; ranlib="$bin/llvm-ranlib"; strip="$bin/llvm-strip"
      # Devices with 16 KB memory pages load nothing aligned to less.
      link+=(-lc++_static -lc++abi -Wl,-z,max-page-size=16384)
      host="system = 'android'"
      patches+=(ffmpeg-mbedtls-trusts-the-system mpv-java-vm)
      ffmpeg+=(--target-os=android --enable-zlib --enable-jni --enable-mediacodec --enable-mbedtls --enable-version3
        --enable-decoder=av1_mediacodec,h264_mediacodec,hevc_mediacodec,mpeg2_mediacodec,mpeg4_mediacodec,vp8_mediacodec,vp9_mediacodec)
      ass=(-Drequire-system-font-provider=false)
      mpv=(-Dzlib=enabled -Dopensles=enabled -Daudiotrack=enabled
        -Degl-android=enabled -Dplain-gl=enabled -Dandroid-media-ndk=enabled)
      ;;
    windows-*)
      cpu=x86_64; [[ $arch == arm64 ]] && cpu=aarch64
      cc="$work/zig/$arch-cc"; cxx="$work/zig/$arch-c++"
      ar="$work/zig/ar"; ranlib="$work/zig/ranlib"; strip=true
      # For Windows 10, the oldest Flutter runs on, as zig's is.
      flags=(-ffunction-sections -fdata-sections)
      # Without the last, zig only warns of what's missing.
      link=(-Wl,--gc-sections -lc++ -Wl,--no-allow-shlib-undefined)
      host="system = 'windows'"
      # Disabled, it has FFmpeg link as only GNU's linker can.
      debug=--enable-debug=0
      # TLS is the system's, as on Apple's.
      ffmpeg=(--target-os=mingw32 --enable-w32threads --disable-pthreads --enable-zlib --enable-schannel --enable-d3d11va --enable-dxva2
        --enable-hwaccel=av1_d3d11va,h264_d3d11va,hevc_d3d11va,mpeg2_d3d11va,vp9_d3d11va
        --enable-hwaccel=av1_d3d11va2,h264_d3d11va2,hevc_d3d11va2,mpeg2_d3d11va2,vp9_d3d11va2
        --enable-hwaccel=av1_dxva2,h264_dxva2,hevc_dxva2,mpeg2_dxva2,vp9_dxva2)
      ass=(-Ddirectwrite=enabled)
      # media_kit draws through ANGLE, whose textures Direct3D decodes to.
      patches+=(freetype-without-resources libplacebo-without-resources mpv-library-without-resources mpv-with-zigs-windows)
      mpv=(-Dzlib=enabled -Dwin32-threads=enabled -Dwasapi=enabled -Dgl-win32=enabled -Dplain-gl=enabled
        -Degl-angle=enabled -Dd3d-hwaccel=enabled -Dd3d9-hwaccel=enabled)
      ;;
    linux-*)
      cpu=x86_64; [[ $arch == arm64 ]] && cpu=aarch64
      cc="$(command -v clang)"; cxx="$(command -v clang++)"
      ar="$(command -v ar)"; ranlib="$(command -v ranlib)"; strip="$(command -v strip)"
      link+=(-lstdc++ -Wl,-z,relro -Wl,-z,now)
      host="system = 'linux'"
      # Its own libraries are those a desktop has: sound, OpenGL and VAAPI.
      # NVIDIA's are looked for as it plays.
      system_pc=":$(pkg-config --variable pc_path pkg-config)"
      patches+=(ffmpeg-mbedtls-trusts-the-system mpv-vaapi-without-drm)
      ffmpeg=(--target-os=linux --enable-zlib --enable-vaapi --enable-mbedtls --enable-version3
        --enable-ffnvcodec --enable-nvdec
        --enable-hwaccel=av1_vaapi,h264_vaapi,hevc_vaapi,mpeg2_vaapi,mpeg4_vaapi,vp8_vaapi,vp9_vaapi
        --enable-hwaccel=av1_nvdec,h264_nvdec,hevc_nvdec,mpeg2_nvdec,mpeg4_nvdec,vp8_nvdec,vp9_nvdec)
      ass=(-Drequire-system-font-provider=false)
      mpv=(-Dzlib=enabled -Dalsa=enabled -Dpulse=enabled -Degl=enabled -Dplain-gl=enabled
        -Dvaapi=enabled -Dvaapi-drm=enabled -Dvaapi-wayland=enabled -Dcuda-hwaccel=enabled -Dcuda-interop=enabled)
      ;;
  esac
}

quote() { # as Meson's list
  local out=; for word in "$@"; do out+="'$word',"; done; echo "[${out%,}]"
}

build() ( # target
  describe "$1"
  dir="$work/$1"
  prefix="$dir/prefix"
  rm -rf "${work:?}/${1:?}"
  mkdir -p "$dir/src" "$prefix/lib/pkgconfig" "$prefix/include"
  exec >"$work/$1.log" 2>&1
  set -x
  for source in "${sources[@]}"; do
    tar -xf "$work/downloads/${source%% *}.tar" -C "$dir/src"
  done
  for patch in "${patches[@]}"; do patch -d "$dir/src/${patch%%-*}"-* -p1 <"$root/patches/$patch.patch"; done
  # No path of this machine's in what's built, so that it's the same anywhere.
  flags+=("-ffile-prefix-map=$dir=.")

  objc_binaries=
  [[ $objc ]] && objc_binaries="objc = '$cc'
objcpp = '$cxx'"
  cat >"$dir/cross.ini" <<INI
[binaries]
c = '$cc'
cpp = '$cxx'
$objc_binaries
ar = '$ar'
strip = '$strip'
nasm = '${NASM:-nasm}'
llvm-dlltool = '$work/zig/dlltool'
pkg-config = ['${PKG_CONFIG:-pkg-config}', '--static']
[built-in options]
c_args = $(quote "${flags[@]}" "-I$include")
cpp_args = $(quote "${flags[@]}" "-I$include")
objc_args = $(quote "${flags[@]}")
objcpp_args = $(quote "${flags[@]}")
c_link_args = $(quote "${flags[@]}")
cpp_link_args = $(quote "${flags[@]}")
objc_link_args = $(quote "${flags[@]}")
objcpp_link_args = $(quote "${flags[@]}")
[properties]
needs_exe_wrapper = true
pkg_config_libdir = '$prefix/lib/pkgconfig$system_pc'
[host_machine]
$host
cpu_family = '$cpu'
cpu = '$cpu'
endian = 'little'
INI

  library() { # source option...
    local name=$1; shift
    meson setup "$dir/$name" "$dir/src/$name" --cross-file "$dir/cross.ini" --prefix "$prefix" --libdir lib \
      --buildtype release --default-library static --wrap-mode nofallback -Db_ndebug=true -Db_lundef=true "$@"
    meson compile -C "$dir/$name" -l "$cores"
    meson install -C "$dir/$name" --no-rebuild
  }

  if [[ -d "$dir/src/zlib-1.4" ]]; then
    cd "$dir/src/zlib-1.4"
    for file in *.c; do "$cc" -O2 "${flags[@]}" -c "$file" -o "${file%.c}.o"; done
    "$ar" rcs "$prefix/lib/libz.a" *.o
    cp zlib.h zconf.h "$prefix/include/"
    sed "s|@prefix@|$prefix|; s|@exec_prefix@|$prefix|; s|@libdir@|$prefix/lib|; s|@sharedlibdir@|$prefix/lib|; s|@includedir@|$prefix/include|; s|@VERSION@|1.4|" \
      zlib.pc.in >"$prefix/lib/pkgconfig/zlib.pc"
    cd "$dir"
  fi
  library dav1d-1.5.5 -Denable_tools=false -Denable_tests=false &
  dav1d=$!
  library libplacebo-7.387.0 --auto-features disabled -Ddovi=enabled -Ddemos=false &
  placebo=$!
  library freetype-2.15.0 --auto-features disabled -Dzlib=none &
  freetype=$!
  library fribidi-1.0.18 -Ddocs=false -Dbin=false -Dtests=false &
  fribidi=$!
  library harfbuzz-15.2.0 --auto-features disabled -Dgpu=disabled -Draster=disabled -Dvector=disabled -Dsubset=disabled -Dtests=disabled &
  harfbuzz=$!
  if [[ -d "$dir/src/mbedtls-3.6.8" ]]; then
    # The sound and the picture connect at once: its keys are behind locks.
    perl -pi -e 's{^//(#define MBEDTLS_THREADING_(C|PTHREAD))$}{$1}' "$dir/src/mbedtls-3.6.8/include/mbedtls/mbedtls_config.h"
    make -C "$dir/src/mbedtls-3.6.8/library" -j"$cores" -l"$cores" static APPLE_BUILD=0 CC="$cc" AR="$ar" CFLAGS="-O2 ${flags[*]}"
    cp -R "$dir"/src/mbedtls-3.6.8/include/{mbedtls,psa} "$prefix/include/"
    cp "$dir"/src/mbedtls-3.6.8/library/libmbed{tls,x509,crypto}.a "$prefix/lib/"
  fi
  if [[ $1 == linux-* ]]; then
    mkdir "$dir/nvidia"
    tar -xf "$work/downloads/nv-codec-headers.tar" -C "$dir/nvidia" --strip-components 1
    make -C "$dir/nvidia" PREFIX="$prefix" install
  fi
  wait $freetype; wait $fribidi; wait $harfbuzz
  library libass-0.17.5 --auto-features disabled "${ass[@]}" &
  libass=$!
  wait $dav1d; wait $placebo; wait $libass

  mkdir "$dir/ffmpeg"
  cd "$dir/ffmpeg"
  # Nothing of FFmpeg but what's named here.
  PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig$system_pc" ../src/ffmpeg-9.1/configure \
    --prefix="$prefix" --enable-cross-compile --arch="$cpu" \
    --cc="$cc" --cxx="$cxx" --objcc="$cc" --host-cc=cc --ar="$ar" --ranlib="$ranlib" \
    --extra-cflags="${flags[*]} -I$prefix/include" --extra-objcflags="${flags[*]}" --extra-ldflags="${flags[*]} -L$prefix/lib" \
    --pkg-config="${PKG_CONFIG:-pkg-config}" --pkg-config-flags=--static --x86asmexe="${NASM:-nasm}" \
    --disable-autodetect --disable-everything --disable-programs --disable-doc "$debug" --disable-avdevice \
    --enable-static --disable-shared --enable-pic --enable-network --enable-libdav1d \
    "${ffmpeg[@]}" "${ffmpeg_parts[@]}" || { tail -60 ffbuild/config.log; exit 1; }
  make -j"$cores" -l"$cores" install
  cd "$dir"

  if [[ $1 == windows-* ]]; then
    mkdir "$dir/egl"
    tar -xf "$work/downloads/egl-headers.tar" -C "$dir/egl" --strip-components 2
    cp -R "$dir/egl/"{EGL,KHR} "$prefix/include/"
    cp "$work/downloads/eglext_angle.h" "$prefix/include/EGL/"
  fi
  # Objective-C's links it wherever some of it is that.
  [[ $objc ]] && mpv+=("-Dobjc_link_args=$(quote "${flags[@]}" "${link[@]}")")
  library "mpv-$mpv_version" --auto-features disabled --default-library shared \
    -Dgpl=false -Dcplayer=false -Dlibmpv=true -Dbuild-date=false -Dgl=enabled "${mpv[@]}" \
    "-Dc_args=$(quote "${flags[@]}" "-I$include" "-I$prefix/include")" \
    "-Dc_link_args=$(quote "${flags[@]}" "${link[@]}")"
)

# The targets at once, or one after another where there are few cores.
all() {
  local pids=() failed=() i
  if ((cores < 8)); then
    for target in "${targets[@]}"; do
      build "$target" &
      wait $! || failed+=("$target")
    done
  else
    for target in "${targets[@]}"; do build "$target" & pids+=($!); done
    for i in "${!targets[@]}"; do wait "${pids[$i]}" || failed+=("${targets[$i]}"); done
  fi
  if ((${#failed[@]})); then
    # What failed first, of what ran at once, and where it ended.
    for target in "${failed[@]}"; do
      echo "== $target"
      grep -n -E -m 20 'error:|ERROR|FAILED|undefined (symbol|reference)' "$work/$target.log" || true
      tail -20 "$work/$target.log"
    done >&2
    exit 1
  fi
}

# An Mpv.framework of one target's libmpv, or of several architectures' together.
framework() { # folder plist-key minimum-version target...
  local folder=$1 key=$2 minimum=$3; shift 3
  local name="$folder/Mpv.framework" at resources id dylibs=()
  # Only the Mac's frameworks hold versions.
  if [[ $platform == macos ]]; then
    at="$name/Versions/A"; resources="$at/Resources"; id=@rpath/Mpv.framework/Versions/A/Mpv
  else
    at="$name"; resources="$at"; id=@rpath/Mpv.framework/Mpv
  fi
  mkdir -p "$at/Headers" "$at/Modules" "$resources"
  for target in "$@"; do dylibs+=("$work/$target/prefix/lib/libmpv.2.dylib"); done
  lipo -create "${dylibs[@]}" -output "$at/Mpv"
  install_name_tool -id "$id" "$at/Mpv" 2>/dev/null
  strip -x "$at/Mpv" 2>/dev/null
  cp "$work/$1/prefix/include/mpv/"{client,render,render_gl,stream_cb}.h "$at/Headers/"
  printf '#include "%s.h"\n' client render render_gl stream_cb >"$at/Headers/Mpv.h"
  cat >"$at/Modules/module.modulemap" <<M
framework module Mpv {
  umbrella header "Mpv.h"
  export *
  module * { export * }
}
M
  cat >"$resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Mpv</string>
  <key>CFBundleIdentifier</key><string>io.mpv.libmpv</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Mpv</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$mpv_version</string>
  <key>CFBundleVersion</key><string>$mpv_version</string>
  <key>$key</key><string>$minimum</string>
</dict>
</plist>
PLIST
  if [[ $platform == macos ]]; then
    ln -s A "$name/Versions/Current"
    for part in Mpv Headers Modules Resources; do ln -s "Versions/Current/$part" "$name/$part"; done
  fi
  codesign --force --sign - "$name"
}

# Zipped, as SwiftPM takes it too: moon caches no framework, for its links.
xcframework() { # folder...
  local out="$package/$platform/$(basename "$package")/Mpv.xcframework.zip" args=()
  for folder in "$@"; do args+=(-framework "$folder/Mpv.framework"); done
  xcodebuild -create-xcframework "${args[@]}" -output "$made/Mpv.xcframework" >/dev/null
  (cd "$made" && zip -qryX new.zip Mpv.xcframework)
  mv "$made/new.zip" "$out"
}

# In braces, so bash has read it all before minutes of building: an edit
# meanwhile changes nothing.
{
made="$work/$platform-out"
rm -rf "${work:?}/${platform:?}-out"
mkdir -p "$made"
case "$platform" in
  macos)
    all
    framework "$made/mac" LSMinimumSystemVersion "$min_macos" macos-arm64 macos-x86_64
    xcframework "$made/mac"
    ;;
  ios)
    all
    framework "$made/device" MinimumOSVersion "$min_ios" ios-arm64
    framework "$made/simulator" MinimumOSVersion "$min_ios" iossimulator-arm64
    xcframework "$made/device" "$made/simulator"
    ;;
  android)
    # The NDK Flutter's Gradle plugin builds with, where it puts it.
    ndk="${ANDROID_HOME:?Set ANDROID_HOME, as mise does}/ndk/$ndk_version"
    [[ -d "$ndk" ]] || "$ANDROID_HOME"/cmdline-tools/*/bin/sdkmanager "ndk;$ndk_version"
    all
    for target in "${targets[@]}"; do
      describe "$target"
      out="$package/android/src/main/jniLibs/$arch"
      mkdir -p "$out"
      cp "$work/$target/prefix/lib/libmpv.so" "$out/"
      # The C++ library is inside, so there's none to look for on the device.
      "$cxx" -std=c++17 -O2 "${flags[@]}" -shared -static-libstdc++ -include algorithm "$work/downloads/android_helper.cpp" \
        "${link[@]}" -Wl,-soname,libmediakitandroidhelper.so -llog -landroid -o "$out/libmediakitandroidhelper.so"
      "$strip" --strip-unneeded "$out/libmpv.so" "$out/libmediakitandroidhelper.so"
    done
    ;;
  windows)
    # Meson and FFmpeg call a compiler by one name.
    zig="$(command -v zig)" || { echo "Install zig, as mise does." >&2; exit 1; }
    mkdir -p "$work/zig"
    printf '#!/bin/sh\nexec "%s" cc -target x86_64-windows-gnu "$@"\n' "$zig" >"$work/zig/x64-cc"
    printf '#!/bin/sh\nexec "%s" c++ -target x86_64-windows-gnu "$@"\n' "$zig" >"$work/zig/x64-c++"
    printf '#!/bin/sh\nexec "%s" cc -target aarch64-windows-gnu "$@"\n' "$zig" >"$work/zig/arm64-cc"
    printf '#!/bin/sh\nexec "%s" c++ -target aarch64-windows-gnu "$@"\n' "$zig" >"$work/zig/arm64-c++"
    printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$zig" >"$work/zig/ar"
    printf '#!/bin/sh\nexec "%s" ranlib "$@"\n' "$zig" >"$work/zig/ranlib"
    printf '#!/bin/sh\nexec "%s" dlltool "$@"\n' "$zig" >"$work/zig/dlltool"
    chmod +x "$work/zig/"*
    all
    for target in "${targets[@]}"; do
      out="$package/windows/libmpv/${target#windows-}"
      mkdir -p "$out/include"
      cp "$work/$target/prefix/bin/libmpv-2.dll" "$work/$target/prefix/lib/libmpv.dll.a" "$out/"
      cp "$work/$target/prefix/include/mpv/"*.h "$out/include/"
    done
    ;;
  linux)
    all
    out="$package/linux/libmpv"
    mkdir -p "$out/lib" "$out/include/mpv"
    cp -L "$work/${targets[0]}/prefix/lib/libmpv.so.2" "$out/lib/libmpv.so.2"
    strip --strip-unneeded "$out/lib/libmpv.so.2"
    cp "$work/${targets[0]}/prefix/include/mpv/"*.h "$out/include/mpv/"
    ;;
esac
for target in "${targets[@]}"; do rm -rf "${work:?}/${target:?}"; done
rm -rf "${work:?}/${platform:?}-out" "${work:?}/${platform:?}-include"
echo "$key" >"$package/libmpv.built"
exit
}
