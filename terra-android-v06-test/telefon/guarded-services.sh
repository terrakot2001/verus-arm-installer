# Terra Android 13 r2: source from profile/boot/ctl; do not start a second supervisor.
export SVDIR="$PREFIX/var/service"
export LOGDIR="$PREFIX/var/log"
(
  mkdir -p "$PREFIX/var/run" || exit 1
  exec 9>"$PREFIX/var/run/terra-services.lock"
  flock -x -w 15 9 || exit 1
  daemon_active() {
    p=$(cat "$PREFIX/var/run/service-daemon.pid" 2>/dev/null) || return 1
    case "$p" in ''|*[!0-9]*) return 1;; esac
    [ "$p" -gt 1 ] && kill -0 "$p" 2>/dev/null &&
      [ "$(cat "/proc/$p/comm" 2>/dev/null)" = runsvdir ]
  }
  # pgrep can be restricted by Android: check PID-file first, refuse visible duplicates.
  pids=$(pgrep -u "$(id -u)" -x runsvdir 2>/dev/null || true)
  count=$(printf '%s\n' "$pids" | awk 'NF{n++} END{print n+0}')
  [ "$count" -le 1 ] || { echo 'Terra: wiecej niz jeden runsvdir; sprawdz recznie.' >&2; exit 1; }
  daemon_active && exit 0
  [ "$count" -eq 0 ] || { echo 'Terra: runsvdir bez prawidlowego PID-file; nie uruchamiam drugiego.' >&2; exit 1; }
  service-daemon start 9>&- >/dev/null 2>&1 || exit 1
  i=0
  while [ "$i" -lt 10 ]; do
    daemon_active && exit 0
    sleep 1
    i=$((i+1))
  done
  echo 'Terra: nie potwierdzono runsvdir.' >&2
  exit 1
)
