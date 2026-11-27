#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/cockpit-session-landing.XXXXXX)
mkdir -m 700 "$tmp/runtime"
export XDG_RUNTIME_DIR="$tmp/runtime"
pid=""
server_pid=""
cleanup() {
  for child in $server_pid; do kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; done
  if [[ -n "$pid" ]]; then
    local link="$XDG_RUNTIME_DIR/quickshell/by-pid/$pid"
    local entry
    entry=$(readlink -f "$link" || true)
    kill -- "-$pid" 2>/dev/null || true
    for _ in $(seq 1 30); do
      kill -0 -- "-$pid" 2>/dev/null || break
      sleep 0.1
    done
    kill -KILL -- "-$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    rm -f "$link"
    [[ "$entry" != "$XDG_RUNTIME_DIR/quickshell/by-id/"* ]] || rm -rf "$entry"
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT
cp qs-shell/*.qml qs-shell/*.js qs-shell/*.qsb "$tmp/"
cp -r qs-shell/crew "$tmp/"
cp "${1:-test/session-landing.qml}" "$tmp/shell.qml"
[[ "${1:-}" != "test/composer-attach.qml" ]] || cp test/fake-chooser.sh "$tmp/"
[[ "${1:-}" != "test/activity-score-batches.qml" ]] || cp qs-shell/jev-activity.py "$tmp/"
if [[ "${1:-}" == test/plan-map*.qml ]]; then
  cp qs-shell/plan-map.py qs-shell/task-map.py "$tmp/"
  mkdir -p "$tmp/home/repo/.plans" "$tmp/home/bin"
  # Stand-in model for task-map.py: records the prompt and answers with a fixed draft.
  printf '#!/bin/sh\nfor a; do last="$a"; done\nprintf "%%s" "$last" > "$HOME/pi-prompt"\ncat "$HOME/pi-reply" 2>/dev/null\n' > "$tmp/home/bin/pi"
  chmod +x "$tmp/home/bin/pi"
  export PATH="$tmp/home/bin:$PATH"
fi
mkdir -p "$tmp/home"
if [[ "${1:-}" == "test/private-font.qml" || "${1:-}" == "test/composer-lines.qml" ]]; then
  mkdir -p "$tmp/home/.local/share"
  ln -s "$HOME/.local/share/fonts" "$tmp/home/.local/share/fonts"
fi
if [[ "${1:-}" == "test/live-follow.qml" ]]; then
  export COCKPIT_TEST_LUA="${COCKPIT_TEST_LUA:-$HOME/.config/nvim/lua}"
  [[ -r "$COCKPIT_TEST_LUA/cockpit/init.lua" ]] || { echo "Cockpit Lua source missing: $COCKPIT_TEST_LUA" >&2; exit 1; }
fi
if [[ "${1:-test/session-landing.qml}" == "test/session-landing.qml" || "${1:-}" == "test/open-in-nvim.qml" ]]; then
  mkdir -p "$tmp/home/bin"
  printf '#!/usr/bin/env sh\nprintf "%%s\\n" "$*" >> "$HOME/nvim-calls"\n' > "$tmp/home/bin/nvim"
  chmod +x "$tmp/home/bin/nvim"
  touch "$tmp/home/nvim-calls"
  export PATH="$tmp/home/bin:$PATH"
fi
if [[ "${1:-}" == "test/session-card-questions.qml" ]]; then
  mkdir -p "$tmp/home/bin"
  printf '#!/bin/sh\nexit 0\n' > "$tmp/home/bin/vm-wt"
  printf '#!/bin/sh\necho active > "$HOME/reap-state"\necho "$*" > "$HOME/reap-log"\n' > "$tmp/home/bin/systemd-run"
  printf '#!/bin/sh\n[ "$2" = is-active ] && cat "$HOME/reap-state" 2>/dev/null || true\n' > "$tmp/home/bin/systemctl"
  printf '#!/bin/sh\ncat "$HOME/reap-log" 2>/dev/null\necho ": exit status 22"\necho "cockpit-reap-every-42.service: Consumed 1s CPU time"\n' > "$tmp/home/bin/journalctl"
  printf '#!/bin/sh\n[ "$*" = "pr comment 125061 --repo lovablelabs/lovable --body @claude review" ] && exit 0\necho "unexpected gh $*" >&2\nexit 3\n' > "$tmp/home/bin/gh"
  chmod +x "$tmp/home/bin/"*
  export PATH="$tmp/home/bin:$PATH" COCKPIT_AGENT_PROFILE=coding HEIDR_AGENT_PROFILE=coding
fi
if [[ "${1:-}" == "test/live-text.qml" ]]; then
  sock="$tmp/agentd-personal.sock"
  python3 test/fake-agentd.py "$sock" >"$tmp/server.log" 2>&1 &
  server_pid=$!
  for _ in $(seq 1 50); do [[ -S "$sock" ]] && break; sleep 0.1; done
  [[ -S "$sock" ]]
fi
if [[ "${1:-}" == "test/diff-source.qml" ]]; then
  mkdir "$tmp/repo"
  git -C "$tmp/repo" init -q
  printf 'not the VM diff\n' > "$tmp/repo/mirror-only.txt"
  for scope in lovable work; do
    names=(local-worker)
    [[ "$scope" != work ]] || names=(remote-worker broken-worker)
    FAKE_AGENTD_CWD="$tmp/repo" python3 test/fake-agentd.py "$tmp/runtime/agentd-$scope.sock" "${names[@]}" >"$tmp/$scope.log" 2>&1 &
    server_pid="$server_pid $!"
    for _ in $(seq 1 50); do [[ -S "$tmp/runtime/agentd-$scope.sock" ]] && break; sleep 0.1; done
    [[ -S "$tmp/runtime/agentd-$scope.sock" ]]
  done
fi
env -u WAYLAND_DISPLAY -u XDG_CACHE_HOME HOME="$tmp/home" QT_QPA_PLATFORM=offscreen QML_IMPORT_PATH="$PWD/build/qml:$HOME/.local/share/qml" \
  setsid qs -p "$tmp" >"$tmp/output" 2>&1 &
pid=$!
checks=200
[[ "${1:-}" != "test/delivery-confirmation.qml" ]] || checks=400
[[ "${1:-}" != "test/switch-after-background-update.qml" ]] || checks=400
for _ in $(seq 1 "$checks"); do
  grep -qE 'PASS:|ERROR|Error:' "$tmp/output" && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
if grep -E 'ERROR|Error:' "$tmp/output"; then exit 1; fi
if ! grep 'PASS:' "$tmp/output"; then
  echo "QML test did not pass within $((checks / 10)) seconds: ${1:-test/session-landing.qml}" >&2
  tail -30 "$tmp/output" >&2
  exit 1
fi
if [[ "${1:-}" == "test/diff-source.qml" ]]; then
  ! grep -q get_changes "$tmp/lovable.log"
  grep -q '"session": "remote-worker"' "$tmp/work.log"
  ! grep -q '"cwd":' "$tmp/work.log"
fi
