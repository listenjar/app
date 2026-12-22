#!/usr/bin/env bash
# Installs what the app and its libmpv (packages/libmpv) are built with on
# Ubuntu and Debian, for GitHub's runners.
set -euo pipefail
# Not from GitHub's preinstalled Microsoft source, which has none of it, and
# intermittently refuses runners (403).
grep -rlZ 'packages\.microsoft\.com' /etc/apt/sources.list.d/ 2>/dev/null | sudo xargs -0r rm -f || true
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  liblzma-dev libstdc++-12-dev libsecret-1-dev libx11-dev libxi-dev \
  libasound2-dev libpulse-dev libva-dev libegl-dev libwayland-dev zlib1g-dev
