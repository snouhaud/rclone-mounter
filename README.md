# rclone mounter

An [Omarchy](https://omarchy.org) bar widget that lists your
[rclone](https://rclone.org) remotes and mounts or unmounts them in one click.

![rclone mounter panel](preview.png)

- One switch per remote; mounts go to `~/mnt/<remote>` (configurable).
- Three VFS cache modes, picked in the panel before mounting:
  - **Full**: `--vfs-cache-mode full` (5 GB / 24 h cache). Files are fully
    downloaded before reading, writes are safe.
  - **Streaming**: `--vfs-cache-mode writes` with chunked reads. Best for media.
  - **Read-only**: `--read-only`. The remote cannot be modified.
- Remotes can be hidden, or forced read-only (useful for a backup repository).
- Shows the free space of each mounted remote (when the backend reports a quota).
- Shows upload progress (files, bytes, speed, time left) while the VFS cache
  sends your writes to the remote; the bar icon turns into an upload cloud.
- Sync tasks between a local folder and a folder of a remote: two-way
  (`rclone bisync`), mirror or copy, run on a schedule or only on demand.
  See [Sync tasks](#sync-tasks).
- Encrypted rclone configs are unlocked with a password kept in the keyring.
- Checks its prerequisites and shows an alert with a fix-it button when
  something is missing: rclone, FUSE 3, an rclone config or a remote, and
  (for encrypted configs) `secret-tool` and `zenity`.

  ![Prerequisite alerts](alerts.png)

- Follows the Omarchy theme. English by default, French when the Omarchy
  language is French, or (with no Omarchy language set) when the system
  locale is (`LC_ALL`, `LC_MESSAGES`, then `LANG`). See [Language](#language).

## Install

```bash
omarchy plugin add https://github.com/snouhaud/rclone-mounter.git --enable
```

Omarchy asks where to put the widget in the bar (default: right).
Move it later with `omarchy bar move io.github.snouhaud.rclone-mounter --section <section>`.

### Requirements

| Package    | Why                                                      |
|------------|----------------------------------------------------------|
| `rclone`   | lists and mounts remotes                                 |
| `fuse3`    | `fusermount3` and `/dev/fuse`, needed to mount           |
| `jq`       | used by the helper script (shipped with Omarchy)         |
| `libsecret`, `zenity` | only for an encrypted rclone config           |
| `libnotify` | optional, desktop notifications on mount/unmount        |

Create remotes with `rclone config` if you have none yet.

## Uninstall

1. Unmount your remotes first (switch them off in the panel). Mounts are
   independent `rclone mount --daemon` processes and stay mounted after the
   plugin is removed; to unmount one by hand: `fusermount3 -uz ~/mnt/<remote>`.
2. Remove your sync tasks in the panel (trash button, twice). Their systemd
   timers would otherwise keep calling a script that no longer exists. By hand:

   ```bash
   systemctl --user disable --now 'rclone-mounter-sync-*.timer'
   rm -f ~/.config/systemd/user/rclone-mounter-sync*
   systemctl --user daemon-reload
   rm -rf ~/.config/rclone-mounter ~/.local/state/rclone-mounter
   ```

3. Remove the plugin. This disables it, takes it out of the bar and deletes
   its folder:

   ```bash
   omarchy plugin remove io.github.snouhaud.rclone-mounter
   ```

4. Optional cleanup. The plugin never edits your rclone configuration. It
   leaves behind only the mode files `~/mnt/.<remote>.mode`, empty mount
   folders, and the keyring password if you stored one:

   ```bash
   rm -f ~/mnt/.*.mode
   secret-tool clear service rclone key config   # only if nothing else uses it
   ```

## Use

- **Bar icon**: dim cloud when nothing is mounted; cloud with a check mark and
  the number of mounts otherwise; accent-colored upload cloud while writes are
  being sent to a remote; sync symbol while a sync task runs; red `!` when a
  prerequisite is missing or a sync task needs a look.
  Left click opens the panel, right click refreshes.
- **Panel keys**: `↑`/`↓` move, `←`/`→` change mode, `Enter` mount/unmount,
  `m` cycle mode, `o` open the mounted folder, `r` refresh, `u` unlock,
  `f` forget the keyring password, `c` run `rclone config`.

### Encrypted rclone config

The password is read from the Secret Service keyring (GNOME Keyring, KeePassXC…)
under the attributes `service rclone key config`. If it is not there, the panel
shows an **Unlock** row that asks for it with zenity, checks it, and stores it.
To store it yourself:

```bash
secret-tool store --label="rclone config" service rclone key config
```

To remove it, use **Forget the keyring password** at the bottom of the panel
(click twice to confirm, or press `f` twice). Mounts already running keep
working; the next unlock asks for the password again. If the stored password
stops working (for example after `rclone config` changed it), the panel shows
an alert and lets you enter it again or forget it. From a terminal:

```bash
secret-tool clear service rclone key config
```

## Sync tasks

The **Sync tasks** section of the panel keeps local folders in step with
folders of your remotes. Press **+** (or `n`) to add one:

- **Name**: letters, digits, `.`, `_`, `-`.
- **Local folder** (📁 opens a folder picker) and **remote and folder**
  (empty folder: the remote's root). Remotes forced read-only or hidden in the
  settings are not offered.
- **Mode**:
  - **Two-way** (`rclone bisync --resilient --recover`): changes on either
    side reach the other. A file changed on both sides is kept twice
    (`name.conflict1`, `name.conflict2`). The first run merges both sides
    (`--resync`) and deletes nothing. A run that would delete more than half
    of the files stops and waits for you (`--max-delete`, 50 %).
  - **Mirror** (`rclone sync`): the remote folder becomes an exact copy of the
    local one. Files it replaces or removes are moved to
    `.rclone-mounter-archive/<date>/` in that remote folder, never lost.
  - **Copy** (`rclone copy`): new and changed local files are sent; nothing is
    ever deleted.
- **When**: **Scheduled**, every `15min`, `2h`, `1d`…, or **On demand**: it
  runs only when you start it.
- **Never sync**: rclone filter patterns, comma-separated (`*.tmp, .git/**`).

**Check** does a dry run and says how many files the run would copy or delete;
**Save** is enabled once the check passed on the current values. A new task
runs right away.

Each task row shows its folders, the last result, the next run, and a progress
bar while it runs. Its buttons run or stop it, pause or resume its schedule,
edit it, and remove it (click twice; your files are kept). When a run stops on a
safety check, the row turns red and offers to run anyway (`--force`) or to
resync, and to open the run's log. The bar icon becomes a sync symbol while a
task runs, and shows `!` when one needs a look. Notifications report failures,
conflicts and the end of runs you started yourself.

Panel keys on a task: `Enter` or `s` run/stop, `p` pause/resume, `e` edit,
`x` remove (twice), `o` open the local folder.

How they run: each task is the systemd user service
`rclone-mounter-sync@<name>.service`, so it keeps going when the panel is
closed, at most one run at a time. A scheduled task also has a timer,
`rclone-mounter-sync-<name>.timer` (`OnUnitInactiveSec=<interval>`), which
starts it 2 minutes after login and then once the interval has passed since
the last run. An on-demand task has no timer: start it from the panel, from a
terminal or from a key binding with

```bash
~/.config/omarchy/plugins/io.github.snouhaud.rclone-mounter/rclone-mounts.sh sync-run <name>
```

An encrypted rclone config is unlocked with the keyring password, as for
mounts; while it is missing, runs stop with "rclone config locked".

| What | Where |
|------|-------|
| Tasks | `~/.config/rclone-mounter/syncs.json` |
| Units (marked as written by this plugin; a unit it did not write is never replaced) | `~/.config/systemd/user/rclone-mounter-sync@.service`, `rclone-mounter-sync-<name>.timer` |
| Last result, log of the last two runs | `~/.local/state/rclone-mounter/syncs/<name>.json`, `<name>.log` |
| Progress (rclone remote control) | `$XDG_RUNTIME_DIR/rclone-mounter/syncs/<name>.sock` |

The `showSyncs` setting hides the section; tasks keep running.

## Language

The panel, notifications and password dialog pick their language
in this order:

1. the language chosen in Omarchy (Setup > Language, stored in
   `~/.config/omarchy/language`);
2. otherwise the system locale: `LC_ALL`, then `LC_MESSAGES`, then `LANG`;
3. English.

A language without a catalog in `i18n/` shows English, string by string.
To add one, copy `i18n/en.json` to `i18n/<code>.json` (for example `de.json`)
and translate the values; plural entries take the CLDR categories `one`/`other`.

## Settings

Change them in the Omarchy settings panel, or with
`omarchy bar set io.github.snouhaud.rclone-mounter <key> <value>`:

| Key                  | Default | Meaning                                         |
|----------------------|---------|-------------------------------------------------|
| `mountBase`          | `~/mnt` | folder that holds the mount points              |
| `defaultMode`        | `full`  | `full`, `writes` or `read-only`                 |
| `excludedRemotes`    | empty   | comma-separated remotes to hide                 |
| `readOnlyRemotes`    | empty   | comma-separated remotes always mounted read-only|
| `openAfterMount`     | `true`  | open the folder after mounting                  |
| `showCount`          | `true`  | show the number of mounts next to the icon      |
| `refreshIntervalSec` | `30`    | how often the state is refreshed                |
| `showSyncs`          | `true`  | show the sync tasks section                     |

The mode used for each mount is remembered in `<mountBase>/.<remote>.mode`.

## IPC

```bash
omarchy-shell io.github.snouhaud.rclone-mounter status          # one line per remote (+ free space, uploads)
omarchy-shell io.github.snouhaud.rclone-mounter mount gdrive writes
omarchy-shell io.github.snouhaud.rclone-mounter unmount gdrive
omarchy-shell io.github.snouhaud.rclone-mounter forget          # delete the keyring password
omarchy-shell io.github.snouhaud.rclone-mounter syncs           # one line per sync task
omarchy-shell io.github.snouhaud.rclone-mounter syncRun notes   # start a task (syncStop to stop it)
omarchy-shell io.github.snouhaud.rclone-mounter refresh | toggle | open | close
```

## How it works and safety

`Panel.qml` (UI) and `Service.qml` (state) call `rclone-mounts.sh`, which prints
one JSON line per command. Arguments are passed as argv, never through a shell
string. Remote names, modes and the mount folder are validated before use, and
all text is rendered as plain text. The plugin makes no network request of its
own; only rclone talks to your remotes. The only commands it launches in a
terminal are fixed ones (`omarchy pkg add <package>`, `rclone config`).

Free space comes from `df` on the mount point, so it costs no extra request:
rclone answers it from the backend's quota. Backends without one (S3, for
example) show nothing.

Upload progress is read from rclone's remote control. Each mount serves it on
its own unix socket, `$XDG_RUNTIME_DIR/rclone-mounter/<remote>.<token>.sock`, in
a folder only you can open (mode 0700); the panel queries `vfs/stats` and
`core/stats` there, every 2 s while something uploads or the panel is open.
When no socket answers (a mount made by an earlier version, for example), the
panel still shows the number of files and bytes left to upload, read from the
VFS cache metadata (`~/.cache/rclone/vfsMeta/<remote>`), without speed or
progress bar.

Run the tests (no network, no real mount; rclone is faked, except for the sync
tasks, which run the real rclone between two temporary folders, with a fake
`systemctl`):

```bash
tests/run.sh
```

## License

MIT, see [LICENSE](LICENSE).
