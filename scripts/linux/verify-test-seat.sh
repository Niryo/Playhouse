# Source this helper, then validate immediately before driving X11.
[[ "$(id -un)" == playhouse-test && -n "${XDG_SESSION_ID:-}" ]] || {
  echo 'Use a graphical terminal in the dedicated playhouse-test login.' >&2
  exit 1
}
session_property() { loginctl show-session "$XDG_SESSION_ID" --property "$1" --value; }
playhouse_verify_seat() {
  [[ "$(session_property User)" == "$(id -u)" &&
     "$(session_property Remote)" == no &&
     "$(session_property Active)" == yes &&
     "$(session_property LockedHint)" == no &&
     "$(session_property Type)" == x11 &&
     -n "$(session_property Seat)" &&
     "${DISPLAY:-}" =~ ^:[0-9]+(\.[0-9]+)?$ &&
     "${DISPLAY%%.*}" == "$(session_property Display)" ]] || {
    echo 'An active, unlocked local X11 seat owned by playhouse-test is required.' >&2
    exit 1
  }
}
