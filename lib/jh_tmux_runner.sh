# jh-remote: runs commands sent by Jaime Hablutzel over SSH from his workstation,
# the same commands he could type in an SSH session, one at a time, each shown
# with its output in the tmux session "agent", so that they can be followed live
# with `tmux attach -t agent`.
#
# This runner works in that session: it takes the queued commands, oldest first,
# shows each one, runs it without a terminal, and shows a preview of its output.
# It also closes his tmux sessions 30 minutes after his last SSH session ends,
# once nothing runs in them, keeping their output in ~/.local/state/jh-tmux/ (at
# most 10 MB) to show it again at his next login.
#
# It comes from his shell profile (jaime-hablutzel-linux-profile) and is copied
# to /tmp/jh-remote-<uid>/, under a name made from its content, by his login or
# by jh-remote. Input and output of the commands pass through named pipes there.
#
# Usage: bash <this file>          run as the runner, in the "agent" window
#        bash <this file> --start  start the sessions "main" and "agent" when
#                                  missing, first restoring the last snapshot
#                                  when no tmux server is running
#        bash <this file> --save   save a snapshot now

# Raised whenever the queue or the job files this shares with jh-remote's driver
# change, so that the driver replaces a running runner only then.
protocol=2
base=/tmp/jh-remote-$(id -u)
state=$HOME/.local/state/jh-tmux
# Seconds without activity before closing, between checks for activity, and
# between "latest" snapshots; and the KB the snapshots may take. A file "timings"
# in $state, with the first three on one line, replaces them, for tests.
idle_limit=1800 check_every=60 latest_every=600 max_kb=10240
[ ! -f "$state/timings" ] || read -r idle_limit check_every latest_every < "$state/timings"

# Deletes job directory $1, naming every file that the runner and the driver put
# in it, so that nothing else can be deleted. rmdir fails, and says so, when
# anything else is there. A reader still waiting for the output, e.g. of a driver
# whose connection dropped before its job ran, first gets an end of file, instead
# of waiting for good on a deleted FIFO.
remove_job() {
  local f
  [ ! -p "$1/out" ] || : 2> /dev/null <> "$1/out"
  for f in relay askpass askpass.req askpass.reply cmd.sh script in in.bytes \
    out driver.pid rc.tmp rc preview preview.0; do
    rm -f "${1:?}/$f"
  done
  [ ! -d "$1" ] || rmdir "$1"
}

# Prints standard input without trailing spaces, which older tmux pads lines
# with, nor trailing blank lines.
trim() {
  awk '{ sub(/ +$/, ""); l[NR] = $0; s = $0; gsub(/\033\[[0-9;:]*m/, "", s) }
    s ~ /[^[:space:]]/ { last = NR }
    END { for (i = 1; i <= last; i++) print l[i] }'
}

# Saves every tmux window to snapshot directory $1, replacing it: an index,
# "windows", with a line "<session> <index> <name> <directory> <file>" (tab
# separated) per window, and a file per window with the scrollback of its
# active pane, colours included and wrapped lines joined.
save_to() {
  (
    umask 077
    mkdir -p "$state" && chmod 700 "$state" || exit 1
    tmp=$1.tmp.$$
    mkdir "$tmp" || exit 1
    n=0
    tmux list-windows -a -F '#{session_name}	#{window_index}	#{window_name}	#{pane_current_path}	#{pane_id}' 2> /dev/null \
      | while IFS='	' read -r session index name path pane; do
          n=$((n + 1))
          tmux capture-pane -p -e -J -S - -t "$pane" | trim > "$tmp/w$n"
          printf '%s\t%s\t%s\t%s\t%s\n' "$session" "$index" "$name" "$path" "w$n" >> "$tmp/windows"
        done
    if [ ! -s "$tmp/windows" ]; then
      rm -rf "${tmp:?}"
      exit 1
    fi
    rm -rf "${1:?}"
    mv "$tmp" "$1"
  )
}

# Deletes the oldest snapshots until all of them take at most $max_kb, always
# keeping the newest one saved on closing.
prune() {
  local old
  while [ "$(du -sk "$state" | cut -f1)" -gt "$max_kb" ]; do
    set -- "$state"/2*/
    [ $# -gt 1 ] || break
    old=${1%/}
    rm -rf "${old:?}"
  done
}

# Saves a snapshot named after the time, which makes "latest" stale.
save() {
  save_to "$state/$(date +%Y%m%d-%H%M%S)" || return
  rm -rf "${state:?}/latest"
  prune
}

# Starts the sessions "main" and "agent" when missing. When no tmux server runs,
# it first recreates the windows of the newest snapshot, unless that one was
# already restored, each in its directory and showing its saved output before
# its shell starts; the runner of "agent" shows that window's.
start() {
  local snap= shell file session index name path first=1
  if ! tmux list-sessions > /dev/null 2>&1; then
    snap=$(ls -1t "$state"/*/windows 2> /dev/null | head -1)
    snap=${snap%/windows}
    [ -z "$snap" ] || [ ! -e "$snap/restored" ] || snap=
  fi
  # A Mac sends LC_CTYPE=UTF-8, which Linux does not know: every shell of a
  # server started by jh-remote would warn about it.
  case $(locale 2>&1 > /dev/null) in *LC_CTYPE*) unset LC_CTYPE ;; esac
  # "main" starts the server, alone, so that the process list shows it as
  # `tmux new-session -d -s main`.
  tmux has-session -t =main 2> /dev/null || tmux new-session -d -s main || return
  if [ -n "$snap" ]; then
    : > "$snap/restored"
    shell=$(tmux show-options -gv default-command 2> /dev/null)
    [ -n "$shell" ] || shell='exec "${SHELL:-/bin/sh}" -l'
    while IFS='	' read -r session index name path file; do
      if [ "$session" = agent ]; then
        printf '%s\n' "$snap/$file" > "$base/agent.restore"
        continue
      fi
      [ -d "$path" ] || path=$HOME
      file="cat $(printf %q "$snap/$file"); $shell"
      if [ "$session" = main ] && [ -n "$first" ]; then
        first=
        tmux respawn-pane -k -t =main: -c "$path" "$file"
        tmux rename-window -t =main: "$name"
      elif tmux has-session -t "=$session" 2> /dev/null; then
        tmux new-window -d -t "=$session:" -n "$name" -c "$path" "$file"
      else
        tmux new-session -d -s "$session" -n "$name" -c "$path" "$file"
      fi
    done < "$snap/windows"
  fi
  tmux has-session -t =agent 2> /dev/null || tmux new-session -d -s agent -n agent -c "$HOME" "bash $0"
}

case ${1:-} in
  --start) start; exit ;;
  --save) save; exit ;;
esac

mkdir -p "$base/queue" "$base/jobs"
echo $$ > "$base/runner.pid"
# With the PID, since a runner of protocol 1, which writes only runner.pid, may
# replace this one.
echo "$$ $protocol" > "$base/runner.protocol"
# Drivers write a line here after queueing a job, which ends the wait below.
[ -p "$base/wake" ] || mkfifo -m 600 "$base/wake"
exec 8<> "$base/wake"
waiter=
trap 'kill $waiter 2> /dev/null' EXIT
trap 'exit 129' HUP
trap 'exit 143' TERM

# Where agent-ssh, as jh-remote was formerly called, kept its jobs: removed once
# its runner is gone.
legacy=/tmp/agent-tmux-$(id -u)
if [ -d "$legacy" ] && [ ! -L "$legacy" ] && [ -O "$legacy" ] \
  && ! kill -0 "$(cat "$legacy/runner.pid" 2> /dev/null)" 2> /dev/null; then
  for j in "$legacy"/jobs/*/; do
    [ ! -d "$j" ] || remove_job "${j%/}"
  done
  rm -f "$legacy/lock" "$legacy/runner.pid"
  rmdir "$legacy/jobs" "$legacy/queue" "$legacy/done" "$legacy" 2> /dev/null
fi

# Removes the jobs whose driver is gone, e.g. killed with its SSH connection, so
# that neither they nor the readers of their output linger.
sweep() {
  local j pid
  for j in "$base"/jobs/*/; do
    j=${j%/}
    pid=$(cat "$j/driver.pid" 2> /dev/null) || continue
    { [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null; } || remove_job "$j"
  done
}

# Succeeds while he is around or something runs: an SSH login with a terminal,
# or a tmux client, however idle; a jh_sudo relay or a jh-remote call; or a
# command other than a shell in a pane of a session other than "agent". A login
# lost without notice counts until the host's keep-alive drops it.
active() {
  local j pid
  [ -z "$(tmux list-clients 2> /dev/null)" ] || return 0
  ps -A -o uid= -o args= | awk -v uid="$(id -u)" -v user="$(id -un)" '
    $1 == uid && $2 ~ /^sshd(-session)?:$/ && index($3, user "@") == 1 && $3 !~ /@notty/ { found = 1 }
    END { exit !found }' && return 0
  for j in "$base"/jobs/*/; do
    [ ! -L "${j}relay" ] || return 0
    pid=$(cat "${j}driver.pid" 2> /dev/null) && [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null && return 0
  done
  tmux list-panes -a -F '#{session_name}	#{pane_current_command}' 2> /dev/null | awk -F '\t' '
    $1 != "agent" && $2 !~ /^-?((ba|da|z|k|c|tc)?sh|fish)$/ { found = 1 }
    END { exit !found }'
}

# Locks descriptor 9 for this shell, as the driver does around starting the
# sessions, so that no call is starting while they close.
if [ "$(uname)" = Darwin ]; then
  lock() { perl -MFcntl=:flock -e 'open(my $f, ">&=", 9) or die $!; flock($f, LOCK_EX) or die $!'; }
else
  lock() { command -v flock > /dev/null && flock 9; }
fi

# Ctrl-C and Ctrl-\ stop the current command, which gets them from the trap
# set below, but not the runner nor the preview of its output; Ctrl-Z is
# disabled, since nothing here could resume a paused command.
trap '' INT QUIT
stty susp undef
# Runs a command in a new session, so that it has no controlling terminal and
# sudo cannot prompt in the window, with INT and QUIT back to their defaults,
# since a command started in the background ignores them.
if command -v perl > /dev/null; then
  # PERL_BADLANG=0 silences perl's warning about a locale, such as LC_CTYPE=UTF-8
  # sent by a Mac, that the host does not have; the command does not inherit it.
  detach() {
    PERL_BADLANG=0 exec perl -MPOSIX -e 'delete $ENV{PERL_BADLANG};
      $SIG{INT} = $SIG{QUIT} = "DEFAULT";
      POSIX::setsid() >= 0 or die "jh-remote: setsid: $!\n";
      exec @ARGV or die "jh-remote: exec $ARGV[0]: $!\n"' "$@"
  }
elif command -v python3 > /dev/null; then
  detach() {
    exec python3 -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
signal.signal(signal.SIGQUIT, signal.SIG_DFL)
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])' "$@"
  }
else
  detach() { echo "jh-remote: neither perl nor python3 is installed, so the command cannot run without a terminal" >&2; exit 127; }
fi
host=$(hostname -s)
# sed commands showing control characters other than tab and newline as
# `cat -v` does, e.g. ESC as ^[, so that none can act on the window.
esc='s/\x00/^@/g;s/\x7f/^?/g;'
for i in $(seq 1 31); do
  { [ "$i" = 9 ] || [ "$i" = 10 ]; } && continue
  c=$(printf "\\$(printf %03o $((i + 64)))")
  [ "$c" = '\' ] && c='\\'
  esc+="s/\\x$(printf %02x "$i")/^$c/g;"
done

# Functions over the tools that differ between Linux and macOS: copy up to $1
# bytes without reading further, show lines 1 to $1 with control characters
# escaped and $2 before each line after the first, and copy to file $1 and to
# stdout, going on when the reader of either is gone.
if [ "$(uname)" = Darwin ]; then
  take() {
    perl -e '$n = shift; while ($n > 0 and $r = sysread(STDIN, $b, $n < 65536 ? $n : 65536)) {
      $n -= $r; for ($o = 0; $o < $r; $o += $w) { defined($w = syswrite(STDOUT, $b, $r - $o, $o)) or exit 1 } }' "$1"
  }
  show() {
    LC_ALL=C perl -e '$| = 1; ($n, $more) = @ARGV; while (defined($_ = <STDIN>)) { next if $. > $n;
      s/([\x00-\x08\x0b-\x1f\x7f])/"^" . chr(ord($1) ^ 64)/ge; print(($. > 1 ? $more : "") . $_) }' "$1" "$2"
  }
  copy() { ( trap '' PIPE; exec tee "$1" 2> /dev/null ); }
else
  take() { head -c "$1"; }
  show() { LC_ALL=C sed -u -n "1,$1{${esc}2,\$s/^/$2/;p}"; }
  copy() { tee -p "$1"; }
fi
# macOS's wc pads its output and, given a file, counts all of it instead of the
# part not yet read, hence the cat.
bytes() { cat | wc -c | tr -d ' '; }

# Shows standard input in the window, up to $3 lines or $4 bytes, or only its
# size when binary (a NUL byte in its first chunk), then drains the rest.
# $1 names what is shown; $2 prefixes its lines after the first.
preview() {
  local what=$1 more=$2 max_lines=$3 max_bytes=$4 p=$d/preview size total lines
  dd bs=$((max_bytes < 4096 ? max_bytes : 4096)) count=1 status=none > "$p.0"
  size=$(bytes < "$p.0")
  if [ "$(LC_ALL=C tr -d '\000' < "$p.0" | bytes)" != "$size" ]; then
    total=$((size + $(bytes)))
    printf '[binary %s: %s bytes, not shown here]\n' "$what" "$total"
  else
    { cat "$p.0"; take $((max_bytes - size)); } | tee "$p" | show "$max_lines" "$more"
    total=$(($(bytes < "$p") + $(bytes)))
    # Counts an unterminated last line too, which `wc -l` would miss.
    lines=$(LC_ALL=C grep -ac '' "$p")
    if [ "$lines" -le "$max_lines" ] && [ -s "$p" ] && [ "$(tail -c 1 "$p" | wc -l)" -eq 0 ]; then
      echo
    fi
    if [ "$total" -gt "$(bytes < "$p")" ] || [ "$lines" -gt "$max_lines" ]; then
      printf '[... %s truncated in this window, %s bytes in total]\n' "$what" "$total"
    fi
  fi
  rm -f "$p" "$p.0"
}

prompt() { printf '\033[1;31m%s@%s\033[0m:\033[1;34m~\033[0m\n$ ' "$USER" "$host"; }

# The output of this window saved before its sessions last closed, if --start
# restored them.
if [ -f "$base/agent.restore" ]; then
  f=$(cat "$base/agent.restore")
  rm -f "$base/agent.restore"
  [ ! -f "$f" ] || cat "$f"
fi
prompt
idle_since=$SECONDS
saved_at=$SECONDS
while :; do
  sweep
  job=$(ls -1 "$base/queue" | head -1)
  if [ -z "$job" ]; then
    # Waits for a driver's line, checking for activity at least every
    # $check_every seconds. A `tmux wait-for` stays the only child of this
    # runner meanwhile, as drivers of protocol 1 expect from an idle runner.
    { [ -n "$waiter" ] && kill -0 "$waiter" 2> /dev/null; } || { tmux wait-for jh-remote-queue & waiter=$!; }
    read -r -t "$check_every" -u 8 _
    if active; then
      idle_since=$SECONDS
    elif [ $((SECONDS - idle_since)) -ge "$idle_limit" ]; then
      exec 9> "$base/lock"
      lock
      if [ -z "$(ls -A "$base/queue")" ] && ! active; then
        kill "$waiter" 2> /dev/null
        save
        tmux kill-server
        exit 0
      fi
      exec 9>&-
      idle_since=$SECONDS
    fi
    if [ $((SECONDS - saved_at)) -ge "$latest_every" ]; then
      save_to "$state/latest" && prune
      saved_at=$SECONDS
    fi
    continue
  fi
  rm -f "$base/queue/$job"
  d=$base/jobs/$job
  driver=$(cat "$d/driver.pid" 2>/dev/null)
  # Skip a job whose SSH connection is already gone: nobody reads its output.
  if [ -z "$driver" ] || ! kill -0 "$driver" 2>/dev/null; then remove_job "$d"; continue; fi
  if [ -f "$d/script" ]; then
    printf "%s <<'STDIN'\n" "$(cat "$d/cmd.sh")"
    preview 'stdin script' '' 200 16384 < "$d/script"
    echo STDIN
  else
    preview command '> ' 200 16384 < "$d/cmd.sh"
  fi
  (
    cd
    # JH_REMOTE_JOB tells a jh-remote run by the command that its stderr
    # shows in this window.
    export SUDO_ASKPASS=$d/askpass DISPLAY=jh-remote:0 JH_REMOTE_JOB=1
    detach bash "$d/cmd.sh" < "$d/in" &
    pid=$!
    trap 'kill -INT -- -$pid 2> /dev/null' INT
    trap 'kill -QUIT -- -$pid 2> /dev/null' QUIT
    # wait returns early when a trap runs, so wait again until the command ends.
    while :; do
      wait "$pid"
      rc=$?
      kill -0 "$pid" 2> /dev/null || exit "$rc"
    done
  ) 2>&1 | copy "$d/out" | preview output '' 40 3276
  rc=${PIPESTATUS[0]}
  if [ -p "$d/in" ]; then
    for _ in $(seq 20); do [ -s "$d/in.bytes" ] && break; sleep 0.1; done
    [ -s "$d/in.bytes" ] && echo "[stdin: $(cat "$d/in.bytes") bytes]"
  fi
  echo "$rc" > "$d/rc.tmp" && mv "$d/rc.tmp" "$d/rc"
  kill -0 "$driver" 2>/dev/null || remove_job "$d"
  idle_since=$SECONDS
  prompt
done
