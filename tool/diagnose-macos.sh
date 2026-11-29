#!/usr/bin/env bash
# Says what a running Listenjar is doing, release builds included: it asks
# with SIGUSR1 for its state, then prints that and the end of its log
# (lib/log.dart). `moon run app:diagnose` asks the installed app;
# `moon run app:diagnose -- dev` the debug one. LINES, 200 by default, is
# how much of the log.
set -euo pipefail

bundle=com.listenjar.desktop
[[ "${1:-}" == dev ]] && bundle=com.listenjar.desktop.dev
logs="$HOME/Library/Containers/$bundle/Data/Library/Application Support/$bundle/logs"
if [[ ! -d "$logs" ]]; then
  echo "No $logs: this build of the app keeps no log, or never ran." >&2
  exit 1
fi

if [[ "$bundle" == *.dev ]]; then
  pid="$(pgrep -f '/Debug/Listenjar\.app/Contents/MacOS/Listenjar' | head -1 || true)"
else
  pid="$(pgrep -if '^/Applications/Listenjar\.app/Contents/MacOS/Listenjar' | head -1 || true)"
fi
# Only an app that keeps a log handles SIGUSR1; any other, it ends.
if [[ -n "$pid" ]] && lsof -nP -p "$pid" 2>/dev/null | grep -qF "$logs/listenjar.log"; then
  rm -f "$logs/state.json"
  kill -USR1 "$pid"
  for _ in {1..30}; do [[ -f "$logs/state.json" ]] && break; sleep 0.1; done
  cat "$logs/state.json" || echo "Process $pid didn't answer: its UI thread is stuck. Try: sample $pid" >&2
  echo
else
  echo "Not running, or too old to ask; the log it left:"
fi
tail -n "${LINES:-200}" "$logs/listenjar.log"
