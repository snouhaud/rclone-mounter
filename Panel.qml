import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "io.github.snouhaud.rclone-mounter"
  ipcTarget: "io.github.snouhaud.rclone-mounter"
  manageIpc: false

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null
  readonly property Item remoteColumn: panel.loadedContent ? panel.loadedContent.remoteColumn : null
  readonly property Item syncColumn: panel.loadedContent ? panel.loadedContent.syncColumn : null

  property bool cursorActive: false
  property int cursorPos: 0
  // Mode used for the next mount; starts at the configured default.
  property string mode: rclone.defaultMode
  // Two-step confirmation for forgetting the keyring password.
  property bool forgetArmed: false
  readonly property bool showForget: rclone.keyringStored && !rclone.blocked

  // Sync tasks: the section, its form, and two-step removal.
  readonly property bool showSyncSection: showMain && rclone.showSyncs
  property bool editing: false
  property string editPrevious: ""        // name of the task being edited, "" for a new one
  property string fName: ""
  property string fLocal: ""
  property string fRemote: ""
  property string fPath: ""
  property string fMode: "bisync"
  property string fSchedule: "timer"
  property string fInterval: "15min"
  property string fExcludes: ""
  property bool fPaused: false
  // The form values the last dry run was made with; saving needs a fresh one.
  property string previewKey: ""
  property string removeArmed: ""
  readonly property var schedules: ["timer", "manual"]
  readonly property var syncRemotes: rclone.remotes.filter(function(r) { return !r.forcedReadOnly })
  readonly property var formTask: ({
    name: fName.trim(), local: fLocal.trim(), remote: fRemote, path: fPath.trim(),
    mode: fMode, schedule: fSchedule, interval: fInterval.trim(), paused: fPaused,
    excludes: fExcludes.split(",").map(function(e) { return e.trim() }).filter(function(e) { return e !== "" })
  })
  readonly property bool previewFresh: rclone.preview !== null && previewKey === JSON.stringify(formTask)

  readonly property var modes: ["full", "writes", "read-only"]
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool showCount: setting("showCount", true) === true
  readonly property bool showMain: rclone.loaded && !rclone.blocked && !rclone.locked
  readonly property bool hasAlert: rclone.blocked || rclone.fuseMissing || rclone.troubledSyncs > 0

  // Nerd Font (Material Design) glyphs.
  readonly property string glyphCloud: String.fromCodePoint(0xF0163)      // cloud-outline
  readonly property string glyphCloudOn: String.fromCodePoint(0xF0160)    // cloud-check
  readonly property string glyphFolder: String.fromCodePoint(0xF0770)     // folder-open
  readonly property string glyphLock: String.fromCodePoint(0xF033E)       // lock
  readonly property string glyphRefresh: String.fromCodePoint(0xF0450)    // refresh
  readonly property string glyphAlert: String.fromCodePoint(0xF002A)      // alert-outline
  readonly property string glyphDownload: String.fromCodePoint(0xF01DA)   // download
  readonly property string glyphCog: String.fromCodePoint(0xF0493)        // cog
  readonly property string glyphKeyOff: String.fromCodePoint(0xF0B76)     // key-remove
  readonly property string glyphUpload: String.fromCodePoint(0xF0167)     // cloud-upload
  readonly property string glyphSync: String.fromCodePoint(0xF04E6)       // sync
  readonly property string glyphSyncAlert: String.fromCodePoint(0xF04E7)  // sync-alert
  readonly property string glyphFolderSync: String.fromCodePoint(0xF0D0B) // folder-sync
  readonly property string glyphPlay: String.fromCodePoint(0xF040A)       // play
  readonly property string glyphStop: String.fromCodePoint(0xF04DB)       // stop
  readonly property string glyphPause: String.fromCodePoint(0xF03E4)      // pause
  readonly property string glyphPencil: String.fromCodePoint(0xF03EB)     // pencil
  readonly property string glyphPlus: String.fromCodePoint(0xF0415)       // plus
  readonly property string glyphTrash: String.fromCodePoint(0xF0A7A)      // trash-can-outline
  readonly property string glyphRestore: String.fromCodePoint(0xF099B)    // restore
  readonly property string glyphLog: String.fromCodePoint(0xF0969)        // folder-search-outline
  readonly property color accent: Commons.Color.accent

  // English by default; the Omarchy language, else the system locale, when a
  // catalog exists for it (see Strings.qml and Language.js).
  Strings { id: strings; directory: Qt.resolvedUrl("i18n") }

  // One alert per detected prerequisite problem. `action` is dispatched by
  // runAlertAction(); it never carries text from rclone.
  readonly property var alerts: {
    var list = []
    if (rclone.rcloneMissing)
      list.push({ code: "rcloneMissing", action: "installRclone", glyph: glyphDownload,
                  title: strings.t("alert.rcloneMissing"), help: strings.t("alert.rcloneMissingHelp"),
                  actionLabel: strings.t("alert.install") })
    if (rclone.fuseMissing)
      list.push({ code: "fuseMissing", action: "installFuse", glyph: glyphDownload,
                  title: strings.t("alert.fuseMissing"), help: strings.t("alert.fuseMissingHelp"),
                  actionLabel: strings.t("alert.install") })
    if (rclone.noConfig)
      list.push({ code: "noConfig", action: "configure", glyph: glyphCog,
                  title: strings.t("alert.noConfig"),
                  help: strings.t("alert.noConfigHelp").arg(rclone.configPath !== "" ? rclone.configPath : "~/.config/rclone/rclone.conf"),
                  actionLabel: strings.t("alert.configure") })
    if (rclone.issues.indexOf("badPassword") !== -1)
      list.push({ code: "badPassword", action: "unlock", glyph: glyphLock,
                  title: strings.t("alert.badPassword"), help: strings.t("alert.badPasswordHelp"),
                  actionLabel: strings.t("unlock.title") })
    if (rclone.issues.indexOf("secretToolMissing") !== -1)
      list.push({ code: "secretToolMissing", action: "installSecretTool", glyph: glyphDownload,
                  title: strings.t("alert.secretToolMissing"), help: strings.t("alert.secretToolMissingHelp"),
                  actionLabel: strings.t("alert.install") })
    if (rclone.issues.indexOf("zenityMissing") !== -1)
      list.push({ code: "zenityMissing", action: "installZenity", glyph: glyphDownload,
                  title: strings.t("alert.zenityMissing"), help: strings.t("alert.zenityMissingHelp"),
                  actionLabel: strings.t("alert.install") })
    if (rclone.issues.indexOf("noRemotes") !== -1)
      list.push({ code: "noRemotes", action: "configure", glyph: glyphCog,
                  title: strings.t("alert.noRemotes"), help: strings.t("alert.noRemotesHelp"),
                  actionLabel: strings.t("alert.configure") })
    return list
  }

  // Flat keyboard cursor: alerts, unlock, mode selector, then remotes.
  readonly property var cursorTargets: {
    var t = []
    for (var i = 0; i < alerts.length; i++) t.push({ section: "alert", index: i })
    if (rclone.locked && !rclone.blocked) t.push({ section: "unlock", index: 0 })
    if (showMain) {
      t.push({ section: "mode", index: 0 })
      for (var j = 0; j < rclone.remotes.length; j++) t.push({ section: "remotes", index: j })
    }
    if (showSyncSection && !editing) {
      t.push({ section: "syncAdd", index: 0 })
      for (var s = 0; s < rclone.syncs.length; s++) t.push({ section: "syncs", index: s })
    }
    if (showForget) t.push({ section: "forget", index: 0 })
    return t
  }
  readonly property var cursorTarget: cursorTargets.length > 0
    ? cursorTargets[Math.max(0, Math.min(cursorPos, cursorTargets.length - 1))] : null

  function cursorIs(section, index) {
    return cursorActive && cursorTarget !== null && cursorTarget.section === section && cursorTarget.index === index
  }

  function setCursor(section, index) {
    for (var i = 0; i < cursorTargets.length; i++) {
      if (cursorTargets[i].section === section && cursorTargets[i].index === index) {
        cursorActive = true
        cursorPos = i
        return
      }
    }
  }

  function defaultCursor() {
    // Land on the first remote when everything is fine, else on the first alert.
    if (alerts.length === 0) setCursor("remotes", 0)
    if (!cursorTarget || cursorTargets[cursorPos].section !== "remotes") cursorPos = 0
    cursorActive = true
  }

  function runAlertAction(action) {
    if (action === "installRclone") rclone.installRclone()
    else if (action === "installFuse") rclone.installFuse()
    else if (action === "configure") rclone.configureRclone()
    else if (action === "installSecretTool") rclone.installSecretTool()
    else if (action === "installZenity") rclone.installZenity()
    else if (action === "unlock") { rclone.unlock(); return }
    else return
    root.close()
  }

  function modeLabel(m) {
    if (m === "full") return strings.t("mode.full")
    if (m === "writes") return strings.t("mode.writes")
    if (m === "read-only") return strings.t("mode.readOnly")
    return "?"
  }

  function modeHelp(m) {
    if (m === "full") return strings.t("mode.fullHelp")
    if (m === "writes") return strings.t("mode.writesHelp")
    return strings.t("mode.readOnlyHelp")
  }

  function errorText() {
    var code = rclone.lastError
    if (code === "" || code === "cancelled") return ""
    var msg = strings.t("error." + code, strings.t("error.generic"))
    return rclone.lastErrorDetail !== "" ? msg + " — " + rclone.lastErrorDetail : msg
  }

  function heroMeta() {
    if (!rclone.loaded) return strings.t("hero.loading")
    if (rclone.blocked) return strings.t("hero.unavailable")
    if (rclone.locked) return strings.t("hero.locked")
    if (rclone.mountedCount > 0)
      return strings.tn("hero.mounted", rclone.mountedCount).arg(Commons.I18n.formatNumber(rclone.mountedCount))
    return strings.t("hero.none")
  }

  // Decimal units (1 KB = 1000 B), like the Omarchy panels; names from the catalog.
  function formatBytes(bytes) {
    var units = strings.t("units.bytes").split(",")
    if (units.length < 5) units = ["B", "KB", "MB", "GB", "TB"]
    var value = Number(bytes || 0)
    if (!isFinite(value) || value <= 0) return Commons.I18n.formatNumber(0) + " " + units[0]
    var i = 0
    while (value >= 1000 && i < units.length - 1) { value /= 1000; i++ }
    var decimals = value >= 100 || i === 0 ? 0 : (value >= 10 ? 1 : 2)
    return Commons.I18n.formatNumber(Number(value.toFixed(decimals))) + " " + units[i]
  }

  function formatDuration(sec) {
    sec = Math.max(1, Math.round(sec))
    if (sec < 60) return strings.t("time.seconds").arg(Commons.I18n.formatNumber(sec))
    if (sec < 3600) return strings.t("time.minutes").arg(Commons.I18n.formatNumber(Math.round(sec / 60)))
    return strings.t("time.hours").arg(Commons.I18n.formatNumber(Math.round(sec / 360) / 10))
  }

  // "Uploading 3 files · 12 MB of 40 MB · 2.1 MB/s · ~13 s left", or "" when idle.
  function uploadText(up) {
    if (!up) return ""
    var files = up.inProgress + up.queued
    var parts = [strings.tn("remote.uploading", files).arg(Commons.I18n.formatNumber(files))]
    if (up.fromCache && up.pending > 0) parts.push(strings.t("remote.uploadLeft").arg(formatBytes(up.pending)))
    if (up.size > 0) parts.push(strings.t("remote.uploadProgress").arg(formatBytes(up.bytes)).arg(formatBytes(up.size)))
    if (up.speed > 0) {
      parts.push(strings.t("units.perSecond").arg(formatBytes(up.speed)))
      if (up.size > up.bytes) parts.push(strings.t("remote.eta").arg(formatDuration((up.size - up.bytes) / up.speed)))
    }
    return parts.join(" · ")
  }

  function remoteSubtitle(r) {
    if (rclone.busyRemote === r.name) return r.mounted ? strings.t("remote.unmounting") : strings.t("remote.mounting")
    if (r.mounted) {
      var mounted = strings.t("remote.mountedAs").arg(r.mode !== "" ? modeLabel(r.mode) : "?")
      return r.space ? mounted + " · " + strings.t("remote.free").arg(formatBytes(r.space.free)) : mounted
    }
    var parts = [r.type]
    if (r.forcedReadOnly) parts.push(strings.t("remote.forcedReadOnly"))
    return parts.join(" · ")
  }

  function selectedRemote() {
    if (!cursorTarget || cursorTarget.section !== "remotes") return null
    return rclone.remotes[cursorTarget.index] || null
  }

  function cycleMode(step) {
    var i = modes.indexOf(mode)
    mode = modes[(i + step + modes.length) % modes.length]
  }

  function moveCursor(dx, dy) {
    if (cursorTargets.length === 0) return
    if (dx !== 0 && cursorTarget && cursorTarget.section === "mode") { cycleMode(dx); return }
    if (dy === 0) return
    cursorPos = Math.max(0, Math.min(cursorTargets.length - 1, cursorPos + dy))
    scrollCursorIntoView()
  }

  function activateCursor() {
    var c = cursorTarget
    if (!c) return
    if (c.section === "alert") runAlertAction(alerts[c.index].action)
    else if (c.section === "unlock") rclone.unlock()
    else if (c.section === "mode") cycleMode(1)
    else if (c.section === "remotes") rclone.toggle(rclone.remotes[c.index], mode)
    else if (c.section === "forget") forgetPressed()
    else if (c.section === "syncAdd") startNewSync()
    else if (c.section === "syncs") runOrStop(rclone.syncs[c.index])
  }

  // --- Sync tasks ----------------------------------------------------------

  function selectedSync() {
    if (!cursorTarget || cursorTarget.section !== "syncs") return null
    return rclone.syncs[cursorTarget.index] || null
  }

  function startNewSync() {
    if (rclone.syncBusy) return
    editPrevious = ""
    fName = ""; fLocal = ""; fPath = ""; fExcludes = ""
    fRemote = syncRemotes.length > 0 ? syncRemotes[0].name : ""
    fMode = "bisync"; fSchedule = "timer"; fInterval = "15min"; fPaused = false
    previewKey = ""
    rclone.preview = null
    rclone.clearError()
    editing = true
  }

  function startEditSync(t) {
    if (!t || rclone.syncBusy) return
    editPrevious = t.name
    fName = t.name; fLocal = t.local; fRemote = t.remote; fPath = t.path
    fMode = t.mode; fSchedule = t.schedule; fInterval = t.interval; fPaused = t.paused
    fExcludes = t.excludes.join(", ")
    previewKey = ""
    rclone.preview = null
    rclone.clearError()
    editing = true
  }

  function cancelEdit() {
    editing = false
    rclone.preview = null
    rclone.clearError()
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  function checkSync() {
    previewKey = JSON.stringify(formTask)
    rclone.previewSync(formTask)
  }

  function saveSync() {
    if (!previewFresh) return
    rclone.saveSync(formTask, editPrevious)
  }

  function runOrStop(t) {
    if (!t || rclone.syncBusy) return
    if (t.active) rclone.stopSync(t.name)
    else rclone.runSync(t.name, "")
  }

  // First press arms, second press (within 4 s) removes the task.
  function removePressed(t) {
    if (!t || rclone.syncBusy) return
    if (removeArmed !== t.name) { removeArmed = t.name; removeDisarm.restart(); return }
    removeArmed = ""
    removeDisarm.stop()
    rclone.removeSync(t.name)
  }

  function syncModeLabel(m) { return strings.t("syncMode." + m) }

  function syncArrow(t) {
    return t.mode === "bisync" ? "⇄" : "→"
  }

  function syncTarget(t) {
    return t.remote + ":" + t.path
  }

  function homeShort(path) {
    var home = Quickshell.env("HOME") || ""
    return home !== "" && (path === home || path.indexOf(home + "/") === 0) ? "~" + path.substring(home.length) : path
  }

  function formatWhen(epochSec) {
    if (!epochSec) return ""
    var d = new Date(epochSec * 1000)
    var now = new Date()
    var loc = Qt.locale(Commons.I18n.formatLocale)
    var sameDay = d.toDateString() === now.toDateString()
    return sameDay ? d.toLocaleTimeString(loc, Locale.ShortFormat) : d.toLocaleString(loc, Locale.ShortFormat)
  }

  // "Every 15 minutes", "Every hour"…
  function everyLabel(iv) {
    var m = /^([0-9]+)(min|h|d)$/.exec(iv)
    if (!m) return iv
    var n = parseInt(m[1], 10)
    return strings.tn("every." + m[2], n).arg(Commons.I18n.formatNumber(n))
  }

  // Second line of a task: mode · last result.
  function syncStatusText(t) {
    if (rclone.busySync === t.name) return strings.t("sync.working")
    var parts = [syncModeLabel(t.mode)]
    var st = t.state
    if (t.active) parts.push(strings.t("sync.running"))
    else if (!st) parts.push(t.resyncPending ? strings.t("sync.firstRunPending") : strings.t("sync.neverRun"))
    else {
      var when = formatWhen(st.finished || st.started)
      if (st.status === "ok") parts.push(strings.t("sync.lastOk").arg(when))
      else if (st.status === "conflicts") parts.push(strings.tn("sync.lastConflicts", st.conflicts).arg(Commons.I18n.formatNumber(st.conflicts)).arg(when))
      else parts.push(strings.t("syncStatus." + st.status).arg(when))
    }
    return parts.join(" · ")
  }

  // Third line: when it runs next.
  function syncScheduleText(t) {
    if (t.schedule === "manual") return strings.t("sync.onDemand")
    if (t.paused) return strings.t("sync.paused").arg(everyLabel(t.interval))
    var every = everyLabel(t.interval)
    return t.next ? every + " · " + strings.t("sync.next").arg(formatWhen(t.next)) : every
  }

  function syncProgressText(p) {
    if (!p) return ""
    var parts = []
    if (p.totalTransfers > 0) parts.push(strings.t("sync.files").arg(Commons.I18n.formatNumber(p.transfers)).arg(Commons.I18n.formatNumber(p.totalTransfers)))
    if (p.totalBytes > 0) parts.push(strings.t("remote.uploadProgress").arg(formatBytes(p.bytes)).arg(formatBytes(p.totalBytes)))
    if (p.speed > 0) parts.push(strings.t("units.perSecond").arg(formatBytes(p.speed)))
    if (p.eta > 0) parts.push(strings.t("remote.eta").arg(formatDuration(p.eta)))
    return parts.length > 0 ? parts.join(" · ") : strings.t("sync.checking")
  }

  function previewText() {
    var pv = rclone.preview
    if (!pv) return ""
    if (pv.copies === 0 && pv.deletes === 0) return strings.t("form.previewNothing")
    var text = strings.tn("form.previewCopies", pv.copies).arg(Commons.I18n.formatNumber(pv.copies)).arg(formatBytes(pv.bytes))
    if (pv.deletes > 0) text += " " + strings.tn("form.previewDeletes", pv.deletes).arg(Commons.I18n.formatNumber(pv.deletes))
    if (fMode === "bisync" && editPrevious === "") text += " " + strings.t("form.previewBisync")
    if (fMode === "sync" && pv.deletes > 0) text += " " + strings.t("form.previewArchive")
    return text
  }

  // First press arms, second press (within 4 s) deletes the password.
  function forgetPressed() {
    if (rclone.busy || !rclone.keyringStored) return
    if (!forgetArmed) { forgetArmed = true; forgetDisarm.restart(); return }
    forgetArmed = false
    forgetDisarm.stop()
    rclone.forgetPassword()
  }

  function scrollCursorIntoView() {
    if (!panelFlick) return
    var c = cursorTarget
    var item = null
    if (c && c.section === "remotes") item = remoteColumn ? remoteColumn.children[c.index] : null
    else if (c && c.section === "syncs") item = syncColumn ? syncColumn.children[c.index] : null
    else if (c && c.section !== "syncAdd") { panelFlick.contentY = 0; return }
    if (!item) return
    Qt.callLater(function() {
      var margin = Style.space(6)
      var top = item.mapToItem(panelFlick.contentItem, 0, 0).y
      var bottom = top + item.height
      var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
      if (top < panelFlick.contentY + margin) panelFlick.contentY = Math.max(0, top - margin)
      else if (bottom > panelFlick.contentY + panelFlick.height - margin)
        panelFlick.contentY = Math.min(maxY, bottom + margin - panelFlick.height)
    })
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    forgetArmed = false
    removeArmed = ""
    editing = false
    cursorActive = false
    cursorPos = 0
    if (panelFlick) panelFlick.contentY = 0
    rclone.refresh()
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }
  onCursorTargetsChanged: if (cursorPos >= cursorTargets.length) cursorPos = Math.max(0, cursorTargets.length - 1)

  Service {
    id: rclone
    settings: root.settings
    watching: root.opened
  }

  Timer {
    id: removeDisarm
    interval: 4000
    onTriggered: root.removeArmed = ""
  }

  Connections {
    target: rclone
    function onSyncActionFinished(ok, action, name, reply) {
      if (!ok) return
      if (action === "pick-folder" && reply && typeof reply.path === "string") root.fLocal = reply.path.substring(0, 1024)
      if (action === "sync-save") {
        var isNew = root.editPrevious === ""
        root.editing = false
        rclone.preview = null
        // The first run of a new task starts right away.
        if (isNew && reply && reply.task && rclone.validSyncName(reply.task.name)) rclone.runSync(reply.task.name, "")
        Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
      }
    }
  }

  Timer {
    id: forgetDisarm
    interval: 4000
    onTriggered: root.forgetArmed = false
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { rclone.refresh(); return "ok" }
    function mount(name: string, mode: string): string { rclone.mount(name, mode); return "ok" }
    function unmount(name: string): string { rclone.unmount(name); return "ok" }
    function forget(): string { rclone.forgetPassword(); return "ok" }
    function syncRun(name: string): string { rclone.runSync(name, ""); return "ok" }
    function syncStop(name: string): string { rclone.stopSync(name); return "ok" }
    function syncs(): string {
      var out = []
      for (var i = 0; i < rclone.syncs.length; i++) {
        var t = rclone.syncs[i]
        out.push([t.name, t.mode, t.schedule === "manual" ? "manual" : (t.paused ? "paused" : "every " + t.interval),
                  t.active ? "running" : (t.state ? t.state.status : "never")].join("\t"))
      }
      return out.join("\n")
    }
    function status(): string {
      var out = []
      for (var k = 0; k < rclone.issues.length; k++) out.push("issue\t" + rclone.issues[k])
      if (rclone.locked) out.push("locked")
      for (var i = 0; i < rclone.remotes.length; i++) {
        var r = rclone.remotes[i]
        var line = r.name + "\t" + (r.mounted ? "mounted " + r.mode : "unmounted")
        if (r.space) line += "\tfree " + r.space.free + "/" + r.space.total
        var up = rclone.uploadOf(r.name)
        if (up) line += "\tuploading " + (up.inProgress + up.queued)
          + (up.fromCache ? " pending " + Math.round(up.pending) : " " + Math.round(up.bytes) + "/" + Math.round(up.size))
        out.push(line)
      }
      return out.join("\n")
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: rclone.uploading ? root.glyphUpload
      : rclone.runningSyncs > 0 ? root.glyphSync
      : rclone.troubledSyncs > 0 ? root.glyphSyncAlert
      : rclone.mountedCount > 0 ? root.glyphCloudOn : root.glyphCloud
    labelText: root.hasAlert ? "!"
      : rclone.locked ? ""
      : root.showCount && rclone.mountedCount > 0 ? Commons.I18n.formatNumber(rclone.mountedCount) : ""
    foreground: root.hasAlert ? (root.bar ? root.bar.urgent : Commons.Color.urgent)
      : rclone.uploading || rclone.runningSyncs > 0 ? root.accent
      : rclone.mountedCount > 0 ? root.barForeground : Qt.darker(root.barForeground, 1.55)
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) rclone.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(760))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias remoteColumn: remoteColumn
      property alias syncColumn: syncColumn
      blocked: root.editing
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.defaultCursor(); return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") rclone.refresh()
        else if (t === "m" || t === "M") root.cycleMode(1)
        else if (t === "o" || t === "O") {
          if (root.selectedSync()) rclone.openSyncFolder(root.selectedSync())
          else rclone.openFolder(root.selectedRemote())
        }
        else if (t === "u" || t === "U") { if (rclone.locked) rclone.unlock() }
        else if (t === "f" || t === "F") { if (root.showForget) { root.setCursor("forget", 0); root.forgetPressed() } }
        else if (t === "c" || t === "C") { if (rclone.noConfig || rclone.issues.indexOf("noRemotes") !== -1) root.runAlertAction("configure") }
        else if (t === "n" || t === "N") { if (root.showSyncSection) root.startNewSync() }
        else if (t === "s" || t === "S") root.runOrStop(root.selectedSync())
        else if (t === "p" || t === "P") {
          var ps = root.selectedSync()
          if (ps && ps.schedule === "timer" && !rclone.syncBusy) rclone.setSyncPaused(ps.name, !ps.paused)
        }
        else if (t === "e" || t === "E") root.startEditSync(root.selectedSync())
      }
      onDeleteRequested: root.removePressed(root.selectedSync())

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            title: strings.t("title")
            meta: root.heroMeta()
            detail: root.showMain ? rclone.base : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: rclone.mountedCount > 0 ? 1.0 : 0.6
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: rclone.mountedCount > 0 ? root.glyphCloudOn : root.glyphCloud
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              PanelActionButton {
                iconText: root.glyphRefresh
                tooltipText: strings.t("refresh")
                foreground: hero.foreground
                fontFamily: hero.fontFamily
                enabled: !rclone.refreshing
                onClicked: rclone.refresh()
              }
            }
          }

          Column {
            visible: root.alerts.length > 0
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.alerts
              AlertRow {
                required property var modelData
                required property int index
                width: parent.width
                alert: modelData
                rowIndex: index
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: text !== "" && !root.editing
            width: parent.width
            text: root.errorText()
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          UnlockRow {
            visible: rclone.locked && !rclone.blocked
            width: parent.width
          }

          Column {
            visible: root.showMain
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("mode.header")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            ButtonGroup {
              options: root.modes.map(function(m) { return { value: m, label: root.modeLabel(m) } })
              value: root.mode
              foreground: root.foreground
              fontFamily: root.fontFamily
              focusable: false
              cursorIndex: root.cursorIs("mode", 0) ? root.modes.indexOf(root.mode) : -1
              onChanged: function(v) { root.mode = v }
              onHovered: function(index, on) { if (on) root.setCursor("mode", 0) }
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.modeHelp(root.mode)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          PanelSeparator {
            visible: root.showMain
            foreground: root.foreground
          }

          Column {
            visible: root.showMain && rclone.issues.indexOf("noRemotes") === -1
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: strings.t("remotes.header")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              visible: rclone.remotes.length === 0
              width: parent.width
              text: strings.t("remotes.empty")
              textFormat: Text.PlainText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
            }

            Column {
              id: remoteColumn
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: rclone.remotes
                RemoteRow {
                  required property var modelData
                  required property int index
                  width: remoteColumn.width
                  remote: modelData
                  rowIndex: index
                }
              }
            }
          }

          PanelSeparator {
            visible: root.showSyncSection
            foreground: root.foreground
          }

          Column {
            visible: root.showSyncSection
            width: parent.width
            spacing: Style.space(10)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)
              PanelSectionHeader {
                Layout.fillWidth: true
                text: strings.t("syncs.header")
                foreground: root.foreground
                fontFamily: root.fontFamily
              }
              PanelActionButton {
                visible: !root.editing
                iconText: root.glyphPlus
                tooltipText: strings.t("syncs.add")
                foreground: root.foreground
                fontFamily: root.fontFamily
                hasCursor: root.cursorIs("syncAdd", 0)
                enabled: !rclone.syncBusy
                Layout.alignment: Qt.AlignVCenter
                onHovered: function(on) { if (on) root.setCursor("syncAdd", 0) }
                onClicked: root.startNewSync()
              }
            }

            Text {
              visible: !root.editing && rclone.syncsLoaded && rclone.syncs.length === 0
              width: parent.width
              text: strings.t("syncs.empty")
              textFormat: Text.PlainText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            SyncForm {
              visible: root.editing
              width: parent.width
            }

            Column {
              id: syncColumn
              visible: !root.editing
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: rclone.syncs
                SyncRow {
                  required property var modelData
                  required property int index
                  width: syncColumn.width
                  task: modelData
                  rowIndex: index
                }
              }
            }
          }

          PanelSeparator {
            visible: root.showForget
            foreground: root.foreground
          }

          ForgetRow {
            visible: root.showForget
            width: parent.width
          }
        }
      }
    }
  }

  component AlertRow: CursorSurface {
    id: alertRow
    property var alert: null
    property int rowIndex: 0

    hasCursor: root.cursorIs("alert", rowIndex)
    foreground: root.urgent
    bordered: true
    implicitHeight: alertLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor("alert", alertRow.rowIndex)
      onClicked: root.runAlertAction(alertRow.alert.action)
    }

    RowLayout {
      id: alertLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: root.glyphAlert
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: alertRow.alert ? alertRow.alert.title : ""
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.WordWrap
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: alertRow.alert ? alertRow.alert.help : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      PanelActionButton {
        iconText: alertRow.alert ? alertRow.alert.glyph : ""
        tooltipText: alertRow.alert ? alertRow.alert.actionLabel : ""
        foreground: root.foreground
        fontFamily: root.fontFamily
        hasCursor: alertRow.hasCursor
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("alert", alertRow.rowIndex) }
        onClicked: root.runAlertAction(alertRow.alert.action)
      }
    }
  }

  component ForgetRow: CursorSurface {
    id: forgetRow
    hasCursor: root.cursorIs("forget", 0)
    foreground: root.forgetArmed ? root.urgent : root.foreground
    implicitHeight: forgetLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: !rclone.busy
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor("forget", 0)
      onClicked: root.forgetPressed()
    }

    RowLayout {
      id: forgetLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: root.glyphKeyOff
        color: root.forgetArmed ? root.urgent : root.foreground
        opacity: root.forgetArmed ? 1.0 : 0.7
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: rclone.busyRemote === "*forget*" ? strings.t("forget.working")
            : root.forgetArmed ? strings.t("forget.confirm") : strings.t("forget.title")
          color: root.forgetArmed ? root.urgent : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: strings.t("forget.help")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }

  component UnlockRow: CursorSurface {
    hasCursor: root.cursorIs("unlock", 0)
    foreground: root.foreground
    implicitHeight: unlockLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: !rclone.busy
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor("unlock", 0)
      onClicked: rclone.unlock()
    }

    RowLayout {
      id: unlockLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: root.glyphLock
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: strings.t("unlock.title")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: strings.t("unlock.help")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }

  component RemoteRow: CursorSurface {
    id: row
    property var remote: null
    property int rowIndex: 0
    readonly property bool rowBusy: rclone.busyRemote === (remote ? remote.name : "")
    readonly property var upload: remote && remote.mounted ? rclone.uploadOf(remote.name) : null

    hasCursor: root.cursorIs("remotes", rowIndex)
    foreground: root.foreground
    implicitHeight: rowLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor("remotes", row.rowIndex)
      onClicked: if (row.remote && row.remote.mounted) rclone.openFolder(row.remote)
    }

    RowLayout {
      id: rowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: row.remote && row.remote.mounted ? root.glyphCloudOn : root.glyphCloud
        color: root.foreground
        opacity: row.remote && row.remote.mounted ? 1.0 : 0.55
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: row.remote ? row.remote.name : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: row.remote ? root.remoteSubtitle(row.remote) : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Text {
          visible: row.upload !== null
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: root.uploadText(row.upload)
          color: root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Rectangle {
          visible: row.upload !== null && row.upload.size > 0
          Layout.fillWidth: true
          Layout.topMargin: Style.space(2)
          implicitHeight: Style.space(3)
          radius: height / 2
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.15)
          Rectangle {
            width: row.upload && row.upload.size > 0 ? parent.width * Math.min(1, row.upload.bytes / row.upload.size) : 0
            height: parent.height
            radius: parent.radius
            color: root.accent
            Behavior on width { NumberAnimation { duration: 400 } }
          }
        }
      }

      PanelActionButton {
        visible: row.remote && row.remote.mounted
        iconText: root.glyphFolder
        tooltipText: strings.t("remote.open")
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("remotes", row.rowIndex) }
        onClicked: rclone.openFolder(row.remote)
      }

      ToggleSwitch {
        id: mountSwitch
        checked: row.remote ? row.remote.mounted : false
        busy: row.rowBusy
        interactive: rclone.canMount && (!rclone.busy || row.rowBusy)
        opacity: rclone.canMount ? 1.0 : 0.4
        cursorRing: false
        foreground: root.foreground
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("remotes", row.rowIndex) }
        onToggled: rclone.toggle(row.remote, root.mode)

        PanelToolTip {
          visible: mountSwitch.containsMouse
          text: !rclone.canMount ? strings.t("alert.fuseMissing")
            : row.remote && row.remote.mounted ? strings.t("remote.unmount")
            : strings.t("remote.mountWith").arg(root.modeLabel(row.remote && row.remote.forcedReadOnly ? "read-only" : root.mode))
          fontFamily: root.fontFamily
        }
      }
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  component FieldLabel: Text {
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    width: parent ? parent.width : implicitWidth
    wrapMode: Text.WordWrap
  }

  component SyncForm: Column {
    id: form
    spacing: Style.space(6)

    Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }

    FieldLabel { text: strings.t("form.name") }
    TextField {
      id: nameField
      width: parent.width
      text: root.fName
      placeholderText: strings.t("form.namePlaceholder")
      maximumLength: 48
      foreground: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      onTextEdited: root.fName = text
      onVisibleChanged: if (visible) forceActiveFocus()
      Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }
    }

    FieldLabel { text: strings.t("form.local") }
    RowLayout {
      width: parent.width
      spacing: Style.space(6)
      TextField {
        Layout.fillWidth: true
        text: root.fLocal
        placeholderText: "~/Documents/Notes"
        maximumLength: 1024
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        onTextEdited: root.fLocal = text
        Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }
      }
      PanelActionButton {
        iconText: root.glyphFolder
        tooltipText: strings.t("form.browse")
        foreground: root.foreground
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy
        onClicked: rclone.pickFolder(root.fLocal)
      }
    }

    FieldLabel { text: strings.t("form.remote") }
    RowLayout {
      width: parent.width
      spacing: Style.space(6)
      Dropdown {
        showLabel: false
        Layout.preferredWidth: Style.space(130)
        options: root.syncRemotes.map(function(r) { return r.name })
        value: root.fRemote
        fontFamily: root.fontFamily
        onChanged: function(v) { root.fRemote = v }
      }
      PlainText { text: ":"; color: root.dim }
      TextField {
        Layout.fillWidth: true
        text: root.fPath
        placeholderText: strings.t("form.pathPlaceholder")
        maximumLength: 1024
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        onTextEdited: root.fPath = text
        Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }
      }
    }

    FieldLabel { text: strings.t("form.mode") }
    ButtonGroup {
      options: rclone.syncModes.map(function(m) { return { value: m, label: root.syncModeLabel(m) } })
      value: root.fMode
      foreground: root.foreground
      fontFamily: root.fontFamily
      onChanged: function(v) { root.fMode = v }
    }
    FieldLabel { text: strings.t("syncModeHelp." + root.fMode) }

    FieldLabel { text: strings.t("form.schedule") }
    RowLayout {
      width: parent.width
      spacing: Style.space(8)
      ButtonGroup {
        options: root.schedules.map(function(m) { return { value: m, label: strings.t("schedule." + m) } })
        value: root.fSchedule
        foreground: root.foreground
        fontFamily: root.fontFamily
        onChanged: function(v) { root.fSchedule = v }
      }
      TextField {
        visible: root.fSchedule === "timer"
        Layout.preferredWidth: Style.space(90)
        text: root.fInterval
        placeholderText: "15min"
        maximumLength: 8
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        onTextEdited: root.fInterval = text
        Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }
      }
    }
    FieldLabel { text: root.fSchedule === "timer" ? strings.t("form.intervalHelp") : strings.t("form.manualHelp") }

    FieldLabel { text: strings.t("form.excludes") }
    TextField {
      width: parent.width
      text: root.fExcludes
      placeholderText: "*.tmp, .git/**"
      maximumLength: 2000
      foreground: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      onTextEdited: root.fExcludes = text
      Keys.onEscapePressed: function(event) { root.cancelEdit(); event.accepted = true }
    }

    Text {
      visible: text !== ""
      width: parent.width
      textFormat: Text.PlainText
      text: rclone.busySync === "*preview*" ? strings.t("form.checking") : root.previewFresh ? root.previewText() : ""
      color: root.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    Text {
      visible: text !== ""
      width: parent.width
      textFormat: Text.PlainText
      text: root.errorText()
      color: root.urgent
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    RowLayout {
      width: parent.width
      spacing: Style.space(6)
      Item { Layout.fillWidth: true }
      Button {
        text: strings.t("form.cancel")
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.cancelEdit()
      }
      Button {
        text: strings.t("form.check")
        foreground: root.foreground
        fontFamily: root.fontFamily
        bordered: !root.previewFresh
        enabled: !rclone.syncBusy && root.fName.trim() !== "" && root.fLocal.trim() !== "" && root.fRemote !== ""
        onClicked: root.checkSync()
      }
      Button {
        text: root.editPrevious === "" ? strings.t("form.saveAndRun") : strings.t("form.save")
        foreground: root.foreground
        fontFamily: root.fontFamily
        bordered: root.previewFresh
        enabled: !rclone.syncBusy && root.previewFresh
        onClicked: root.saveSync()
      }
    }
  }

  component SyncRow: CursorSurface {
    id: srow
    property var task: null
    property int rowIndex: 0
    readonly property bool attention: task !== null && !task.active && rclone.syncNeedsAttention(task)
    readonly property bool canRecover: task !== null && task.state !== null && !task.active
      && (task.state.status === "needsReview" || task.state.status === "needsResync")

    hasCursor: root.cursorIs("syncs", rowIndex)
    foreground: root.foreground
    implicitHeight: srowLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor("syncs", srow.rowIndex)
      onClicked: rclone.openSyncFolder(srow.task)
    }

    RowLayout {
      id: srowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: srow.attention ? root.glyphSyncAlert : srow.task && srow.task.active ? root.glyphSync : root.glyphFolderSync
        color: srow.attention ? root.urgent : srow.task && srow.task.active ? root.accent : root.foreground
        opacity: srow.task && (srow.task.paused && !srow.attention) ? 0.55 : 1.0
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.task ? srow.task.name : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.task ? root.homeShort(srow.task.local) + " " + root.syncArrow(srow.task) + " " + root.syncTarget(srow.task) : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideMiddle
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.task ? root.syncStatusText(srow.task) : ""
          color: srow.attention ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
        Text {
          visible: srow.attention && srow.task.state.error !== ""
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.attention ? srow.task.state.error : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          maximumLineCount: 2
          elide: Text.ElideRight
        }
        Text {
          visible: srow.task !== null && !srow.task.active
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.task ? root.syncScheduleText(srow.task) : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
        Text {
          visible: srow.task !== null && srow.task.active
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: srow.task ? root.syncProgressText(srow.task.progress) : ""
          color: root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Rectangle {
          visible: srow.task !== null && srow.task.active && srow.task.progress !== null && srow.task.progress.totalBytes > 0
          Layout.fillWidth: true
          Layout.topMargin: Style.space(2)
          implicitHeight: Style.space(3)
          radius: height / 2
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.15)
          Rectangle {
            width: srow.task && srow.task.progress && srow.task.progress.totalBytes > 0
              ? parent.width * Math.min(1, srow.task.progress.bytes / srow.task.progress.totalBytes) : 0
            height: parent.height
            radius: parent.radius
            color: root.accent
            Behavior on width { NumberAnimation { duration: Style.duration(400) } }
          }
        }
        Text {
          visible: srow.task !== null && root.removeArmed === srow.task.name
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: strings.t("sync.removeConfirm")
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      PanelActionButton {
        visible: srow.canRecover
        iconText: root.glyphRestore
        tooltipText: srow.task && srow.task.state && srow.task.state.status === "needsReview"
          ? strings.t("sync.force") : strings.t("sync.resync")
        foreground: root.urgent
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: rclone.runSync(srow.task.name, srow.task.state.status === "needsReview" ? "force" : "resync")
      }
      PanelActionButton {
        visible: srow.attention
        iconText: root.glyphLog
        tooltipText: strings.t("sync.log")
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: rclone.openSyncLog(srow.task)
      }
      PanelActionButton {
        iconText: srow.task && srow.task.active ? root.glyphStop : root.glyphPlay
        tooltipText: srow.task && srow.task.active ? strings.t("sync.stop") : strings.t("sync.runNow")
        foreground: root.foreground
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: root.runOrStop(srow.task)
      }
      PanelActionButton {
        visible: srow.task !== null && srow.task.schedule === "timer" && !srow.canRecover
        iconText: srow.task && srow.task.paused ? root.glyphSync : root.glyphPause
        tooltipText: srow.task && srow.task.paused ? strings.t("sync.resume") : strings.t("sync.pause")
        foreground: root.foreground
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: rclone.setSyncPaused(srow.task.name, !srow.task.paused)
      }
      PanelActionButton {
        iconText: root.glyphPencil
        tooltipText: strings.t("sync.edit")
        foreground: root.foreground
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy && srow.task !== null && !srow.task.active
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: root.startEditSync(srow.task)
      }
      PanelActionButton {
        iconText: root.glyphTrash
        tooltipText: strings.t("sync.remove")
        foreground: srow.task && root.removeArmed === srow.task.name ? root.urgent : root.foreground
        fontFamily: root.fontFamily
        enabled: !rclone.syncBusy
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor("syncs", srow.rowIndex) }
        onClicked: root.removePressed(srow.task)
      }
    }
  }
}
