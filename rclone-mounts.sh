#!/bin/bash
# Backend for the io.github.snouhaud.rclone-mounter Omarchy shell plugin.
# Non-interactive (except `unlock`): every command prints one JSON line.
#
# An encrypted rclone config is unlocked with the password stored in the
# Secret Service keyring under the attributes `service rclone key config`
# (store it with: secret-tool store --label="rclone config" service rclone key config).
#
#   rclone-mounts.sh status  <base> <excluded,csv> <readonly,csv>
#   rclone-mounts.sh mount   <base> <remote> <full|writes|read-only> <readonly,csv> <open:0|1>
#   rclone-mounts.sh unmount <base> <remote>
#   rclone-mounts.sh activity <base>   # upload progress of mounts that have an rc socket
#   rclone-mounts.sh unlock
#   rclone-mounts.sh forget        # delete the stored password from the keyring
#
# Sync tasks (see "Sync tasks" below):
#   rclone-mounts.sh syncs
#   rclone-mounts.sh sync-preview <readonly,csv> <excluded,csv> <task json>
#   rclone-mounts.sh sync-save    <readonly,csv> <excluded,csv> <task json> [previous name]
#   rclone-mounts.sh sync-run     <name> [resync|force]
#   rclone-mounts.sh sync-stop|sync-pause|sync-resume|sync-remove <name>
#   rclone-mounts.sh sync-exec    <name>   # run by rclone-mounter-sync@<name>.service
#   rclone-mounts.sh pick-folder  [start]  # folder dialog (zenity)
#
# Arguments arrive as argv from QML (never through a shell string) and are
# validated here before use.

# Keep the caller's locale for ui_lang before forcing a stable one for tools.
ORIG_LC_ALL="${LC_ALL:-}"
export LC_ALL=C.UTF-8
set -o pipefail

json_error() {
  jq -cn --arg code "$1" --arg detail "${2:-}" '{ok: false, error: $code, detail: ($detail | .[0:300])}'
  exit 0
}

command -v jq >/dev/null 2>&1 || { echo '{"ok":false,"error":"jqMissing"}'; exit 0; }

# --- Prerequisites ----------------------------------------------------------
have_rclone() { command -v rclone >/dev/null 2>&1; }
have_fuse() { command -v fusermount3 >/dev/null 2>&1 && [[ -c /dev/fuse ]]; }
have_secret_tool() { command -v secret-tool >/dev/null 2>&1; }
have_zenity() { command -v zenity >/dev/null 2>&1; }

# UI language for notifications and the password dialog: the Omarchy language
# when set, else the system locale, else English (same rule as Language.js).
ui_lang() {
  local file="${OMARCHY_LANGUAGE_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/language}"
  local code=""
  [[ -f $file ]] && code=$(head -n 1 "$file" | tr -d '[:space:]')
  [[ -n $code ]] || code="${ORIG_LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  code="${code%%[._@-]*}"
  [[ $code =~ ^[a-zA-Z]{2,3}$ && $code != C ]] || code=en
  printf '%s' "${code,,}"
}

# msg <key> [args...]: a translated message (French or English).
msg() {
  local key="$1"; shift
  local fr=0
  [[ $(ui_lang) == fr ]] && fr=1
  case "$key" in
    mounted) ((fr)) && printf '%s monté sur %s (%s)' "$@" || printf 'Mounted %s at %s (%s)' "$@" ;;
    unmounted) ((fr)) && printf '%s démonté' "$@" || printf 'Unmounted %s' "$@" ;;
    password) ((fr)) && printf 'Mot de passe de la configuration rclone' || printf 'rclone configuration password' ;;
    forgotten) ((fr)) && printf 'Mot de passe rclone supprimé du trousseau' || printf 'rclone password removed from the keyring' ;;
    syncDone) ((fr)) && printf 'Synchro %s terminée' "$@" || printf 'Sync %s finished' "$@" ;;
    syncConflicts) ((fr)) && printf 'Synchro %s : %s conflit(s), les deux versions sont gardées' "$@" || printf 'Sync %s: %s conflict(s), both versions kept' "$@" ;;
    syncTooManyDeletes) ((fr)) && printf 'Synchro %s arrêtée : trop de suppressions, à vérifier' "$@" || printf 'Sync %s stopped: too many deletions, please check' "$@" ;;
    syncNeedsResync) ((fr)) && printf 'Synchro %s : une resynchronisation est nécessaire' "$@" || printf 'Sync %s needs a resync' "$@" ;;
    pickFolder) ((fr)) && printf 'Dossier local à synchroniser' || printf 'Local folder to sync' ;;
    syncFailed) ((fr)) && printf 'Échec de la synchro %s' "$@" || printf 'Sync %s failed' "$@" ;;
  esac
}

# Desktop notification, skipped quietly when notify-send is not installed.
notify() {
  command -v notify-send >/dev/null 2>&1 && notify-send "rclone" "$1" 2>/dev/null
  return 0
}

# Sets CONFIG_PATH; succeeds when the rclone config file exists and is non-empty.
# Honors RCLONE_CONFIG through rclone itself.
have_config() {
  CONFIG_PATH=$(rclone config file 2>/dev/null | tail -n 1)
  [[ -n $CONFIG_PATH && -s $CONFIG_PATH ]]
}

require_rclone() { have_rclone || json_error rcloneMissing; }
require_fuse() { have_fuse || json_error fuseMissing; }
require_config() { have_config || json_error noConfig "$CONFIG_PATH"; }
require_secret_tool() { have_secret_tool || json_error secretToolMissing; }
require_zenity() { have_zenity || json_error zenityMissing; }

# Status reply when a prerequisite blocks listing remotes.
status_blocked() {
  printf '%s\n' "$@" | jq -cRs --arg base "$BASE" --arg config "${CONFIG_PATH:-}" \
    --argjson stored "$(keyring_stored_json)" \
    '{ok: true, locked: false, base: $base, configPath: $config, keyringStored: $stored,
      issues: (split("\n") | map(select(. != ""))), remotes: []}'
  exit 0
}

# "true" when a config password is stored in the keyring, else "false".
keyring_stored_json() {
  if have_secret_tool && [[ -n $(secret-tool lookup service rclone key config 2>/dev/null) ]]; then
    echo true
  else
    echo false
  fi
}

# Sets BASE (no subshell, so json_error really ends the script).
expand_base() {
  local base="${1:-$HOME/mnt}"
  [[ -z $base ]] && base="$HOME/mnt"
  [[ $base == "~" ]] && base="$HOME"
  [[ $base == "~/"* ]] && base="$HOME/${base#\~/}"
  [[ $base == /* ]] || json_error invalidBase "$base"
  BASE="${base%/}"
}

# Each mount serves rclone's remote control on a unix socket in this folder
# (mode 0700, inside $XDG_RUNTIME_DIR), so the panel can read upload progress.
# Each mount gets its own socket, <remote>.<token>.sock: a process that is still
# shutting down after an unmount removes its socket file by path when it exits,
# and must not take the socket of a newer mount of the same remote with it.
rc_dir() { printf '%s/rclone-mounter' "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; }

# Prints the remote a socket belongs to: <remote>.<digits>.sock, or the
# <remote>.sock of version 2.1.0.
sock_remote() {
  local base="${1##*/}"
  base="${base%.sock}"
  local token="${base##*.}" rest="${base%.*}"
  if [[ $base == *.* && $token =~ ^[0-9]+$ ]] && valid_remote "$rest"; then
    printf '%s' "$rest"
  else
    printf '%s' "$base"
  fi
}

# Folder where rclone keeps the VFS cache metadata (honors RCLONE_CACHE_DIR).
vfs_meta_dir() {
  printf '%s/vfsMeta/%s' "${RCLONE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/rclone}" "$1"
}

# Uploads still pending in the VFS cache: files whose metadata is "Dirty".
# Fallback for mounts whose rc socket cannot be reached; no speed or progress.
cache_pending_json() {
  local meta
  meta=$(vfs_meta_dir "$1")
  [[ -d $meta ]] || { printf 'null'; return; }
  timeout 5 grep -rlZ --include='*' -E '"Dirty": *true' -- "$meta" 2>/dev/null |
    timeout 5 xargs -0 -r cat -- 2>/dev/null |
    jq -cs 'map(select(type == "object" and .Dirty == true)) |
      if length == 0 then null else {files: length, size: (map(.Size // 0) | add)} end' 2>/dev/null ||
    printf 'null'
}

# Prints {"total":N,"free":N} for a mount point, or null when unknown. rclone
# reports 1 PiB (2^50) for backends that cannot tell their quota.
space_json() {
  local total free
  read -r total free < <(timeout 5 df -B1 --output=size,avail -- "$1" 2>/dev/null | tail -n 1)
  if [[ $total =~ ^[0-9]+$ && $free =~ ^[0-9]+$ ]] && ((total > 0 && total < 1125899906842624)); then
    printf '{"total":%s,"free":%s}' "$total" "$free"
  else
    printf 'null'
  fi
}

valid_remote() {
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9_.@+-]{0,63}$ ]]
}

in_csv() {
  local needle="$1" csv="$2" item
  IFS=',' read -ra items <<<"$csv"
  for item in "${items[@]}"; do
    item="${item#"${item%%[![:space:]]*}"}"
    item="${item%"${item##*[![:space:]]}"}"
    [[ $item == "$needle" ]] && return 0
  done
  return 1
}

# Password: GNOME keyring only. Prompting happens in `unlock`, never in status.
load_password() {
  local p
  have_secret_tool || return 1
  p=$(secret-tool lookup service rclone key config 2>/dev/null)
  [[ -n $p ]] || return 1
  export RCLONE_CONFIG_PASS="$p"
}

list_remotes() {
  # Prints "name<TAB>type" lines.
  rclone listremotes --long --ask-password=false </dev/null 2>/dev/null | awk '{ n=$1; sub(/:$/, "", n); print n "\t" $2 }'
}

cmd_status() {
  local base excluded readonly_csv
  expand_base "$1"; base="$BASE"
  excluded="$2"
  readonly_csv="$3"

  local issues=()
  have_rclone || status_blocked rcloneMissing
  have_fuse || issues+=(fuseMissing)
  have_config || status_blocked "${issues[@]}" noConfig

  # A plain (unencrypted) config works without a password.
  load_password
  local listing
  if ! listing=$(list_remotes); then
    # Locked: no stored password, or a stored one that no longer works.
    # Unlocking needs a keyring client and a password dialog.
    local stored=false
    if [[ -n ${RCLONE_CONFIG_PASS:-} ]]; then
      stored=true
      issues+=(badPassword)
    fi
    have_secret_tool || issues+=(secretToolMissing)
    have_zenity || issues+=(zenityMissing)
    printf '%s\n' "${issues[@]}" | jq -cRs --arg base "$base" --arg config "$CONFIG_PATH" \
      --argjson stored "$stored" \
      '{ok: true, locked: true, base: $base, configPath: $config, keyringStored: $stored,
        issues: (split("\n") | map(select(. != ""))), remotes: []}'
    exit 0
  fi
  [[ -n $listing ]] || issues+=(noRemotes)

  local name type mounted mode space rows=()
  while IFS=$'\t' read -r name type; do
    [[ -z $name ]] && continue
    valid_remote "$name" || continue
    in_csv "$name" "$excluded" && continue
    mounted=false
    mode=""
    space=null
    if mountpoint -q "$base/$name" 2>/dev/null; then
      mounted=true
      mode=$(head -c 16 "$base/.$name.mode" 2>/dev/null)
      space=$(space_json "$base/$name")
    fi
    forced=false
    in_csv "$name" "$readonly_csv" && forced=true
    rows+=("$(jq -cn --arg name "$name" --arg type "$type" --arg path "$base/$name" \
      --arg mode "$mode" --argjson mounted "$mounted" --argjson forced "$forced" --argjson space "$space" \
      '{name: $name, type: $type, path: $path, mounted: $mounted, mode: $mode, forcedReadOnly: $forced, space: $space}')")
  done <<<"$listing"

  ((${#rows[@]})) || rows=("null")
  local issues_json
  issues_json=$(printf '%s\n' "${issues[@]}" | jq -cRs 'split("\n") | map(select(. != ""))')
  local stored=false
  [[ -n ${RCLONE_CONFIG_PASS:-} ]] && stored=true
  printf '%s\n' "${rows[@]}" | jq -cs --arg base "$base" --arg config "$CONFIG_PATH" \
    --argjson issues "$issues_json" --argjson stored "$stored" \
    '{ok: true, locked: false, base: $base, configPath: $config, keyringStored: $stored,
      issues: $issues, remotes: map(select(. != null))}'
}

cmd_mount() {
  local base name mode readonly_csv open_after
  expand_base "$1"; base="$BASE"
  name="$2"
  mode="$3"
  readonly_csv="$4"
  open_after="$5"

  valid_remote "$name" || json_error invalidName "$name"
  case "$mode" in full|writes|read-only) ;; *) json_error invalidMode "$mode" ;; esac
  in_csv "$name" "$readonly_csv" && mode="read-only"

  require_rclone
  require_fuse
  require_config
  load_password
  list_remotes | cut -f1 | grep -qxF -- "$name" || json_error unknownRemote "$name"

  local target="$base/$name"
  local state="$base/.$name.mode"
  if mountpoint -q "$target" 2>/dev/null; then
    jq -cn --arg name "$name" '{ok: true, action: "mount", name: $name, already: true}'
    exit 0
  fi

  local sockdir sock old
  sockdir=$(rc_dir)
  sock="$sockdir/$name.$(date +%s%N).sock"
  # Drop sockets of earlier mounts of this remote that no process answers on.
  for old in "$sockdir"/*.sock; do
    [[ -e $old && $(sock_remote "$old") == "$name" ]] || continue
    timeout 2 rclone rc --unix-socket "$old" core/pid </dev/null >/dev/null 2>&1 || rm -f -- "$old"
  done
  local opts=()
  # A unix socket path is limited to 108 bytes; without one the mount still
  # works, the panel just cannot show its upload progress.
  if ((${#sock} < 100)) && mkdir -p -m 700 -- "$sockdir" && chmod 700 -- "$sockdir"; then
    opts+=(--rc --rc-addr "unix://$sock" --rc-no-auth)
  fi

  opts+=(
    --umask 077
    --dir-cache-time 30s
    --poll-interval 0
    --attr-timeout 1s
    --timeout 30s
    --contimeout 15s
    --low-level-retries 3
    --retries 2
    --daemon
    --daemon-timeout 60s
    --sftp-idle-timeout 30s
  )
  case "$mode" in
    full)
      opts+=(--vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h) ;;
    writes)
      opts+=(--vfs-cache-mode writes --vfs-read-chunk-size 32M
             --vfs-read-chunk-size-limit 512M --buffer-size 64M) ;;
    read-only)
      opts+=(--read-only --vfs-cache-mode writes --vfs-read-chunk-size 32M
             --vfs-read-chunk-size-limit 512M) ;;
  esac

  mkdir -p -- "$target" || json_error mountFailed "mkdir $target"
  local err
  # Started from the shell, rclone inherits the NOTIFY_SOCKET of the Hyprland
  # service. Its STOPPING=1 on unmount would make systemd end the whole session.
  err=$(timeout 90 env -u NOTIFY_SOCKET rclone mount "$name:" "$target" "${opts[@]}" 2>&1)

  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    mountpoint -q "$target" && break
    sleep 0.5
  done

  if mountpoint -q "$target"; then
    printf '%s' "$mode" >"$state"
    notify "$(msg mounted "$name" "$target" "$mode")"
    [[ $open_after == 1 ]] && setsid -f env -u LC_ALL xdg-open "$target" >/dev/null 2>&1
    jq -cn --arg name "$name" --arg mode "$mode" '{ok: true, action: "mount", name: $name, mode: $mode}'
  else
    rmdir -- "$target" 2>/dev/null
    json_error mountFailed "$(printf '%s' "$err" | tail -3)"
  fi
}

cmd_unmount() {
  local base name
  expand_base "$1"; base="$BASE"
  name="$2"
  valid_remote "$name" || json_error invalidName "$name"

  local target="$base/$name"
  if mountpoint -q "$target" 2>/dev/null; then require_fuse; fi
  if ! mountpoint -q "$target" 2>/dev/null; then
    rm -f -- "$base/.$name.mode"
    jq -cn --arg name "$name" '{ok: true, action: "unmount", name: $name, already: true}'
    exit 0
  fi

  local err
  if err=$(fusermount3 -uz -- "$target" 2>&1); then
    rm -f -- "$base/.$name.mode"
    rmdir -- "$target" 2>/dev/null
    notify "$(msg unmounted "$name")"
    jq -cn --arg name "$name" '{ok: true, action: "unmount", name: $name}'
  else
    json_error unmountFailed "$err"
  fi
}

# Upload progress of each mounted remote, from its rc socket(s), else from the
# VFS cache metadata. Light enough to poll every few seconds: no listremotes,
# no keyring, no network.
cmd_activity() {
  local base sockdir sock name vfs core dir pending rows=()
  local -A live=()
  expand_base "$1"; base="$BASE"
  sockdir=$(rc_dir)
  require_rclone
  for sock in "$sockdir"/*.sock; do
    [[ -S $sock ]] || continue
    name=$(sock_remote "$sock")
    valid_remote "$name" || continue
    mountpoint -q "$base/$name" 2>/dev/null || continue
    vfs=$(timeout 3 rclone rc --unix-socket "$sock" vfs/stats </dev/null 2>/dev/null) || continue
    jq -e 'type == "object"' >/dev/null 2>&1 <<<"$vfs" || continue
    core=$(timeout 3 rclone rc --unix-socket "$sock" core/stats </dev/null 2>/dev/null)
    jq -e 'type == "object"' >/dev/null 2>&1 <<<"$core" || core='{}'
    live[$name]=1
    # Uploads go from the local VFS cache to the remote; skip transfers into the cache.
    rows+=("$(jq -cn --arg name "$name" --argjson vfs "$vfs" --argjson core "$core" '
      ($vfs.diskCache // {}) as $c
      | [($core.transferring // [])[] | select((.dstFs // "") != ($c.path // "-"))] as $t
      | {name: $name, inProgress: ($c.uploadsInProgress // 0), queued: ($c.uploadsQueued // 0),
         errored: ($c.erroredFiles // 0),
         bytes: ([$t[].bytes // 0] | add // 0), size: ([$t[].size // 0] | add // 0),
         speed: ([$t[].speed // 0] | add // 0)}' 2>/dev/null)")
  done
  for dir in "$base"/*/; do
    name=$(basename -- "$dir")
    valid_remote "$name" && [[ -z ${live[$name]:-} ]] || continue
    mountpoint -q "$base/$name" 2>/dev/null || continue
    pending=$(cache_pending_json "$name")
    [[ $pending != null && -n $pending ]] || continue
    rows+=("$(jq -cn --arg name "$name" --argjson p "$pending" \
      '{name: $name, inProgress: 0, queued: $p.files, errored: 0, bytes: 0, size: 0, speed: 0,
        pending: $p.size, fromCache: true}' 2>/dev/null)")
  done
  # Several live sockets for one remote (an old process still finishing): add up.
  printf '%s\n' "${rows[@]}" | jq -cs '{ok: true, remotes: (map(select(. != null))
    | group_by(.name) | map({key: .[0].name, value: (reduce .[] as $r ({};
        reduce ($r | to_entries[] | select(.key != "name")) as $e (.;
          .[$e.key] = (if ($e.value | type) == "number" then (.[$e.key] // 0) + $e.value else $e.value end)))) })
    | from_entries)}'
}

cmd_unlock() {
  require_rclone
  require_config
  require_secret_tool
  require_zenity
  local p
  p=$(zenity --password --title="$(msg password)" 2>/dev/null) || json_error cancelled
  [[ -n $p ]] || json_error cancelled
  if ! RCLONE_CONFIG_PASS="$p" rclone listremotes --ask-password=false </dev/null >/dev/null 2>&1; then
    json_error badPassword
  fi
  printf '%s' "$p" | secret-tool store --label="rclone config" service rclone key config ||
    json_error keyringFailed
  jq -cn '{ok: true, action: "unlock"}'
}

# Delete the stored config password. Running mounts keep working (rclone
# already decrypted the config); the next mount asks for the password again.
cmd_forget() {
  require_secret_tool
  secret-tool clear service rclone key config 2>/dev/null
  if [[ -n $(secret-tool lookup service rclone key config 2>/dev/null) ]]; then
    json_error forgetFailed
  fi
  notify "$(msg forgotten)"
  jq -cn '{ok: true, action: "forget"}'
}

# --- Sync tasks ---------------------------------------------------------------
# A task copies or synchronizes a local folder with a folder of a remote. Tasks
# live in syncs.json; each runs as rclone-mounter-sync@<name>.service, started
# by its own timer (schedule "timer") or only on request (schedule "manual").
# A task (JSON): {name, local, remote, path, mode: bisync|sync|copy,
#                 schedule: timer|manual, interval: "15min", excludes: [..], paused}
#   sync = mirror local to remote (replaced files kept in an archive folder)
#   copy = send local to remote, never delete

SELF="$(readlink -f -- "${BASH_SOURCE[0]}")"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/rclone-mounter"
SYNCS_FILE="$CONF_DIR/syncs.json"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/rclone-mounter/syncs"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT_PREFIX="rclone-mounter-sync"
UNIT_MARK="# Generated by io.github.snouhaud.rclone-mounter: edits are overwritten."
ARCHIVE=".rclone-mounter-archive"

valid_sync_name() { [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,47}$ ]]; }
service_unit() { printf '%s@%s.service' "$UNIT_PREFIX" "$1"; }
timer_unit() { printf '%s-%s.timer' "$UNIT_PREFIX" "$1"; }
sync_sock() { printf '%s/syncs/%s.sock' "$(rc_dir)" "$1"; }

syncs_json() {
  local raw
  raw=$(cat -- "$SYNCS_FILE" 2>/dev/null)
  jq -ce 'select(type == "object" and (.syncs | type) == "array")' <<<"$raw" 2>/dev/null || echo '{"syncs":[]}'
}

# Prints the task <name> as JSON; fails when there is none.
task_json() {
  syncs_json | jq -ce --arg n "$1" '.syncs[] | select(.name == $n)' 2>/dev/null
}

# Writes syncs.json atomically (temp file in the same folder, then rename).
write_syncs() {
  mkdir -p -m 700 -- "$CONF_DIR" || return 1
  local tmp
  tmp=$(mktemp -- "$CONF_DIR/.syncs.XXXXXX") || return 1
  if jq -c . >"$tmp" && mv -f -- "$tmp" "$SYNCS_FILE"; then return 0; fi
  rm -f -- "$tmp"
  return 1
}

# Expands ~ and checks a local folder path; sets LOCAL_PATH.
expand_local() {
  local p="$1"
  [[ $p == "~" ]] && p="$HOME"
  [[ $p == "~/"* ]] && p="$HOME/${p#\~/}"
  [[ $p == /* && $p != *$'\n'* && ${#p} -le 1024 ]] || return 1
  [[ /$p/ != */../* ]] || return 1
  p="${p%/}"
  [[ -n $p ]] || return 1
  LOCAL_PATH="$p"
}

# Validates a task given as JSON against the remotes and settings. Sets TASK
# (normalized JSON) or ends with a JSON error.
validate_task() {
  local json="$1" readonly_csv="$2" excluded_csv="$3"
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$json" || json_error invalidTask
  local name local remote path mode schedule interval paused excludes
  name=$(jq -r '.name // "" | tostring' <<<"$json")
  local=$(jq -r '.local // "" | tostring' <<<"$json")
  remote=$(jq -r '.remote // "" | tostring' <<<"$json")
  path=$(jq -r '.path // "" | tostring' <<<"$json")
  mode=$(jq -r '.mode // "" | tostring' <<<"$json")
  schedule=$(jq -r '.schedule // "timer" | tostring' <<<"$json")
  interval=$(jq -r '.interval // "15min" | tostring' <<<"$json")
  paused=$(jq -c '.paused == true' <<<"$json")
  excludes=$(jq -c '[(.excludes // []) | if type == "array" then .[] else empty end | tostring
    | gsub("^\\s+|\\s+$"; "") | select(. != "")] | unique' <<<"$json")

  valid_sync_name "$name" || json_error invalidSyncName "$name"
  expand_local "$local" || json_error invalidLocal "$local"
  local="$LOCAL_PATH"
  valid_remote "$remote" || json_error invalidName "$remote"
  path="${path#/}"; path="${path%/}"
  [[ ${#path} -le 1024 && $path != *[[:cntrl:]]* && /$path/ != */../* ]] || json_error invalidPath "$path"
  case "$mode" in bisync|sync|copy) ;; *) json_error invalidSyncMode "$mode" ;; esac
  case "$schedule" in timer|manual) ;; *) json_error invalidSchedule "$schedule" ;; esac
  [[ $interval =~ ^[1-9][0-9]{0,3}(min|h|d)$ ]] || json_error invalidInterval "$interval"
  jq -e 'length <= 50 and all(.[]; length <= 200 and (explode | all(. >= 32 and . != 127)))' >/dev/null <<<"$excludes" ||
    json_error invalidExcludes
  # Every mode writes to the remote: hidden and read-only remotes are refused.
  in_csv "$remote" "$excluded_csv" && json_error remoteHidden "$remote"
  in_csv "$remote" "$readonly_csv" && json_error remoteReadOnly "$remote"
  [[ -d $local || ! -e $local ]] || json_error invalidLocal "$local"

  TASK=$(jq -cn --arg name "$name" --arg local "$local" --arg remote "$remote" --arg path "$path" \
    --arg mode "$mode" --arg schedule "$schedule" --arg interval "$interval" \
    --argjson paused "$paused" --argjson excludes "$excludes" \
    '{name: $name, local: $local, remote: $remote, path: $path, mode: $mode, schedule: $schedule,
      interval: $interval, excludes: $excludes, paused: ($schedule == "timer" and $paused)}')
}

# Checks the remote exists (needs the config unlocked).
require_remote_known() {
  require_rclone
  require_config
  load_password
  local listing
  listing=$(list_remotes) || json_error locked
  cut -f1 <<<"$listing" | grep -qxF -- "$1" || json_error unknownRemote "$1"
}

# Fails when a file exists that this plugin did not write.
owned_or_absent() {
  [[ ! -e $1 ]] || head -n 1 -- "$1" 2>/dev/null | grep -qxF -- "$UNIT_MARK"
}

# Writes the service template (always: the plugin folder may have moved).
write_service_unit() {
  local file="$UNIT_DIR/$UNIT_PREFIX@.service"
  owned_or_absent "$file" || json_error unitConflict "$file"
  mkdir -p -- "$UNIT_DIR" || json_error unitFailed "$UNIT_DIR"
  local want
  want=$(cat <<UNIT
$UNIT_MARK
[Unit]
Description=rclone-mounter sync task %i
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
Nice=10
IOSchedulingClass=idle
TimeoutStartSec=12h
ExecStart=/bin/bash "$SELF" sync-exec %i
UNIT
)
  if [[ $(cat -- "$file" 2>/dev/null) != "$want" ]]; then
    printf '%s\n' "$want" >"$file" || json_error unitFailed "$file"
    systemctl --user daemon-reload >/dev/null 2>&1
  fi
}

# Creates, updates or removes the timer of a task to match it.
apply_timer() {
  local task="$1" name schedule interval paused file
  name=$(jq -r .name <<<"$task")
  schedule=$(jq -r .schedule <<<"$task")
  interval=$(jq -r .interval <<<"$task")
  paused=$(jq -r .paused <<<"$task")
  file="$UNIT_DIR/$(timer_unit "$name")"
  owned_or_absent "$file" || json_error unitConflict "$file"
  if [[ $schedule != timer ]]; then
    remove_timer "$name"
    return
  fi
  local want
  want=$(cat <<UNIT
$UNIT_MARK
[Unit]
Description=rclone-mounter sync task $name, every $interval

[Timer]
OnActiveSec=2min
OnUnitInactiveSec=$interval
Unit=$(service_unit "$name")

[Install]
WantedBy=timers.target
UNIT
)
  if [[ $(cat -- "$file" 2>/dev/null) != "$want" ]]; then
    printf '%s\n' "$want" >"$file" || json_error unitFailed "$file"
    systemctl --user daemon-reload >/dev/null 2>&1
  fi
  if [[ $paused == true ]]; then
    systemctl --user disable --now "$(timer_unit "$name")" >/dev/null 2>&1
  else
    systemctl --user enable "$(timer_unit "$name")" >/dev/null 2>&1 &&
      systemctl --user restart "$(timer_unit "$name")" >/dev/null 2>&1 ||
      json_error unitFailed "$(timer_unit "$name")"
  fi
}

remove_timer() {
  local file="$UNIT_DIR/$(timer_unit "$1")"
  [[ -e $file ]] || return 0
  owned_or_absent "$file" || json_error unitConflict "$file"
  systemctl --user disable --now "$(timer_unit "$1")" >/dev/null 2>&1
  rm -f -- "$file"
  systemctl --user daemon-reload >/dev/null 2>&1
}

# The rclone command line of a task (in RCLONE_ARGS), for a run or a dry run.
# Flags: resync, force, dry.
build_args() {
  local task="$1" flags="$2" name local remote path mode dst stamp
  name=$(jq -r .name <<<"$task")
  local=$(jq -r .local <<<"$task")
  remote=$(jq -r .remote <<<"$task")
  path=$(jq -r .path <<<"$task")
  mode=$(jq -r .mode <<<"$task")
  dst="$remote:$path"
  RCLONE_ARGS=("$mode" "$local" "$dst")
  case "$mode" in
    bisync)
      RCLONE_ARGS+=(--resilient --recover --conflict-resolve none --conflict-loser num
                    --max-lock 2m --compare size,modtime)
      [[ $flags == *resync* ]] && RCLONE_ARGS+=(--resync)
      [[ $flags == *force* ]] && RCLONE_ARGS+=(--force) ;;
    sync)
      stamp=$(date +%Y-%m-%d_%H%M%S)
      RCLONE_ARGS+=(--backup-dir "$remote:${path:+$path/}$ARCHIVE/$stamp"
                    --exclude "/$ARCHIVE/**") ;;
  esac
  local pattern
  while IFS= read -r pattern; do
    [[ -n $pattern ]] && RCLONE_ARGS+=(--exclude "$pattern")
  done < <(jq -r '.excludes[]?' <<<"$task")
  RCLONE_ARGS+=(-v --color NEVER --use-json-log --stats 1h
                --ask-password=false --timeout 60s --contimeout 15s --retries 3 --low-level-retries 5)
  [[ $flags == *dry* ]] && RCLONE_ARGS+=(--dry-run)
  return 0
}

# Validates a task and does a dry run: what the first run would copy and delete.
#   sync-preview <readonly,csv> <excluded,csv> <task json>
cmd_sync_preview() {
  validate_task "$3" "$1" "$2"
  local task="$TASK" remote local mode
  remote=$(jq -r .remote <<<"$task")
  local=$(jq -r .local <<<"$task")
  mode=$(jq -r .mode <<<"$task")
  require_remote_known "$remote"
  local tmpdir=""
  if [[ ! -d $local ]]; then
    # A folder that does not exist yet is created on save; preview against an empty one.
    tmpdir=$(mktemp -d) || json_error previewFailed
    task=$(jq -c --arg l "$tmpdir" '.local = $l' <<<"$task")
  fi
  local flags=dry
  [[ $mode == bisync ]] && flags="dry resync"
  build_args "$task" "$flags"
  local workdir=""
  if [[ $mode == bisync ]]; then
    workdir=$(mktemp -d) || json_error previewFailed
    RCLONE_ARGS+=(--workdir "$workdir")
  fi
  local log rc
  log=$(timeout 300 rclone "${RCLONE_ARGS[@]}" </dev/null 2>&1); rc=$?
  [[ -n $tmpdir ]] && rmdir -- "$tmpdir" 2>/dev/null
  [[ -n $workdir ]] && rm -rf -- "$workdir"
  if ((rc != 0)); then
    json_error previewFailed "$(jq -r 'select(.level == "error" or .level == "critical") | .msg' <<<"$log" 2>/dev/null | tail -2)"
  fi
  jq -cs --argjson task "$TASK" '
    map(select(type == "object")) as $l
    | {ok: true, action: "preview", task: $task,
       copies: ([$l[] | select(.skipped == "copy" or .skipped == "update" or .skipped == "move")] | length),
       deletes: ([$l[] | select(.skipped == "delete" or .skipped == "remove directory")] | length),
       bytes: ([$l[] | select(.skipped == "copy" or .skipped == "update") | .size // 0] | add // 0)}' \
    <<<"$log" 2>/dev/null || json_error previewFailed
}

# Adds or replaces a task, then writes its units.
#   sync-save <readonly,csv> <excluded,csv> <task json> [previous name]
cmd_sync_save() {
  validate_task "$3" "$1" "$2"
  local task="$TASK" previous="${4:-}" name old
  name=$(jq -r .name <<<"$task")
  [[ -z $previous ]] || valid_sync_name "$previous" || json_error invalidSyncName "$previous"
  require_remote_known "$(jq -r .remote <<<"$task")"
  if [[ $previous != "$name" ]] && task_json "$name" >/dev/null; then json_error syncExists "$name"; fi
  old=""
  [[ -n $previous ]] && old=$(task_json "$previous")
  [[ -n $previous && -z $old ]] && json_error unknownSync "$previous"
  if [[ -n $previous ]] && systemctl --user is-active -q "$(service_unit "$previous")" 2>/dev/null; then
    json_error syncRunning "$previous"
  fi
  local local_path
  local_path=$(jq -r .local <<<"$task")
  mkdir -p -- "$local_path" 2>/dev/null || json_error invalidLocal "$local_path"
  [[ -w $local_path ]] || json_error invalidLocal "$local_path"

  write_service_unit
  if [[ -n $previous && $previous != "$name" ]]; then
    remove_timer "$previous"
    rm -f -- "$STATE_DIR/$previous".*
  fi
  syncs_json | jq -c --arg prev "$previous" --argjson task "$task" \
    '.syncs = ([.syncs[] | select(.name != $prev and .name != $task.name)] + [$task] | sort_by(.name | ascii_downcase))' |
    write_syncs || json_error saveFailed "$SYNCS_FILE"
  # A new bisync pair, or one whose ends changed, starts with a --resync.
  mkdir -p -m 700 -- "$STATE_DIR"
  if [[ $(jq -r .mode <<<"$task") == bisync ]] &&
     [[ -z $old || $(jq -c '[.local, .remote, .path, .mode]' <<<"$old") != "$(jq -c '[.local, .remote, .path, .mode]' <<<"$task")" ]]; then
    : >"$STATE_DIR/$name.resync"
  fi
  apply_timer "$task"
  jq -cn --argjson task "$task" '{ok: true, action: "save", task: $task}'
}

# Removes a task and its units. Files are never deleted.
cmd_sync_remove() {
  local name="$1"
  valid_sync_name "$name" || json_error invalidSyncName "$name"
  task_json "$name" >/dev/null || json_error unknownSync "$name"
  systemctl --user stop "$(service_unit "$name")" >/dev/null 2>&1
  remove_timer "$name"
  syncs_json | jq -c --arg n "$name" '.syncs |= map(select(.name != $n))' | write_syncs ||
    json_error saveFailed "$SYNCS_FILE"
  rm -f -- "$STATE_DIR/$name".*
  jq -cn --arg n "$name" '{ok: true, action: "remove", name: $n}'
}

# Starts a task now. Extra flags for this run: resync, force.
cmd_sync_run() {
  local name="$1" flag="${2:-}"
  valid_sync_name "$name" || json_error invalidSyncName "$name"
  task_json "$name" >/dev/null || json_error unknownSync "$name"
  case "$flag" in ""|resync|force) ;; *) json_error usage "$flag" ;; esac
  systemctl --user is-active -q "$(service_unit "$name")" 2>/dev/null &&
    { jq -cn --arg n "$name" '{ok: true, action: "run", name: $n, already: true}'; exit 0; }
  write_service_unit
  mkdir -p -m 700 -- "$STATE_DIR"
  : >"$STATE_DIR/$name.manual"
  [[ -n $flag ]] && : >"$STATE_DIR/$name.$flag"
  systemctl --user start --no-block "$(service_unit "$name")" >/dev/null 2>&1 ||
    json_error unitFailed "$(service_unit "$name")"
  jq -cn --arg n "$name" '{ok: true, action: "run", name: $n}'
}

cmd_sync_stop() {
  local name="$1"
  valid_sync_name "$name" || json_error invalidSyncName "$name"
  systemctl --user stop --no-block "$(service_unit "$name")" >/dev/null 2>&1
  jq -cn --arg n "$name" '{ok: true, action: "stop", name: $n}'
}

# Pauses or resumes the timer of a scheduled task.
cmd_sync_pause() {
  local name="$1" paused="$2" task
  valid_sync_name "$name" || json_error invalidSyncName "$name"
  task=$(task_json "$name") || json_error unknownSync "$name"
  [[ $(jq -r .schedule <<<"$task") == timer ]] || json_error notScheduled "$name"
  task=$(jq -c --argjson p "$paused" '.paused = $p' <<<"$task")
  syncs_json | jq -c --argjson t "$task" '.syncs |= map(if .name == $t.name then $t else . end)' | write_syncs ||
    json_error saveFailed "$SYNCS_FILE"
  write_service_unit
  apply_timer "$task"
  jq -cn --arg n "$name" --argjson p "$paused" '{ok: true, action: (if $p then "pause" else "resume" end), name: $n}'
}

# Records the state of a task: status, times, counts, error.
write_state() {
  local name="$1" json="$2" tmp
  mkdir -p -m 700 -- "$STATE_DIR"
  tmp=$(mktemp -- "$STATE_DIR/.$name.XXXXXX") || return
  printf '%s\n' "$json" >"$tmp" && mv -f -- "$tmp" "$STATE_DIR/$name.json"
}

# Runs a task (called by its systemd service).
cmd_sync_exec() {
  local name="$1" task
  valid_sync_name "$name" || { echo "invalid task name" >&2; exit 2; }
  task=$(task_json "$name") || { echo "no task $name" >&2; exit 2; }
  mkdir -p -m 700 -- "$STATE_DIR"
  exec 9>"$STATE_DIR/$name.lock"
  flock -n 9 || { echo "task $name already running" >&2; exit 0; }

  local started manual=false flags=""
  started=$(date +%s)
  [[ -e $STATE_DIR/$name.manual ]] && manual=true
  rm -f -- "$STATE_DIR/$name.manual"
  [[ -e $STATE_DIR/$name.resync ]] && flags+=" resync"
  [[ -e $STATE_DIR/$name.force ]] && flags+=" force"
  write_state "$name" "$(jq -cn --argjson s "$started" '{status: "running", started: $s}')"

  finish() { # finish <status> [error]
    local status="$1" error="${2:-}" stats="${3:-null}" conflicts="${4:-0}"
    write_state "$name" "$(jq -cn --arg st "$status" --arg e "${error:0:300}" --argjson s "$started" \
      --argjson f "$(date +%s)" --argjson stats "$stats" --argjson c "$conflicts" \
      '{status: $st, started: $s, finished: $f, error: $e, conflicts: $c,
        transfers: ($stats.transfers // 0), deletes: ($stats.deletes // 0), bytes: ($stats.bytes // 0),
        errors: ($stats.errors // 0)}')"
    case "$status" in
      ok) [[ $manual == true ]] && notify "$(msg syncDone "$name")" ;;
      conflicts) notify "$(msg syncConflicts "$name" "$conflicts")" ;;
      needsReview) notify "$(msg syncTooManyDeletes "$name")" ;;
      needsResync) notify "$(msg syncNeedsResync "$name")" ;;
      *) notify "$(msg syncFailed "$name")" ;;
    esac
    [[ $status == ok || $status == conflicts ]] && exit 0
    exit 1
  }

  have_rclone || finish failed rcloneMissing
  have_config || finish failed noConfig
  load_password
  rclone listremotes --ask-password=false </dev/null >/dev/null 2>&1 || finish locked locked
  local local_path
  local_path=$(jq -r .local <<<"$task")
  [[ -d $local_path ]] || finish failed "localMissing: $local_path"

  build_args "$task" "$flags"
  local sock
  sock=$(sync_sock "$name")
  if ((${#sock} < 100)) && mkdir -p -m 700 -- "${sock%/*}"; then
    rm -f -- "$sock"
    RCLONE_ARGS+=(--rc --rc-addr "unix://$sock" --rc-no-auth)
  fi
  local log="$STATE_DIR/$name.log"
  [[ -f $log ]] && mv -f -- "$log" "$log.1"
  rclone "${RCLONE_ARGS[@]}" </dev/null >"$log" 2>&1
  local rc=$?
  rm -f -- "$sock"

  local stats conflicts
  stats=$(jq -c 'select(type == "object" and .stats) | .stats' "$log" 2>/dev/null | tail -n 1)
  [[ -n $stats ]] || stats=null
  conflicts=$(jq -r 'select(type == "object") | .msg // ""' "$log" 2>/dev/null | grep -c 'New or changed in both paths')
  if ((rc == 0)); then
    rm -f -- "$STATE_DIR/$name.resync" "$STATE_DIR/$name.force"
    ((conflicts > 0)) && finish conflicts "" "$stats" "$conflicts"
    finish ok "" "$stats" 0
  fi
  local errmsg
  errmsg=$(jq -r 'select(type == "object" and (.level == "error" or .level == "critical")) | .msg' "$log" 2>/dev/null | tail -n 1)
  [[ -n $errmsg ]] || errmsg=$(tail -n 1 -- "$log")
  if grep -q 'too many deletes' -- "$log"; then
    finish needsReview "$errmsg" "$stats" "$conflicts"
  elif grep -qE 'Must run --resync|run --resync|cannot find prior Path' -- "$log"; then
    finish needsResync "$errmsg" "$stats" "$conflicts"
  fi
  finish failed "$errmsg" "$stats" "$conflicts"
}

# Lists tasks with their last result, next run and live progress. Light: no
# listremotes, no keyring, no network.
cmd_syncs() {
  local all timers rows=() task name state active progress sock core
  all=$(syncs_json)
  timers=$(systemctl --user list-timers --all --output=json "$UNIT_PREFIX-*.timer" 2>/dev/null)
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$timers" || timers='[]'
  while IFS= read -r task; do
    [[ -n $task ]] || continue
    name=$(jq -r .name <<<"$task")
    valid_sync_name "$name" || continue
    state=$(jq -ce 'select(type == "object")' "$STATE_DIR/$name.json" 2>/dev/null) || state=null
    active=false
    systemctl --user is-active -q "$(service_unit "$name")" 2>/dev/null && active=true
    progress=null
    sock=$(sync_sock "$name")
    if [[ $active == true && -S $sock ]]; then
      core=$(timeout 3 rclone rc --unix-socket "$sock" core/stats </dev/null 2>/dev/null)
      progress=$(jq -ce 'select(type == "object") | {bytes: (.bytes // 0), totalBytes: (.totalBytes // 0),
        transfers: (.transfers // 0), totalTransfers: (.totalTransfers // 0), speed: (.speed // 0),
        eta: (.eta // null), current: ([.transferring[]?.name] | first // "")}' <<<"$core" 2>/dev/null) || progress=null
    fi
    local pending=false
    [[ -e $STATE_DIR/$name.resync ]] && pending=true
    rows+=("$(jq -cn --argjson t "$task" --argjson s "$state" --argjson a "$active" --argjson p "$progress" \
      --argjson timers "$timers" --argjson resync "$pending" --arg unit "$(timer_unit "$name")" '
      ($timers | map(select(.unit == $unit)) | first) as $tm
      | $t + {active: $a, progress: $p, resyncPending: $resync,
              next: (if $tm and ($tm.next // 0) > 0 then ($tm.next / 1000000 | floor) else null end),
              state: (if $s == null then null
                      elif $s.status == "running" and ($a | not) then $s + {status: "interrupted"}
                      else $s end)}')")
  done < <(jq -c '.syncs[]' <<<"$all" 2>/dev/null)
  ((${#rows[@]})) || rows=("null")
  printf '%s\n' "${rows[@]}" | jq -cs '{ok: true, syncs: map(select(. != null))}'
}

# Folder picker for the task form.
cmd_pick_folder() {
  require_zenity
  local start="${1:-$HOME}" p
  expand_local "$start" && [[ -d $LOCAL_PATH ]] && start="$LOCAL_PATH" || start="$HOME"
  p=$(zenity --file-selection --directory --filename="$start/" --title="$(msg pickFolder)" 2>/dev/null) ||
    json_error cancelled
  expand_local "$p" || json_error invalidLocal "$p"
  jq -cn --arg p "$LOCAL_PATH" '{ok: true, action: "pick", path: $p}'
}

case "${1:-}" in
  syncs) cmd_syncs ;;
  pick-folder) shift; cmd_pick_folder "$@" ;;
  sync-preview) shift; cmd_sync_preview "$@" ;;
  sync-save) shift; cmd_sync_save "$@" ;;
  sync-remove) shift; cmd_sync_remove "$@" ;;
  sync-run) shift; cmd_sync_run "$@" ;;
  sync-stop) shift; cmd_sync_stop "$@" ;;
  sync-pause) shift; cmd_sync_pause "$1" true ;;
  sync-resume) shift; cmd_sync_pause "$1" false ;;
  sync-exec) shift; cmd_sync_exec "$@" ;;
  status) shift; cmd_status "$@" ;;
  mount) shift; cmd_mount "$@" ;;
  unmount) shift; cmd_unmount "$@" ;;
  activity) shift; cmd_activity "$@" ;;
  unlock) cmd_unlock ;;
  forget) cmd_forget ;;
  *) json_error usage "$1" ;;
esac
