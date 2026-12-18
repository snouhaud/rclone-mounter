import QtQuick
import Quickshell
import Quickshell.Io

// Talks to rclone-mounts.sh. Every call passes argv directly (no shell string)
// and every reply is one JSON line, validated and bounded before use.
Item {
  id: root

  property var settings: ({})

  property bool loaded: false
  property bool locked: false
  property string base: ""
  property var remotes: []
  // Prerequisite problems from the last status: rcloneMissing, fuseMissing,
  // noConfig, noRemotes, and (only while locked) secretToolMissing, zenityMissing.
  property var issues: []
  property string configPath: ""
  // A config password is stored in the Secret Service keyring.
  property bool keyringStored: false
  property string lastError: ""
  property string lastErrorDetail: ""
  // Remote currently being mounted/unmounted ("" when idle), or "*unlock*".
  property string busyRemote: ""
  // Upload progress per mounted remote, from the mount's rc socket:
  // name -> {inProgress, queued, errored, bytes, size, speed, pending, fromCache}.
  // Without a reachable socket the helper falls back to the VFS cache metadata.
  property var activity: ({})
  // Set by the panel while it is open, to poll activity quickly.
  property bool watching: false

  // Sync tasks (see rclone-mounts.sh, "Sync tasks"), each with its last
  // result (state), next run (epoch seconds) and live progress.
  property var syncs: []
  property bool syncsLoaded: false
  // Task currently being saved, run, paused or removed ("" when idle), or
  // "*preview*" / "*pick*".
  property string busySync: ""
  // Last dry run of the task form: {task, copies, deletes, bytes}, or null.
  property var preview: null

  readonly property bool busy: actionProcess.running
  readonly property bool syncBusy: syncProcess.running
  readonly property bool showSyncs: setting("showSyncs", true) === true
  readonly property var syncModes: ["bisync", "sync", "copy"]
  readonly property int runningSyncs: {
    var n = 0
    for (var i = 0; i < syncs.length; i++) if (syncs[i].active) n++
    return n
  }
  // Tasks whose last run needs a look: failed, stopped by a safety check, locked.
  readonly property int troubledSyncs: {
    var n = 0
    for (var i = 0; i < syncs.length; i++) if (!syncs[i].active && syncNeedsAttention(syncs[i])) n++
    return n
  }
  readonly property bool refreshing: statusProcess.running
  readonly property bool rcloneMissing: issues.indexOf("rcloneMissing") !== -1
  readonly property bool fuseMissing: issues.indexOf("fuseMissing") !== -1
  readonly property bool noConfig: issues.indexOf("noConfig") !== -1
  // Problems that prevent listing remotes at all.
  readonly property bool blocked: rcloneMissing || noConfig
  readonly property bool canMount: !blocked && !fuseMissing && !locked
  readonly property var knownIssues: ["rcloneMissing", "fuseMissing", "noConfig", "noRemotes", "secretToolMissing", "zenityMissing", "badPassword"]
  readonly property int uploadCount: {
    var n = 0
    for (var k in activity) n += activity[k].inProgress + activity[k].queued
    return n
  }
  readonly property bool uploading: uploadCount > 0
  readonly property int mountedCount: {
    var n = 0
    for (var i = 0; i < remotes.length; i++) if (remotes[i].mounted) n++
    return n
  }

  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("rclone-mounts.sh")).replace(/^file:\/\//, ""))
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 30, 5, 3600)
  readonly property string mountBase: String(setting("mountBase", "~/mnt")).substring(0, 512)
  readonly property string excludedRemotes: String(setting("excludedRemotes", "")).substring(0, 1024)
  readonly property string readOnlyRemotes: String(setting("readOnlyRemotes", "")).substring(0, 1024)
  readonly property bool openAfterMount: setting("openAfterMount", true) === true
  readonly property string defaultMode: validMode(setting("defaultMode", "full")) ? String(setting("defaultMode", "full")) : "full"

  signal actionFinished(bool ok, string action, string name)
  signal syncActionFinished(bool ok, string action, string name, var reply)

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(min, Math.min(max, n))
  }

  function validMode(mode) {
    return mode === "full" || mode === "writes" || mode === "read-only"
  }

  function validName(name) {
    return /^[A-Za-z0-9_][A-Za-z0-9_.@+-]{0,63}$/.test(String(name || ""))
  }

  function parse(raw) {
    try {
      var text = String(raw || "").trim()
      if (text.length === 0 || text.length > 200000) return null
      var obj = JSON.parse(text.split("\n").pop())
      return obj && typeof obj === "object" ? obj : null
    } catch (e) {
      return null
    }
  }

  function setError(code, detail) {
    lastError = String(code || "")
    lastErrorDetail = String(detail || "").replace(/\s+/g, " ").trim().substring(0, 200)
  }

  function clearError() {
    lastError = ""
    lastErrorDetail = ""
  }

  function refresh() {
    if (statusProcess.running) return
    statusProcess.command = ["bash", helperPath, "status", mountBase, excludedRemotes, readOnlyRemotes]
    statusProcess.running = true
  }

  function applyStatus(raw) {
    var obj = parse(raw)
    if (!obj) { setError("parseFailed", ""); return }
    if (obj.ok !== true) { setError(obj.error, obj.detail); loaded = true; return }
    locked = obj.locked === true
    base = String(obj.base || "").substring(0, 512)
    configPath = String(obj.configPath || "").substring(0, 512)
    keyringStored = obj.keyringStored === true
    var found = []
    var raw = Array.isArray(obj.issues) ? obj.issues.slice(0, 8) : []
    for (var k = 0; k < raw.length; k++) {
      var code = String(raw[k])
      if (knownIssues.indexOf(code) !== -1 && found.indexOf(code) === -1) found.push(code)
    }
    issues = found
    var list = Array.isArray(obj.remotes) ? obj.remotes.slice(0, 100) : []
    var clean = []
    for (var i = 0; i < list.length; i++) {
      var r = list[i]
      if (!r || !validName(r.name)) continue
      var mode = String(r.mode || "")
      clean.push({
        name: String(r.name),
        type: String(r.type || "").substring(0, 32),
        path: String(r.path || "").substring(0, 600),
        mounted: r.mounted === true,
        mode: validMode(mode) ? mode : "",
        forcedReadOnly: r.forcedReadOnly === true,
        space: cleanSpace(r.space)
      })
    }
    remotes = clean
    loaded = true
    if (mountedCount > 0) refreshActivity()
    else activity = ({})
    // Prerequisite errors are shown as alerts from `issues`; drop stale ones.
    if (["parseFailed", "badPassword", "rcloneMissing", "fuseMissing", "noConfig", "statusFailed"].indexOf(lastError) !== -1) clearError()
  }

  function count(value) {
    var n = Number(value)
    return isFinite(n) && n >= 0 ? n : 0
  }

  // {total, free} in bytes, or null when the remote does not report its quota.
  function cleanSpace(space) {
    if (!space || typeof space !== "object") return null
    var total = count(space.total), free = count(space.free)
    return total > 0 ? { total: total, free: Math.min(free, total) } : null
  }

  function refreshActivity() {
    if (activityProcess.running || statusProcess.running) return
    activityProcess.command = ["bash", helperPath, "activity", mountBase]
    activityProcess.running = true
  }

  function applyActivity(raw) {
    var obj = parse(raw)
    if (!obj || obj.ok !== true || !obj.remotes || typeof obj.remotes !== "object") return
    var clean = {}
    var names = Object.keys(obj.remotes).slice(0, 100)
    for (var i = 0; i < names.length; i++) {
      var a = obj.remotes[names[i]]
      if (!validName(names[i]) || !a || typeof a !== "object") continue
      var size = count(a.size)
      clean[names[i]] = {
        inProgress: Math.floor(count(a.inProgress)),
        queued: Math.floor(count(a.queued)),
        errored: Math.floor(count(a.errored)),
        bytes: Math.min(count(a.bytes), size),
        size: size,
        speed: count(a.speed),
        // Read from the VFS cache when the rc socket is unreachable: bytes left
        // to send, no progress or speed.
        pending: count(a.pending),
        fromCache: a.fromCache === true
      }
    }
    activity = clean
  }

  // Upload state of a remote, or null when idle or unknown.
  function uploadOf(name) {
    var a = activity[name]
    return a && (a.inProgress + a.queued) > 0 ? a : null
  }

  // Fixed commands only: nothing from rclone output is ever interpolated here.
  function runInTerminal(command) {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", command])
  }

  function installRclone() { runInTerminal("omarchy pkg add rclone") }
  function installFuse() { runInTerminal("omarchy pkg add fuse3") }
  function configureRclone() { runInTerminal("rclone config") }
  function installSecretTool() { runInTerminal("omarchy pkg add libsecret") }
  function installZenity() { runInTerminal("omarchy pkg add zenity") }

  function runAction(command, name) {
    if (actionProcess.running) return
    clearError()
    busyRemote = name
    actionProcess.actionName = command[2]
    actionProcess.command = command
    actionProcess.running = true
  }

  function mount(name, mode) {
    if (!validName(name)) return
    if (!validMode(mode)) mode = defaultMode
    runAction(["bash", helperPath, "mount", mountBase, name, mode, readOnlyRemotes, openAfterMount ? "1" : "0"], name)
  }

  function unmount(name) {
    if (!validName(name)) return
    runAction(["bash", helperPath, "unmount", mountBase, name], name)
  }

  function toggle(remote, mode) {
    if (!remote || busy) return
    if (fuseMissing) { setError("fuseMissing", ""); return }
    if (remote.mounted) unmount(remote.name)
    else mount(remote.name, mode)
  }

  function unlock() {
    runAction(["bash", helperPath, "unlock"], "*unlock*")
  }

  // Delete the stored config password from the keyring.
  function forgetPassword() {
    runAction(["bash", helperPath, "forget"], "*forget*")
  }

  // --- Sync tasks ------------------------------------------------------------

  function validSyncName(name) {
    return /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,47}$/.test(String(name || ""))
  }

  function syncNeedsAttention(t) {
    var st = t && t.state ? t.state.status : ""
    return ["failed", "needsReview", "needsResync", "locked", "interrupted"].indexOf(st) !== -1
  }

  function refreshSyncs() {
    if (syncsProcess.running || !showSyncs) return
    syncsProcess.command = ["bash", helperPath, "syncs"]
    syncsProcess.running = true
  }

  function epoch(value) {
    var n = Number(value)
    return isFinite(n) && n > 0 && n < 1e11 ? Math.floor(n) : 0
  }

  function cleanSyncState(s) {
    if (!s || typeof s !== "object") return null
    var statuses = ["running", "ok", "conflicts", "failed", "needsReview", "needsResync", "locked", "interrupted"]
    var status = String(s.status || "")
    if (statuses.indexOf(status) === -1) return null
    return {
      status: status,
      started: epoch(s.started),
      finished: epoch(s.finished),
      error: String(s.error || "").replace(/\s+/g, " ").trim().substring(0, 200),
      conflicts: Math.floor(count(s.conflicts)),
      transfers: Math.floor(count(s.transfers)),
      deletes: Math.floor(count(s.deletes)),
      bytes: count(s.bytes)
    }
  }

  function cleanProgress(p) {
    if (!p || typeof p !== "object") return null
    var total = count(p.totalBytes)
    return {
      bytes: total > 0 ? Math.min(count(p.bytes), total) : count(p.bytes),
      totalBytes: total,
      transfers: Math.floor(count(p.transfers)),
      totalTransfers: Math.floor(count(p.totalTransfers)),
      speed: count(p.speed),
      eta: p.eta === null || p.eta === undefined ? -1 : count(p.eta),
      current: String(p.current || "").substring(0, 200)
    }
  }

  function applySyncs(raw) {
    var obj = parse(raw)
    if (!obj || obj.ok !== true || !Array.isArray(obj.syncs)) return
    var list = obj.syncs.slice(0, 100)
    var clean = []
    for (var i = 0; i < list.length; i++) {
      var t = list[i]
      if (!t || !validSyncName(t.name) || !validName(t.remote)) continue
      var mode = String(t.mode || "")
      if (syncModes.indexOf(mode) === -1) continue
      var excludes = Array.isArray(t.excludes) ? t.excludes.slice(0, 50).map(function(e) { return String(e).substring(0, 200) }) : []
      clean.push({
        name: String(t.name),
        local: String(t.local || "").substring(0, 1024),
        remote: String(t.remote),
        path: String(t.path || "").substring(0, 1024),
        mode: mode,
        schedule: t.schedule === "manual" ? "manual" : "timer",
        interval: /^[1-9][0-9]{0,3}(min|h|d)$/.test(String(t.interval || "")) ? String(t.interval) : "15min",
        excludes: excludes,
        paused: t.paused === true,
        active: t.active === true,
        resyncPending: t.resyncPending === true,
        next: epoch(t.next),
        state: cleanSyncState(t.state),
        progress: t.active === true ? cleanProgress(t.progress) : null
      })
    }
    syncs = clean
    syncsLoaded = true
  }

  function syncByName(name) {
    for (var i = 0; i < syncs.length; i++) if (syncs[i].name === name) return syncs[i]
    return null
  }

  function runSyncAction(args, name) {
    if (syncProcess.running) return
    clearError()
    busySync = name
    syncProcess.actionName = args[0]
    syncProcess.command = ["bash", helperPath].concat(args)
    syncProcess.running = true
  }

  // task: {name, local, remote, path, mode, schedule, interval, excludes, paused}
  function previewSync(task) {
    preview = null
    runSyncAction(["sync-preview", readOnlyRemotes, excludedRemotes, JSON.stringify(task)], "*preview*")
  }

  function saveSync(task, previous) {
    runSyncAction(["sync-save", readOnlyRemotes, excludedRemotes, JSON.stringify(task), previous || ""], task.name)
  }

  function runSync(name, flag) {
    if (!validSyncName(name)) return
    var args = ["sync-run", name]
    if (flag === "resync" || flag === "force") args.push(flag)
    runSyncAction(args, name)
  }

  function stopSync(name) { if (validSyncName(name)) runSyncAction(["sync-stop", name], name) }
  function setSyncPaused(name, paused) { if (validSyncName(name)) runSyncAction([paused ? "sync-pause" : "sync-resume", name], name) }
  function removeSync(name) { if (validSyncName(name)) runSyncAction(["sync-remove", name], name) }
  function pickFolder(start) { runSyncAction(["pick-folder", String(start || "").substring(0, 1024)], "*pick*") }

  function openSyncFolder(t) {
    if (!t || !t.local) return
    Quickshell.execDetached(["xdg-open", t.local])
  }

  function openSyncLog(t) {
    if (!t || !validSyncName(t.name)) return
    var stateHome = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    Quickshell.execDetached(["xdg-open", stateHome + "/rclone-mounter/syncs/" + t.name + ".log"])
  }

  function openFolder(remote) {
    if (!remote || !remote.mounted || !remote.path) return
    Quickshell.execDetached(["xdg-open", remote.path])
  }

  onSettingsChanged: { Qt.callLater(refresh); Qt.callLater(refreshSyncs) }
  onWatchingChanged: if (watching) refreshSyncs()

  Timer {
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // Fast poll while something uploads or the panel is open.
  Timer {
    interval: 2000
    repeat: true
    running: root.mountedCount > 0 && (root.uploading || root.watching)
    onTriggered: root.refreshActivity()
  }

  Timer {
    interval: root.runningSyncs > 0 || root.watching ? 2000 : root.refreshIntervalSec * 1000
    repeat: true
    running: root.showSyncs
    triggeredOnStart: true
    onTriggered: root.refreshSyncs()
  }

  Process {
    id: syncsProcess
    running: false
    command: []
    stdout: StdioCollector { id: syncsOut; waitForEnd: true }
    onExited: function(exitCode) { if (exitCode === 0) root.applySyncs(syncsOut.text) }
  }

  Process {
    id: syncProcess
    property string actionName: ""
    running: false
    command: []
    stdout: StdioCollector { id: syncOut; waitForEnd: true }
    onExited: function(exitCode) {
      var obj = root.parse(syncOut.text)
      var name = root.busySync
      var ok = obj !== null && obj.ok === true
      if (!ok && !(obj && obj.error === "cancelled")) root.setError(obj ? obj.error : "commandFailed", obj ? obj.detail : "")
      if (ok && syncProcess.actionName === "sync-preview")
        root.preview = { task: obj.task, copies: Math.floor(root.count(obj.copies)),
                         deletes: Math.floor(root.count(obj.deletes)), bytes: root.count(obj.bytes) }
      root.busySync = ""
      root.syncActionFinished(ok, syncProcess.actionName, name, ok ? obj : null)
      root.refreshSyncs()
    }
  }

  Process {
    id: activityProcess
    running: false
    command: []
    stdout: StdioCollector { id: activityOut; waitForEnd: true }
    onExited: function(exitCode) { if (exitCode === 0) root.applyActivity(activityOut.text) }
  }

  Process {
    id: statusProcess
    running: false
    command: []
    stdout: StdioCollector { id: statusOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyStatus(statusOut.text)
      else root.setError("statusFailed", "")
    }
  }

  Process {
    id: actionProcess
    property string actionName: ""
    running: false
    command: []
    stdout: StdioCollector { id: actionOut; waitForEnd: true }
    onExited: function(exitCode) {
      var obj = root.parse(actionOut.text)
      var name = root.busyRemote
      var ok = obj !== null && obj.ok === true
      if (!ok) root.setError(obj ? obj.error : "commandFailed", obj ? obj.detail : "")
      root.busyRemote = ""
      root.actionFinished(ok, actionProcess.actionName, name)
      root.refresh()
    }
  }
}
