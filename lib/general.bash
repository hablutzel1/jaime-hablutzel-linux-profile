# Functions run as commands through bin/jhlp-run. Keep them compatible with bash 3.2 (macOS /bin/bash).

###########################
# General
###########################

jh_urlencode() { python -c "import urllib; print urllib.quote('''$1''', '')"; }

# To allow to visually differentiate STDOUT from STDERR
jh_color() { "$@" 2>&1>&3|sed 's,.*,\x1B[31m&\x1B[0m,'>&2; } 3>&1

# Pull this repository now; the post-merge hook then re-runs configure-profile.
jh_update_profile() {
  if ! command -v git > /dev/null 2>&1; then
    echo "jh_update_profile: Git is not installed." >&2
    return 1
  fi
  git -C ~/.jaime-hablutzel-linux-profile pull --ff-only && echo "Open a new terminal to load the changes."
}

# Rename tmux session $1, a former name, to $2, and its window named $1 too, unless $2 exists.
__jh_tmux_rename() {
  tmux has-session -t "=$1" 2> /dev/null || return 0
  tmux has-session -t "=$2" 2> /dev/null && return 0
  tmux rename-session -t "=$1" "$2"
  tmux rename-window -t "=$2:$1" "$2" 2> /dev/null
  return 0
}

# Prints the path of my tmux runner, jh_tmux_runner.sh next to this file, in /tmp/jh-remote-<uid>/,
# copying it there first under the name jh-remote gives it, made from its content, so that a login
# and jh-remote start the same runner. The directory is used only as jh-remote uses it: a real
# directory of mine with mode 700, since another user could create it first in /tmp.
__jh_tmux_runner() {
  local base src hash mode f
  base=/tmp/jh-remote-$(id -u)
  src=$(dirname "${BASH_SOURCE[0]}")/jh_tmux_runner.sh
  [ -r "$src" ] || { echo "$src is missing" >&2; return 1; }
  mkdir -m 700 "$base" 2> /dev/null
  if [ "$(uname)" = Darwin ]; then
    mode=$(/usr/bin/stat -f %Lp "$base" 2> /dev/null)
    hash=$(shasum < "$src")
  else
    mode=$(stat -c %a "$base" 2> /dev/null)
    hash=$(sha1sum < "$src")
  fi
  if [ -L "$base" ] || [ ! -d "$base" ] || [ ! -O "$base" ] || [ "$mode" != 700 ]; then
    echo "Refusing to use $base, which is not a directory of mine with mode 700." >&2
    return 1
  fi
  f=$base/runner-$(printf %s "$hash" | cut -c1-12).sh
  if [ -f "$f" ]; then
    touch "$f"
  else
    cp "$src" "$f.tmp.$$" && mv "$f.tmp.$$" "$f" || return 1
  fi
  printf '%s\n' "$f"
}

# Start the detached sessions an SSH login needs, if missing: "main", mine, and "agent", where
# jh-remote runs commands, through the runner, which restores them as they were when they last
# closed. Sessions under their former names, "human" and "ai", are renamed instead.
__jh_tmux_start_sessions() {
  local runner
  __jh_tmux_rename human main
  __jh_tmux_rename ai agent
  runner=$(__jh_tmux_runner) || return
  bash "$runner" --start
}

# Attach the "main" session as an SSH login does, starting the sessions that are missing, e.g. to
# return to it after detaching. Does nothing inside tmux.
jh_tmux_attach() {
  if [ -n "$TMUX" ]; then
    return 0
  fi
  __jh_tmux_start_sessions || return
  # exec, so this script does not stay in the process list as the client's parent. An ignored HUP,
  # as jh_tmux_reset leaves it, would stay ignored by the client too.
  trap - HUP
  exec tmux attach -t main
}

# Kill my tmux server and all its sessions, e.g. to drop settings no longer in ~/.tmux.conf, then
# start the sessions again, showing the output they had. Run from inside tmux, it ends the current pane too; outside tmux, it
# then attaches the "main" session.
jh_tmux_reset() {
  local runner
  # Survive the hangup kill-server sends to the panes when run from inside tmux.
  trap '' HUP
  # Saved first, so that the sessions start again as they were.
  runner=$(__jh_tmux_runner) && bash "$runner" --save
  tmux kill-server 2> /dev/null
  __jh_tmux_start_sessions || return
  jh_tmux_attach
}

# In every tmux session, keep the most recently active client and detach the others, e.g. those left
# by dead SSH connections, so each window fits the terminal in use again. Needed on tmux before 3.1,
# whose default window-size is "smallest". Works inside and outside tmux.
jh_tmux_fit() {
  local me= kept= session activity own tty
  if [ -n "$TMUX" ]; then
    # Without -c, tmux picks the most recently active client of the session: the one typing this.
    me=$(tmux display-message -p -t "$TMUX_PANE" '#{client_tty}') || return
  fi
  # client_activity has whole seconds on tmux 3.0a; on a tie, keep this terminal's client.
  tmux list-clients -F '#{session_id} #{client_activity} #{client_tty}' \
    | awk -v me="$me" '{ print $1, $2, ($3 == me), $3 }' \
    | sort -k1,1 -k2,2nr -k3,3nr \
    | while read -r session activity own tty; do
        if [ "$session" = "$kept" ]; then
          echo "Detaching $tty"
          tmux detach-client -t "$tty"
        else
          kept=$session
        fi
      done
}

jh_mine () {
# TODO prompt for confirmation if I'm outside my home folder.
# TODO check if it works if we are the "root" user itself.
if [ -z "$SUDO_USER" ]; then
  # TODO check if sudo is always required here, e.g. could it be avoided if the current user owns the current directory?.
  sudo chown -R $USER .
else
  chown -R $SUDO_USER .
fi
}

###########################
# PVE hosts related
###########################
# TODO try to provide the container's console password too.
jh_console() { sudo pct console "$1" -escape '^l'; }

#########################
# Clipboard management
#########################

#c() {
#    if [[ $(uname) == "Darwin" ]]; then
#        pbcopy
#    else
#        xsel -b
#    fi
#}

# It is conflicting with Oh My Bash's 'p' alias. Keep it shutdown for now.
#p() {
#    if [[ $(uname) == "Darwin" ]]; then
#        pbpaste
#    else
#        xsel -b
#    fi
#}

jh_copyfullpath() {
    readlink -n -f "$1" | pbcopy
    echo "Full path copied to clipboard."
}

#########################
# Parallels Windows apps
#########################

# Opens a file in the Windows ASN.1 Editor through the macOS app Parallels creates for it. Takes a macOS
# path under the home directory, which Parallels shares with Windows as Z:, or a Windows path as it is.
jh_asn1_visual() {
  local p=$1 win app
  if [ -z "$p" ]; then
    echo "Usage: jh_asn1_visual <file>" >&2
    return 2
  fi
  case $p in
    [A-Za-z]:\\*) win=$p ;;
    *)
      case $p in /*) ;; *) p=$PWD/$p ;; esac
      if [ ! -e "$p" ]; then
        echo "jh_asn1_visual: no such file: $p" >&2
        return 1
      fi
      case $p in
        "$HOME"/*) ;;
        *)
          echo "jh_asn1_visual: $p is outside $HOME, which is the only folder Windows sees, as Z:." >&2
          return 1
          ;;
      esac
      p=${p#"$HOME"/}
      win='Z:\'${p//\//\\}
      ;;
  esac
  for app in "$HOME/Applications (Parallels)"/*/"ASN.1 Editor.app"; do
    [ -d "$app" ] && break
  done
  if [ ! -d "$app" ]; then
    echo "jh_asn1_visual: ASN.1 Editor.app not found under $HOME/Applications (Parallels)." >&2
    return 1
  fi
  echo "Opening $win"
  # -n: while the app from an earlier call still runs, open would only activate it and drop the argument.
  open -n -a "$app" --args "$win"
}

###########################
# iptables/firewall related
###########################
function jh_il {
# TODO if we are already USER=root, do not execute with "sudo" as it is not required. Maybe extract a function like: "sudo_if_not_root" and use it in this entire file.
sudo iptables -n -v --line-numbers -L $@
}

###########################
# sudo related
###########################

# Runs sudo with the password taken from my workstation's password manager, when the SSH login here
# keeps an askpass helper for it, marked with a "relay" link (the newest one, if there are several).
# Otherwise it is plain sudo.
jh_sudo() {
  local helper
  helper=$(ls -t "/tmp/jh-remote-$(id -u)"/jobs/*/relay 2>/dev/null | head -1)
  if [ -n "$helper" ]; then
    SUDO_ASKPASS=$helper /usr/bin/sudo -A "$@"
  else
    /usr/bin/sudo "$@"
  fi
}

# Prints the user a NOPASSWD grant is for: the one I logged in as, also from a root shell opened
# with jh_super or sudo (then $USER is root and $SUDO_USER is me).
__jh_nopasswd_user() {
  local u
  if [ "$(id -u)" -eq 0 ] && [ -n "$SUDO_USER" ]; then
    u=$SUDO_USER
    if [ -n "$SUDO_UID" ] && [ "$(id -u "$u" 2>/dev/null)" != "$SUDO_UID" ]; then
      echo "SUDO_USER ($u) does not match SUDO_UID ($SUDO_UID); refusing." >&2
      return 1
    fi
  else
    u=$(id -un)
  fi
  # Only plain names: sudo's includedir silently skips file names with a "." or ending in "~".
  case $u in
    '' | *[!a-z0-9_-]* | [0-9-]*)
      echo "Unexpected user name '$u'; refusing." >&2
      return 1 ;;
    root)
      echo "Refusing to grant root; run it as my own user, or from jh_super." >&2
      return 1 ;;
  esac
  id -u "$u" >/dev/null 2>&1 || { echo "No such user: $u" >&2; return 1; }
  printf '%s\n' "$u"
}

# Succeeds if $2 is a line jh_nopasswd_grant writes for user $1, with or without the NOTAFTER expiry
# and its readable comment, which older versions did not add.
__jh_nopasswd_is_own_line() {
  local re="^$1 ALL=\\(ALL\\)( NOTAFTER=[0-9]{14}Z)? NOPASSWD: ALL( # Expires [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} UTC)?\$"
  [[ $2 =~ $re ]]
}

# Formats the epoch time $1 in UTC with the date format $2, with GNU or BSD date.
__jh_utc_date() {
  date -u -d "@$1" "$2" 2>/dev/null || date -u -r "$1" "$2"
}

# Name of the systemd units that end the grant of user $1 where sudo has no NOTAFTER.
__jh_nopasswd_timer() {
  printf 'jhlp-nopasswd-expire-%s\n' "$1"
}

# Cancels the systemd timer that would end the grant of user $1, if there is one.
__jh_nopasswd_cancel_timer() {
  local unit
  command -v systemctl >/dev/null 2>&1 || return 0
  unit=$(__jh_nopasswd_timer "$1")
  sudo systemctl stop "$unit.timer" "$unit.service" >/dev/null 2>&1
  sudo systemctl reset-failed "$unit.timer" "$unit.service" >/dev/null 2>&1
  return 0
}

# Installs the sudoers line $2 as file $1, owned by root with mode 0440, and checks it with visudo.
__jh_nopasswd_stage() {
  local tmp ok=1
  tmp=$(mktemp) || return 1
  printf '%s\n' "$2" > "$tmp"
  sudo install -m 0440 -o 0 -g 0 "$tmp" "$1" && sudo visudo -cqf "$1" >/dev/null && ok=0
  rm -f "$tmp"
  return $ok
}

# Prints the problems the full sudoers check reports, one per line, leaving out the files it parsed OK.
__jh_sudoers_problems() {
  sudo visudo -c 2>&1 | grep -v ': parsed OK$'
  return 0
}

# Lets the current user (see __jh_nopasswd_user) run sudo without a password for a limited time,
# through /etc/sudoers.d/<user>.
jh_nopasswd_grant() {
  local u f staged line current before after hours=6 until verb=Granted timer= unit how='sudoers NOTAFTER'
  case ${1-} in
    -h | --help)
      cat <<'EOF'
Usage: jh_nopasswd_grant [HOURS]

Lets the current user run sudo without a password for HOURS hours (default 6), through
/etc/sudoers.d/<user>, whose sudoers NOTAFTER option ends the grant by itself. Where sudo has no
NOTAFTER (sudo before 1.8.20, sudo-rs), a systemd timer removes the file instead; without systemd,
the grant does not expire and a warning says so. Running it again renews the grant for HOURS hours
from now. jh_nopasswd_revoke ends it earlier.
EOF
      return 0 ;;
    '') ;;
    *[!0-9]* | 0* | ?????*)
      echo "HOURS must be a whole number from 1 to 9999: $1" >&2
      return 2 ;;
    *) hours=$1 ;;
  esac
  if [ $# -gt 1 ]; then
    echo "Usage: jh_nopasswd_grant [HOURS]" >&2
    return 2
  fi
  u=$(__jh_nopasswd_user) || return 1
  f=/etc/sudoers.d/$u
  if sudo test -e "$f" || sudo test -L "$f"; then
    current=$(sudo cat "$f")
    if ! __jh_nopasswd_is_own_line "$u" "$current"; then
      echo "Refusing to overwrite $f, which has other content:" >&2
      printf '%s\n' "$current" >&2
      return 1
    fi
    verb=Renewed
  fi
  if ! sudo grep -Eq '^[#@]includedir[[:space:]]+(/private)?/etc/sudoers\.d/?[[:space:]]*$' /etc/sudoers; then
    echo "/etc/sudoers does not include /etc/sudoers.d; nothing changed." >&2
    return 1
  fi
  until=$(($(date -u +%s) + hours * 3600))
  # Staged under a name with a "." (skipped by includedir), so it is never live until checked, then
  # renamed into place atomically. A broken sudoers file would lock sudo out entirely.
  staged="$f.jhlp-staged"
  line="$u ALL=(ALL) NOTAFTER=$(__jh_utc_date "$until" +%Y%m%d%H%M%SZ) NOPASSWD: ALL"
  line="$line # Expires $(__jh_utc_date "$until" '+%Y-%m-%d %H:%M:%S UTC')"
  if ! __jh_nopasswd_stage "$staged" "$line" 2>/dev/null; then
    line="$u ALL=(ALL) NOPASSWD: ALL"
    timer=1
    if ! __jh_nopasswd_stage "$staged" "$line"; then
      sudo rm -f "$staged"
      echo "Failed; nothing changed." >&2
      return 1
    fi
  fi
  __jh_nopasswd_cancel_timer "$u"
  # Problems other files already had, e.g. bad permissions, are ignored below.
  before=$(__jh_sudoers_problems)
  if ! sudo mv -f "$staged" "$f"; then
    sudo rm -f "$staged"
    echo "Failed; nothing changed." >&2
    return 1
  fi
  after=$(__jh_sudoers_problems)
  if [ -n "$after" ]; then
    # Fails on a problem in $f, or on any the check did not report before adding it.
    if printf '%s\n' "$after" | grep -F "$f" >/dev/null \
      || printf '%s\n' "$after" | grep -vxF -f <(printf '%s\n' "$before") >/dev/null; then
      echo "The full sudoers check failed after adding $f; removing it:" >&2
      printf '%s\n' "$after" >&2
      sudo rm -f "$f"
      return 1
    fi
    echo "Ignoring problems the full sudoers check already reported in other files:" >&2
    printf '%s\n' "$after" >&2
  fi
  if [ -n "$timer" ]; then
    # The command holds no "$", which systemd would expand. It removes the file only if it still
    # holds just this line.
    unit=$(__jh_nopasswd_timer "$u")
    if [ -d /run/systemd/system ] && command -v systemd-run >/dev/null 2>&1 \
      && sudo systemd-run --quiet --unit="$unit" --on-active="${hours}h" /bin/sh -c \
        "grep -qxF '$line' '$f' && awk 'END { exit NR != 1 }' '$f' && rm -f '$f'"; then
      how="the systemd timer $unit.timer"
    else
      echo "Warning: this sudo has no NOTAFTER and no systemd timer could be set, so the grant does" \
        "not expire by itself; end it with jh_nopasswd_revoke." >&2
      echo "$verb NOPASSWD sudo for $u in $f, with no expiry."
      return 0
    fi
  fi
  echo "$verb NOPASSWD sudo for $u in $f until $(__jh_utc_date "$until" '+%Y-%m-%d %H:%M UTC')" \
    "($hours h, ended by $how)."
}

# Undoes jh_nopasswd_grant. Removes /etc/sudoers.d/<user> only if it holds a line that
# jh_nopasswd_grant writes, so a grant managed by someone else is never deleted.
jh_nopasswd_revoke() {
  local u f
  u=$(__jh_nopasswd_user) || return 1
  f=/etc/sudoers.d/$u
  __jh_nopasswd_cancel_timer "$u"
  if ! sudo test -e "$f" && ! sudo test -L "$f"; then
    echo "Nothing to revoke: $f does not exist."
    return 0
  fi
  if ! __jh_nopasswd_is_own_line "$u" "$(sudo cat "$f")"; then
    echo "Refusing to remove $f, which was not written by jh_nopasswd_grant:" >&2
    sudo cat "$f" >&2
    return 1
  fi
  # Removing a file that holds only our line cannot break the rest of sudoers, so no full check, which
  # would also fail on problems other files already have.
  if ! sudo rm -f "$f"; then
    echo "Could not remove $f." >&2
    return 1
  fi
  echo "Revoked NOPASSWD sudo from $u: removed $f."
}
