#!/bin/bash
# Regression tests for the rclone mounter plugin. No network, no real mounts:
# rclone is replaced by a fake binary on PATH.
#   tests/run.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$ROOT/rclone-mounts.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
ko() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; [[ -n ${2:-} ]] && printf '       %s\n' "$2"; }
check() { # check <description> <jq filter that must be true> <json>
  if jq -e "$2" <<<"$3" >/dev/null 2>&1; then ok "$1"; else ko "$1" "$3"; fi
}

# --- Fake environment --------------------------------------------------------
# bin-full: every tool, with a fake rclone. bin-*: same minus one tool.
make_bin() {
  local dir="$WORK/$1"; shift
  mkdir -p "$dir"
  local tool
  for tool in bash jq awk head tail tr cut grep sed mountpoint mkdir rmdir rm cat printf env timeout sleep setsid basename chmod id date xargs; do
    local real; real=$(command -v "$tool") && ln -sf "$real" "$dir/$tool"
  done
  for tool in "$@"; do
    case "$tool" in
      rclone) cp "$WORK/fake-rclone" "$dir/rclone"; chmod +x "$dir/rclone" ;;
      fusermount3) printf '#!/bin/sh\nexit 0\n' >"$dir/fusermount3"; chmod +x "$dir/fusermount3" ;;
      secret-tool) printf '#!/bin/sh\nexit 1\n' >"$dir/secret-tool"; chmod +x "$dir/secret-tool" ;;
      zenity) printf '#!/bin/sh\nexit 1\n' >"$dir/zenity"; chmod +x "$dir/zenity" ;;
    esac
  done
}

CONFIG="$WORK/rclone.conf"
REMOTES="$WORK/remotes.txt"
cat >"$WORK/fake-rclone" <<FAKE
#!/bin/bash
case "\$1 \$2" in
  "config file") printf 'Configuration file is stored at:\n%s\n' "$CONFIG" ;;
  listremotes*)
    [[ -f "$WORK/locked" ]] && { echo "config encrypted" >&2; exit 1; }
    cat "$REMOTES" ;;
  "rc --unix-socket")
    [[ -S \$3 ]] || exit 1
    case "\$4" in
      vfs/stats) cat "$WORK/rc-vfs.json" ;;
      core/stats) cat "$WORK/rc-core.json" ;;
      core/pid) echo '{"pid":1}' ;;
      *) exit 1 ;;
    esac ;;
  mount*) printf '%s\n' "\$@" >"$WORK/mount-args"; printf '%s' "\${NOTIFY_SOCKET-unset}" >"$WORK/mount-notify"; exit 1 ;;
  *) exit 1 ;;
esac
FAKE

make_bin bin-full rclone fusermount3 secret-tool zenity
make_bin bin-no-rclone fusermount3 secret-tool zenity
make_bin bin-no-fuse rclone secret-tool zenity
make_bin bin-no-keyring rclone fusermount3

run() { # run <bin-dir> <args...>
  local bin="$WORK/$1"; shift
  HOME="$WORK/home" PATH="$bin" RCLONE_CONFIG="$CONFIG" XDG_RUNTIME_DIR="$WORK/run" \
    XDG_CACHE_HOME="$WORK/home/.cache" RCLONE_CACHE_DIR= bash "$HELPER" "$@"
}
mkdir -p "$WORK/home"
BASE="$WORK/mnt"

echo "manifest and catalogs"
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$ROOT" >/dev/null 2>&1 && ok "omarchy plugin validate" || ko "omarchy plugin validate"
fi
for f in "$ROOT"/i18n/*.json "$ROOT/manifest.json"; do
  jq -e . "$f" >/dev/null 2>&1 && ok "valid JSON: ${f#"$ROOT"/}" || ko "valid JSON: ${f#"$ROOT"/}"
done
missing=$(jq -rn --slurpfile en "$ROOT/i18n/en.json" --slurpfile fr "$ROOT/i18n/fr.json" \
  '(($en[0] | keys) - ($fr[0] | keys)) + (($fr[0] | keys) - ($en[0] | keys)) | join(", ")')
[[ -z $missing ]] && ok "en.json and fr.json have the same keys" || ko "en.json and fr.json have the same keys" "$missing"

echo "plain-text rendering (markup-shaped input must never be interpreted)"
for qml in "$ROOT"/*.qml; do
  texts=$(grep -cE '^\s*Text \{' "$qml")
  plain=$(grep -cE 'textFormat: Text\.PlainText' "$qml")
  if (( plain >= texts )); then ok "${qml##*/}: $texts Text items, all PlainText"
  else ko "${qml##*/}: every Text sets textFormat: Text.PlainText" "$texts Text, $plain PlainText"; fi
done

echo "prerequisites"
: >"$CONFIG"
printf 'gdrive:  drive\n' >"$REMOTES"
check "rclone missing is reported" '.issues == ["rcloneMissing"]' "$(run bin-no-rclone status "$BASE" '' '')"
check "empty config is reported" '.issues == ["noConfig"]' "$(run bin-full status "$BASE" '' '')"
rm -f "$CONFIG"
check "missing config is reported" '.issues == ["noConfig"] and (.configPath | endswith("rclone.conf"))' "$(run bin-full status "$BASE" '' '')"
echo "[gdrive]" >"$CONFIG"
check "fuse missing is reported, remotes still listed" '.issues == ["fuseMissing"] and (.remotes | length) == 1' "$(run bin-no-fuse status "$BASE" '' '')"
check "mount refuses without fuse" '.ok == false and .error == "fuseMissing"' "$(run bin-no-fuse mount "$BASE" gdrive full '' 0)"
: >"$REMOTES"
check "config without remotes is reported" '.issues == ["noRemotes"]' "$(run bin-full status "$BASE" '' '')"
touch "$WORK/locked"
check "locked config without keyring tools is reported" \
  '.locked == true and (.issues | index("secretToolMissing")) and (.issues | index("zenityMissing"))' \
  "$(run bin-no-keyring status "$BASE" '' '')"
check "unlock refuses without secret-tool" '.error == "secretToolMissing"' "$(run bin-no-keyring unlock)"
rm -f "$WORK/locked"

echo "listing and settings"
printf 'gdrive:  drive\nnas:     sftp\nphotos:  alias\n' >"$REMOTES"
out=$(run bin-full status "$BASE" ' nas , x' 'photos')
check "healthy status has no issues" '.ok and .issues == [] and .locked == false' "$out"
check "excluded remotes are hidden (spaces trimmed)" '[.remotes[].name] == ["gdrive", "photos"]' "$out"
check "read-only remotes are flagged" '[.remotes[] | select(.forcedReadOnly) | .name] == ["photos"]' "$out"
check "types are reported" '.remotes[0].type == "drive"' "$out"
check "~ in the mount folder expands to HOME" ".base == \"$WORK/home/mnt\"" "$(run bin-full status '~/mnt' '' '')"

echo "input validation"
printf 'gdrive:  drive\n<img src=https://example.invalid/t>:  drive\n-rf:  local\n../x:  local\n' >"$REMOTES"
check "markup-shaped and unsafe remote names are dropped" '[.remotes[].name] == ["gdrive"]' "$(run bin-full status "$BASE" '' '')"
check "relative mount folder is refused" '.error == "invalidBase"' "$(run bin-full status relative '' '')"
check "path traversal name is refused" '.error == "invalidName"' "$(run bin-full mount "$BASE" '../etc' full '' 0)"
check "option-like name is refused" '.error == "invalidName"' "$(run bin-full unmount "$BASE" '-uz')"
check "markup name is refused" '.error == "invalidName"' "$(run bin-full mount "$BASE" '<b>x</b>' full '' 0)"
check "unknown mode is refused" '.error == "invalidMode"' "$(run bin-full mount "$BASE" gdrive turbo '' 0)"
check "unknown remote is refused" '.error == "unknownRemote"' "$(run bin-full mount "$BASE" nope full '' 0)"
check "unknown command is refused" '.error == "usage"' "$(run bin-full rm -rf /)"
check "unmounting something not mounted is a no-op" '.ok and .already' "$(run bin-full unmount "$BASE" gdrive)"

echo "session safety"
# rclone sends STOPPING=1 to NOTIFY_SOCKET on unmount; with the socket of the
# Hyprland service, that ends the desktop session.
NOTIFY_SOCKET="$WORK/notify" run bin-full mount "$BASE" gdrive full '' 0 >/dev/null
notify_seen=$(cat "$WORK/mount-notify" 2>/dev/null)
[[ $notify_seen == unset ]] && ok "rclone mount does not inherit NOTIFY_SOCKET" || ko "rclone mount does not inherit NOTIFY_SOCKET" "got: ${notify_seen:-rclone mount not called}"

echo "keyring password (forget)"
make_bin bin-keyring rclone fusermount3 zenity
cat >"$WORK/bin-keyring/secret-tool" <<KEYRING
#!/bin/bash
# Stateful fake: the stored password lives in $WORK/secret.
case "\$1" in
  lookup) cat "$WORK/secret" 2>/dev/null ;;
  clear) rm -f "$WORK/secret" ;;
  store) cat >"$WORK/secret" ;;
esac
KEYRING
chmod +x "$WORK/bin-keyring/secret-tool"
printf 'gdrive:  drive\n' >"$REMOTES"
echo hunter2 >"$WORK/secret"
check "a stored, working password is reported" '.keyringStored == true and .locked == false' "$(run bin-keyring status "$BASE" '' '')"
touch "$WORK/locked"
check "a stored password that fails is reported as badPassword" \
  '.locked == true and .keyringStored == true and (.issues | index("badPassword"))' "$(run bin-keyring status "$BASE" '' '')"
check "forget deletes the password" '.ok == true and .action == "forget"' "$(run bin-keyring forget)"
[[ ! -e $WORK/secret ]] && ok "the keyring entry is gone" || ko "the keyring entry is gone"
check "after forget the config is locked, nothing stored" \
  '.locked == true and .keyringStored == false and ((.issues | index("badPassword")) | not)' "$(run bin-keyring status "$BASE" '' '')"
check "forget refuses without secret-tool" '.error == "secretToolMissing"' "$(run bin-no-keyring forget)"
rm -f "$WORK/locked"
check "no stored password on a plain config" '.keyringStored == false and .locked == false' "$(run bin-keyring status "$BASE" '' '')"

echo "language (English by default, French when Omarchy or the system is French)"
if command -v node >/dev/null 2>&1; then
  node_out=$(node -e '
    const fs = require("fs");
    const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\.pragma library\s*/, "");
    const L = new Function(src + "; return { resolve, base, pluralCategory, normalize };")();
    const cases = [
      ["Omarchy fr wins over an English system", L.resolve("fr", "", "", "en_US.UTF-8"), "fr"],
      ["Omarchy en wins over a French system", L.resolve("en", "", "", "fr_FR.UTF-8"), "en"],
      ["no Omarchy language: LANG fr_FR.UTF-8 gives fr-FR (fr.json via its base)", L.resolve("", "", "", "fr_FR.UTF-8"), "fr-FR"],
      ["LC_ALL overrides LANG", L.resolve("", "fr_CA.UTF-8", "", "en_US.UTF-8"), "fr-CA"],
      ["LC_MESSAGES overrides LANG", L.resolve("", "", "fr_BE@euro", "en_US.UTF-8"), "fr-BE"],
      ["nothing set gives en", L.resolve("", "", "", ""), "en"],
      ["C locale gives en", L.resolve("", "", "", "C.UTF-8"), "en"],
      ["garbage Omarchy value falls through to LANG", L.resolve("<b>", "", "", "fr_FR.UTF-8"), "fr-FR"],
      ["base of fr-CA is fr", L.base("fr-CA"), "fr"],
      ["fr plural: 0 is one", L.pluralCategory("fr", 0), "one"],
      ["fr plural: 2 is other", L.pluralCategory("fr", 2), "other"],
      ["en plural: 0 is other", L.pluralCategory("en", 0), "other"],
      ["en plural: 1 is one", L.pluralCategory("en", 1), "one"],
    ];
    for (const [name, got, want] of cases)
      console.log((got === want ? "ok" : "FAIL") + "\t" + name + (got === want ? "" : " (got " + got + ")"));
  ' "$ROOT/Language.js")
  while IFS=$'\t' read -r status name; do
    [[ $status == ok ]] && ok "$name" || ko "$name"
  done <<<"$node_out"
else
  echo "  skip Language.js tests (node not installed)"
fi

make_bin bin-lang rclone fusermount3 secret-tool zenity
rm -f "$WORK/bin-lang/mountpoint"  # a symlink to the real binary: never write through it
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin-lang/mountpoint"; chmod +x "$WORK/bin-lang/mountpoint"
printf '#!/bin/sh\nprintf "%%s" "$2" >"%s"\n' "$WORK/notified" >"$WORK/bin-lang/notify-send"; chmod +x "$WORK/bin-lang/notify-send"
printf 'gdrive:  drive\n' >"$REMOTES"
notified() { # notified <omarchy language or -> <LANG>
  rm -f "$WORK/notified" "$WORK/language"
  [[ $1 != - ]] && echo "$1" >"$WORK/language"
  HOME="$WORK/home" PATH="$WORK/bin-lang" RCLONE_CONFIG="$CONFIG" LANG="$2" LC_ALL= LC_MESSAGES= \
    OMARCHY_LANGUAGE_FILE="$WORK/language" bash "$HELPER" unmount "$BASE" gdrive >/dev/null
  cat "$WORK/notified" 2>/dev/null
}
[[ $(notified - en_US.UTF-8) == "Unmounted gdrive" ]] && ok "helper: English by default" || ko "helper: English by default" "$(notified - en_US.UTF-8)"
[[ $(notified - fr_FR.UTF-8) == "gdrive démonté" ]] && ok "helper: French from LANG" || ko "helper: French from LANG" "$(notified - fr_FR.UTF-8)"
[[ $(notified fr en_US.UTF-8) == "gdrive démonté" ]] && ok "helper: French from the Omarchy language" || ko "helper: French from the Omarchy language"
[[ $(notified en fr_FR.UTF-8) == "Unmounted gdrive" ]] && ok "helper: Omarchy language wins over LANG" || ko "helper: Omarchy language wins over LANG"
[[ $(notified - de_DE.UTF-8) == "Unmounted gdrive" ]] && ok "helper: untranslated language falls back to English" || ko "helper: untranslated language falls back to English"

echo "free space and upload progress"
make_bin bin-mounted rclone fusermount3 secret-tool zenity
rm -f "$WORK/bin-mounted/mountpoint"
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin-mounted/mountpoint"; chmod +x "$WORK/bin-mounted/mountpoint"
printf '#!/bin/sh\nprintf "%%s\\n" "header" "$(cat %s)"\n' "$WORK/df-out" >"$WORK/bin-mounted/df"; chmod +x "$WORK/bin-mounted/df"
printf 'gdrive:  drive\n' >"$REMOTES"
echo "2000000000000 500000000000" >"$WORK/df-out"
check "a mounted remote reports its free space" \
  '.remotes[0].mounted and .remotes[0].space == {total: 2000000000000, free: 500000000000}' "$(run bin-mounted status "$BASE" '' '')"
echo "1125899906842624 1125899906842624" >"$WORK/df-out"
check "the 1 PiB placeholder of backends without quota is unknown" '.remotes[0].space == null' "$(run bin-mounted status "$BASE" '' '')"
echo "garbage" >"$WORK/df-out"
check "unreadable df output is unknown" '.remotes[0].space == null' "$(run bin-mounted status "$BASE" '' '')"
check "an unmounted remote has no space" '.remotes[0].space == null' "$(run bin-full status "$BASE" '' '')"

check "activity without sockets is empty" '.ok and .remotes == {}' "$(run bin-mounted activity "$BASE")"
mkdir -p "$WORK/run/rclone-mounter"
if command -v python3 >/dev/null 2>&1; then
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$WORK/run/rclone-mounter/gdrive.sock"
  echo '{"diskCache":{"path":"/cache/gdrive","uploadsInProgress":2,"uploadsQueued":1,"erroredFiles":0}}' >"$WORK/rc-vfs.json"
  echo '{"transferring":[{"name":"a","bytes":10,"size":40,"speed":5,"dstFs":"gdrive:"},{"name":"b","bytes":5,"size":10,"speed":1,"dstFs":"gdrive:"},{"name":"dl","bytes":99,"size":99,"speed":9,"dstFs":"/cache/gdrive"}]}' >"$WORK/rc-core.json"
  out=$(run bin-mounted activity "$BASE")
  check "activity reports uploads from the rc socket" '.remotes.gdrive.inProgress == 2 and .remotes.gdrive.queued == 1' "$out"
  check "activity sums uploads and skips transfers into the cache" '.remotes.gdrive | .bytes == 15 and .size == 50 and .speed == 6' "$out"
  check "activity ignores sockets of remotes that are not mounted" '.remotes == {}' "$(run bin-full activity "$BASE")"
  echo 'not json' >"$WORK/rc-core.json"
  check "activity survives a bad core/stats reply" '.remotes.gdrive.inProgress == 2 and .remotes.gdrive.bytes == 0' "$(run bin-mounted activity "$BASE")"
  ln -s gdrive.sock "$WORK/run/rclone-mounter/..sock" 2>/dev/null
  check "activity ignores sockets with an invalid name" '(.remotes | keys) == ["gdrive"]' "$(run bin-mounted activity "$BASE")"
  # Sockets are now per mount: <remote>.<token>.sock. Two live ones (an old
  # process still finishing next to a new mount) add up.
  rm -f "$WORK/run/rclone-mounter/"*.sock
  echo '{"transferring":[{"bytes":10,"size":40,"speed":5,"dstFs":"gdrive:"}]}' >"$WORK/rc-core.json"
  for t in 111 222; do
    python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$WORK/run/rclone-mounter/gdrive.$t.sock"
  done
  out=$(run bin-mounted activity "$BASE")
  check "per-mount sockets are matched to their remote and added up" \
    '(.remotes | keys) == ["gdrive"] and .remotes.gdrive.inProgress == 4 and .remotes.gdrive.bytes == 20' "$out"
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$WORK/run/rclone-mounter/my.nas.333.sock"
  check "a remote name with dots keeps them" '(.remotes | keys) == ["gdrive", "my.nas"]' "$(run bin-mounted activity "$BASE")"
  rm -f "$WORK/run/rclone-mounter/"*.sock

  echo "stale" >"$WORK/run/rclone-mounter/gdrive.1.sock"           # dead: not a socket
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$WORK/run/rclone-mounter/gdrive.2.sock"
  : >"$WORK/run/rclone-mounter/photos.3.sock"
  run bin-full mount "$BASE" gdrive full '' 0 >/dev/null
  [[ ! -e $WORK/run/rclone-mounter/gdrive.1.sock ]] && ok "mount drops dead sockets of the remote" || ko "mount drops dead sockets of the remote"
  [[ -S $WORK/run/rclone-mounter/gdrive.2.sock ]] && ok "mount keeps live sockets" || ko "mount keeps live sockets"
  [[ -e $WORK/run/rclone-mounter/photos.3.sock ]] && ok "mount leaves other remotes' sockets alone" || ko "mount leaves other remotes' sockets alone"
  grep -qE "^unix://$WORK/run/rclone-mounter/gdrive\.[0-9]+\.sock\$" "$WORK/mount-args" &&
    ok "mount uses a socket of its own" || ko "mount uses a socket of its own" "$(grep unix "$WORK/mount-args")"
  rm -f "$WORK/run/rclone-mounter/"*.sock
else
  echo "  skip rc socket tests (python3 not installed)"
fi

# No reachable socket: pending uploads come from the VFS cache metadata.
mkdir -p "$BASE/gdrive" "$WORK/home/.cache/rclone/vfsMeta/gdrive/dir"
printf '{"Size": 3000, "Dirty": true}' >"$WORK/home/.cache/rclone/vfsMeta/gdrive/dir/a"
printf '{"Size": 500, "Dirty": true}' >"$WORK/home/.cache/rclone/vfsMeta/gdrive/b"
printf '{"Size": 9999, "Dirty": false}' >"$WORK/home/.cache/rclone/vfsMeta/gdrive/c"
check "without a socket, pending uploads come from the cache" \
  '.remotes.gdrive | .fromCache and .queued == 2 and .pending == 3500 and .speed == 0' "$(run bin-mounted activity "$BASE")"
check "the cache is not read for unmounted remotes" '.remotes == {}' "$(run bin-full activity "$BASE")"
rm -f "$WORK/home/.cache/rclone/vfsMeta/gdrive/dir/a" "$WORK/home/.cache/rclone/vfsMeta/gdrive/b"
check "a clean cache means no activity" '.remotes == {}' "$(run bin-mounted activity "$BASE")"
check "activity refuses a relative mount folder" '.error == "invalidBase"' "$(run bin-mounted activity relative)"

echo "sync tasks"
# A fake systemctl records its calls; units are written under a private
# XDG_CONFIG_HOME, so nothing reaches the real user manager.
SYNC_HOME="$WORK/sync-home"
REAL_RCLONE=$(command -v rclone)
make_bin bin-sync fusermount3 secret-tool zenity
for tool in mktemp mv readlink flock find ls touch sort uniq wc; do
  real=$(command -v "$tool") && ln -sf "$real" "$WORK/bin-sync/$tool"
done
cat >"$WORK/bin-sync/systemctl" <<SYSTEMCTL
#!/bin/bash
printf '%s\n' "\$*" >>"$WORK/systemctl.log"
case "\$*" in
  *is-active*) [[ -e "$WORK/active" ]] && exit 0; exit 3 ;;
  *list-timers*) echo '[{"unit":"rclone-mounter-sync-notes.timer","next":1800000000000000}]' ;;
esac
exit 0
SYSTEMCTL
chmod +x "$WORK/bin-sync/systemctl"
SYNC_CONF="$WORK/sync-rclone.conf"
printf '[rmt]\ntype = alias\nremote = %s/sync-remote\n[ro]\ntype = alias\nremote = %s/sync-remote\n' "$WORK" "$WORK" >"$SYNC_CONF"
srun() { # srun <args...>: the helper with a real rclone on a local alias remote
  HOME="$SYNC_HOME" PATH="$WORK/bin-sync" RCLONE_CONFIG="$SYNC_CONF" XDG_RUNTIME_DIR="$WORK/run" \
    XDG_CONFIG_HOME="$SYNC_HOME/.config" XDG_STATE_HOME="$SYNC_HOME/.local/state" \
    XDG_CACHE_HOME="$SYNC_HOME/.cache" LANG=en_US.UTF-8 OMARCHY_LANGUAGE_FILE=/nonexistent bash "$HELPER" "$@"
}
task() { # task <name> <mode> <schedule> [extra jq]
  jq -cn --arg n "$1" --arg m "$2" --arg s "$3" \
    "{name: \$n, local: \"~/Notes\", remote: \"rmt\", path: \"notes\", mode: \$m, schedule: \$s, interval: \"10min\"} ${4:-}"
}
UNITS="$SYNC_HOME/.config/systemd/user"
SSTATE="$SYNC_HOME/.local/state/rclone-mounter/syncs"
if [[ -n $REAL_RCLONE ]]; then
  ln -sf "$REAL_RCLONE" "$WORK/bin-sync/rclone"
  mkdir -p "$SYNC_HOME/Notes" "$WORK/sync-remote/notes"
  echo local >"$SYNC_HOME/Notes/a.md"
  echo remote >"$WORK/sync-remote/notes/b.md"

  check "a task name with a path is refused" '.error == "invalidSyncName"' "$(srun sync-save '' '' "$(task ../x copy manual)")"
  check "a relative local folder is refused" '.error == "invalidLocal"' "$(srun sync-save '' '' "$(task notes copy manual '| .local = "Notes"')")"
  check "a remote path with .. is refused" '.error == "invalidPath"' "$(srun sync-save '' '' "$(task notes copy manual '| .path = "a/../../b"')")"
  check "an unknown sync mode is refused" '.error == "invalidSyncMode"' "$(srun sync-save '' '' "$(task notes move manual)")"
  check "a bad interval is refused" '.error == "invalidInterval"' "$(srun sync-save '' '' "$(task notes copy timer '| .interval = "5; rm -rf"')")"
  check "a read-only remote is refused" '.error == "remoteReadOnly"' "$(srun sync-save 'ro' '' "$(task notes copy manual '| .remote = "ro"')")"
  check "a hidden remote is refused" '.error == "remoteHidden"' "$(srun sync-save '' 'rmt' "$(task notes copy manual)")"
  check "an exclude with a control character is refused" '.error == "invalidExcludes"' \
    "$(srun sync-save '' '' "$(task notes copy manual '| .excludes = ["a\nb"]')")"
  check "an unknown remote is refused" '.error == "unknownRemote"' "$(srun sync-save '' '' "$(task notes copy manual '| .remote = "nope"')")"
  check "a markup-shaped remote name is refused" '.error == "invalidName"' "$(srun sync-save '' '' "$(task notes copy manual '| .remote = "<b>x"')")"

  out=$(srun sync-preview '' '' "$(task notes bisync timer '| .excludes = ["*.tmp", " "]')")
  check "preview of a new bisync counts the first copies" '.ok and .copies == 2 and .deletes == 0' "$out"
  check "preview trims and drops empty excludes" '.task.excludes == ["*.tmp"]' "$out"
  [[ ! -e $SYNC_HOME/.config/rclone-mounter/syncs.json ]] && ok "preview saves nothing" || ko "preview saves nothing"

  out=$(srun sync-save '' '' "$(task notes bisync timer)")
  check "a scheduled task is saved" '.ok and .task.local == "'"$SYNC_HOME"'/Notes"' "$out"
  check "syncs.json lists it" '.syncs | length == 1 and .[0].name == "notes"' "$(cat "$SYNC_HOME/.config/rclone-mounter/syncs.json")"
  [[ -z $(find "$SYNC_HOME/.config/rclone-mounter" -name '.syncs.*') ]] && ok "syncs.json is written without leftovers" || ko "syncs.json is written without leftovers"
  head -n 1 "$UNITS/rclone-mounter-sync@.service" | grep -q '^# Generated by io.github.snouhaud.rclone-mounter' &&
    ok "the service template carries the ownership mark" || ko "the service template carries the ownership mark"
  grep -qF "ExecStart=/bin/bash \"$HELPER\" sync-exec %i" "$UNITS/rclone-mounter-sync@.service" &&
    ok "the service runs the helper" || ko "the service runs the helper" "$(grep ExecStart "$UNITS/rclone-mounter-sync@.service")"
  grep -qx 'OnUnitInactiveSec=10min' "$UNITS/rclone-mounter-sync-notes.timer" && ok "the timer uses the interval" || ko "the timer uses the interval"
  grep -q 'enable rclone-mounter-sync-notes.timer' "$WORK/systemctl.log" && ok "the timer is enabled" || ko "the timer is enabled"
  [[ -e $SSTATE/notes.resync ]] && ok "a new bisync starts with a resync" || ko "a new bisync starts with a resync"
  check "a second task with the same name is refused" '.error == "syncExists"' "$(srun sync-save '' '' "$(task notes copy manual)")"

  srun sync-exec notes >/dev/null 2>&1
  check "the first run succeeds" '.status == "ok"' "$(cat "$SSTATE/notes.json")"
  [[ -e $SYNC_HOME/Notes/b.md && -e $WORK/sync-remote/notes/a.md ]] && ok "the first run copies both ways" || ko "the first run copies both ways"
  [[ ! -e $SSTATE/notes.resync ]] && ok "the resync mark is consumed" || ko "the resync mark is consumed"
  echo l2 >>"$SYNC_HOME/Notes/a.md"; sleep 1; echo r2 >>"$WORK/sync-remote/notes/a.md"
  srun sync-exec notes >/dev/null 2>&1
  check "a file changed on both sides is a conflict" '.status == "conflicts" and .conflicts == 1' "$(cat "$SSTATE/notes.json")"
  ls "$SYNC_HOME/Notes" | grep -q 'a.md.conflict' && ok "both versions of a conflict are kept" || ko "both versions of a conflict are kept"

  out=$(srun syncs)
  check "syncs lists the task with its result and next run" \
    '.syncs[0] | .name == "notes" and .state.status == "conflicts" and .next == 1800000000 and .active == false' "$out"
  printf '{"status":"running","started":1}' >"$SSTATE/notes.json"
  check "a run that died is reported as interrupted" '.syncs[0].state.status == "interrupted"' "$(srun syncs)"

  : >"$WORK/systemctl.log"
  check "pause works on a scheduled task" '.ok and .action == "pause"' "$(srun sync-pause notes)"
  grep -q 'disable --now rclone-mounter-sync-notes.timer' "$WORK/systemctl.log" && ok "pause disables the timer" || ko "pause disables the timer"
  check "resume works" '.ok and .action == "resume"' "$(srun sync-resume notes)"

  out=$(srun sync-save '' '' "$(task notes bisync manual)" notes)
  check "a task can become on demand" '.ok and .task.schedule == "manual" and .task.paused == false' "$out"
  [[ ! -e $UNITS/rclone-mounter-sync-notes.timer ]] && ok "an on-demand task has no timer" || ko "an on-demand task has no timer"
  [[ ! -e $SSTATE/notes.resync ]] && ok "changing only the schedule needs no resync" || ko "changing only the schedule needs no resync"
  check "pause is refused on an on-demand task" '.error == "notScheduled"' "$(srun sync-pause notes)"
  : >"$WORK/systemctl.log"
  check "an on-demand task runs on request" '.ok and .action == "run"' "$(srun sync-run notes)"
  grep -q 'start --no-block rclone-mounter-sync@notes.service' "$WORK/systemctl.log" && ok "run starts the service" || ko "run starts the service"
  [[ -e $SSTATE/notes.manual ]] && ok "a requested run is marked manual (notifies on success)" || ko "a requested run is marked manual"
  check "run refuses an unknown flag" '.error == "usage"' "$(srun sync-run notes '--delete')"
  touch "$WORK/active"
  check "saving a running task is refused" '.error == "syncRunning"' "$(srun sync-save '' '' "$(task notes bisync timer)" notes)"
  rm -f "$WORK/active"
  srun sync-save '' '' "$(task notes bisync timer)" notes >/dev/null
  [[ -e $UNITS/rclone-mounter-sync-notes.timer ]] && ok "back to scheduled: the timer is back" || ko "back to scheduled: the timer is back"

  printf 'not ours\n' >"$UNITS/rclone-mounter-sync-other.timer"
  check "a unit this plugin did not write is never replaced" '.error == "unitConflict"' "$(srun sync-save '' '' "$(task other copy timer)")"
  [[ $(cat "$UNITS/rclone-mounter-sync-other.timer") == "not ours" ]] && ok "the foreign unit is untouched" || ko "the foreign unit is untouched"
  rm -f "$UNITS/rclone-mounter-sync-other.timer"

  mkdir -p "$SYNC_HOME/Backup"; echo 1 >"$SYNC_HOME/Backup/keep"; echo 2 >"$SYNC_HOME/Backup/gone"
  srun sync-save '' '' "$(task backup sync manual '| .local = "~/Backup" | .path = "backup"')" >/dev/null
  srun sync-exec backup >/dev/null 2>&1
  rm "$SYNC_HOME/Backup/gone"
  srun sync-exec backup >/dev/null 2>&1
  check "a mirror run reports its deletions" '.status == "ok" and .deletes == 1' "$(cat "$SSTATE/backup.json")"
  [[ ! -e $WORK/sync-remote/backup/gone ]] && ok "the mirror removes what the local folder lost" || ko "the mirror removes what the local folder lost"
  [[ -n $(find "$WORK/sync-remote/backup/.rclone-mounter-archive" -name gone 2>/dev/null) ]] &&
    ok "a mirrored deletion is kept in the archive" || ko "a mirrored deletion is kept in the archive"

  check "remove deletes the task" '.ok and .action == "remove"' "$(srun sync-remove backup)"
  [[ -e $SYNC_HOME/Backup/keep && -e $WORK/sync-remote/backup/keep ]] && ok "remove never deletes files" || ko "remove never deletes files"
  check "removing an unknown task is refused" '.error == "unknownSync"' "$(srun sync-remove backup)"

  # Locked config: the run stops before calling rclone sync.
  rm -f "$WORK/bin-sync/rclone"
  cp "$WORK/fake-rclone" "$WORK/bin-sync/rclone"; chmod +x "$WORK/bin-sync/rclone"
  echo '[x]' >"$CONFIG"; touch "$WORK/locked"
  HOME="$SYNC_HOME" PATH="$WORK/bin-sync" RCLONE_CONFIG="$CONFIG" XDG_RUNTIME_DIR="$WORK/run" \
    XDG_CONFIG_HOME="$SYNC_HOME/.config" XDG_STATE_HOME="$SYNC_HOME/.local/state" bash "$HELPER" sync-exec notes >/dev/null 2>&1
  check "a locked config stops the run as locked" '.status == "locked"' "$(cat "$SSTATE/notes.json")"
  rm -f "$WORK/locked"
else
  echo "  skip sync task tests (rclone not installed)"
fi

echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
