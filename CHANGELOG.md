# Changelog

## 2.2.1 — 2026-12-24

- Unmounting a remote no longer closes the desktop session: rclone inherited the `NOTIFY_SOCKET` of the Hyprland service and announced its own stop there, which systemd took for Hyprland stopping. Remotes mounted with an earlier version keep the problem until they are mounted again.

## 2.2.0 — 2026-12-18

- Sync tasks: keep a local folder in step with a folder of a remote, two-way (`rclone bisync`), mirror (`rclone sync`, replaced files kept in `.rclone-mounter-archive`) or copy, on a schedule or only on demand.
- Each task runs as a systemd user service (`rclone-mounter-sync@<name>`), with a timer when scheduled; an encrypted config is unlocked with the keyring password.
- A dry run checks a task before it is saved; a new two-way task starts with a resync that deletes nothing.
- The panel shows each task's last result, next run and progress, with run/stop, pause, edit and remove; conflicts are kept as two copies, a run that would delete too many files stops and offers to run anyway or resync.
- The bar icon shows a sync symbol while a task runs and `!` when one needs a look; new IPC calls `syncs`, `syncRun`, `syncStop`; new setting `showSyncs`.
- The panel is now up to 760 px tall.

## 2.1.1 — 2026-11-15

- Upload progress survives a missing socket: each mount gets its own remote-control socket, stale sockets of a remote are dropped when mounting, and when none answers the panel falls back to the VFS cache and shows the files and bytes still to upload.

## 2.1.0 — 2026-11-15

- Mounted remotes show their free space (unknown for backends without a quota).
- Upload progress: files being sent, bytes, speed and time left with a progress bar, read from rclone's remote control; the bar icon turns into an upload cloud while writes are sent.

## 2.0.0 — 2026-11-01

- New plugin ID `io.github.snouhaud.rclone-mounter`, as the marketplace recommends; the IPC target changes accordingly.
- `install.sh` removed (`omarchy plugin add` places the widget); uninstall instructions added.

## 1.2.0 — 2026-11-01

- Forget the keyring password (second click within 4 seconds); a stored password that no longer unlocks the config is reported so it can be re-entered or forgotten.

## 1.1.0 — 2026-11-01

- English by default, French when the Omarchy language or the system locale is French; the helper's notifications and password dialog follow the same rule.

## 1.0.0 — 2026-11-01

First version: lists rclone remotes and mounts or unmounts them under `~/mnt` with full, writes or read-only VFS modes. Checks for rclone, FUSE 3, an rclone config and the keyring tools, with install and configure actions. Regression tests with a fake rclone.
