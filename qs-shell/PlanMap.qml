import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import QsLib

FocusScope {
  id: root
  property var agentd
  property string sid: ""
  property string cwd: ""
  property string plan: ""
  property bool remote: false
  property color ground: Theme.bg
  signal fileRequested(string sid, string path, int line)
  signal focusRequested(string direction)
  signal sessionRequested(string sid)
  clip: true

  property var doc: ({ found: false })
  property bool loaded: false

  readonly property string touchedKey: {
    if (!agentd || !sid) return ""
    agentd.feedGen
    var seen = {}, order = []
    var add = function(item) {
      if (item.kind !== "edit" || item.failed || !item.path || !agentd._isCodeEdit(String(item.path))) return
      var path = String(item.path)
      if (cwd && path.indexOf(cwd + "/") === 0) path = path.slice(cwd.length + 1)
      if (!seen[path]) { seen[path] = true; order.push(path) }
    }
    for (var item of agentd.feeds[sid] || []) {
      add(item)
      if (item.kind === "turn") for (var inner of item.items || []) add(inner)
    }
    return order.join("\n")
  }
  readonly property var touched: touchedKey ? touchedKey.split("\n") : []

  function _same(a, b) { return a === b || a.endsWith("/" + b) || b.endsWith("/" + a) }
  function _changeOf(path) {
    var changes = doc.changes || {}
    if (changes[path]) return changes[path]
    for (var key in changes) if (_same(key, path)) return changes[key]
    return null
  }
  function _withChange(file) {
    var change = file.status === "label" ? null : _changeOf(file.path)
    return change ? Object.assign({}, file, { change: change }) : file
  }
  function _stepChange(files) {
    var kinds = files.filter(f => f.change).map(f => f.change.kind)
    if (!kinds.length) return ""
    if (kinds.every(k => k === "A")) return "new"
    if (kinds.every(k => k === "D")) return "removed"
    return "changed"
  }
  readonly property var nodes: {
    var out = [], live = touched.slice(), number = 0
    var claim = function(file) {
      var hit = live.findIndex(p => root._same(p, file.path))
      if (hit < 0) return root._withChange(file)
      live.splice(hit, 1)
      return root._withChange(Object.assign({}, file, { status: file.status === "done" ? "done" : "touched" }))
    }
    var make = function(kind, title, status, detail, files) {
      return { kind: kind, title: title, status: status, detail: detail, files: files, change: root._stepChange(files),
               number: kind === "step" ? ++number : 0, before: [], after: [] }
    }
    if (doc.found) {
      var fold = doc.steps.some(s => s.planned), waiting = []
      for (var step of doc.steps) {
        if (fold && !step.planned) { waiting.push(step.title); continue }
        var node = make(step.planned ? "step" : "context", step.title, step.status, step.detail, step.planned ? step.files.map(claim) : [])
        node.before = waiting
        waiting = []
        out.push(node)
      }
      if (waiting.length && out.length) out[out.length - 1].after = waiting
      if (doc.loose.length) out.push(make("loose", "Also in the plan", "pending", [], doc.loose.map(claim)))
    }
    var outside = (doc.outside || []).map(claim).concat(live.map(p => root._withChange({ path: p, status: "touched" })))
    if (outside.length) out.push(make("outside", doc.found ? "Outside the plan" : "Changed in this session",
      doc.found ? "outside" : (agentd && agentd.isBusy(sid) ? "active" : "done"), [], outside))
    return out
  }
  readonly property bool hasOutside: nodes.length > 0 && nodes[nodes.length - 1].kind === "outside"
  readonly property int gridCount: nodes.length - (hasOutside ? 1 : 0)
  readonly property var mapped: !agentd ? [] : agentd.sessions.filter(s => s.plan && s.name !== sid && s.id !== sid)
  readonly property bool empty: loaded && !nodes.length
  readonly property int flowCount: nodes.filter(n => n.kind === "step" || n.kind === "context").length
  readonly property int activeIndex: nodes.findIndex(n => n.status === "active")
  readonly property int doneSteps: nodes.filter(n => n.kind === "step" && n.status === "done").length
  readonly property int totalSteps: nodes.filter(n => n.kind === "step").length

  readonly property string vaultDir: Quickshell.env("HOME") + "/personal/notes/storage/plans/"
  function refresh() { reload.restart() }
  Timer {
    id: reload
    interval: 150
    onTriggered: {
      if (!root.cwd) { root.loaded = true; return }
      if (runner.running) { restart(); return }
      runner.command = ["python3", Qt.resolvedUrl("plan-map.py").toString().replace(/^file:\/\//, ""),
        JSON.stringify({ cwd: root.cwd, plan: root.plan, remote: root.remote })]
      runner.running = true
    }
  }
  Process {
    id: runner
    stdout: StdioCollector {
      onStreamFinished: {
        try { root.doc = JSON.parse(text) } catch (_) {}
        root.loaded = true
      }
    }
    onExited: (code, status) => { if (code !== 0) root.loaded = true }
  }
  Component.onCompleted: refresh()
  Repeater {
    model: root.plan && !root.remote ? [root.vaultDir + root.plan, root.cwd + "/.plans/" + root.plan]
      .reduce((all, base) => all.concat([base + ".md", base + ".progress.json"]), []) : []
    delegate: Item {
      required property string modelData
      FileView { path: modelData; watchChanges: true; printErrors: false; onFileChanged: root.refresh(); onLoaded: root.refresh() }
    }
  }
  Timer { interval: 4000; repeat: true; running: root.remote && root.visible && !!root.plan; onTriggered: root.refresh() }
  Connections {
    target: root.agentd
    function onSessionSettled(settled) { if (settled === root.sid) root.refresh() }
  }

  readonly property real nodeW: 300
  readonly property real gap: 72
  readonly property real topRoom: header.height + 28
  readonly property int cols: Math.max(1, Math.min(4, Math.floor((width - 96 + gap) / (nodeW + gap))))
  readonly property real minZoom: 0.3
  readonly property real maxZoom: 2.2
  readonly property bool showFiles: zoom >= 0.55
  readonly property bool deck: Quickshell.env("COCKPIT_DECK") === "1"

  property real camX: 48
  property real camY: topRoom
  property real zoom: 1
  property real u: 1
  property real sx: 48
  property real sy: topRoom
  property bool springing: false
  onCamXChanged: springing = true
  onCamYChanged: springing = true
  property real svx: 0
  property real svy: 0
  property bool follow: true
  property int cursor: 0
  property var expanded: ({})
  property bool settling: false

  function _clampZoom(z) { return Math.max(minZoom, Math.min(maxZoom, z)) }
  function stopMotion() { glide.stop() }
  function panBy(dx, dy) {
    var w = world.width * zoom / u, h = world.height * zoom / u, keep = 160
    camX = Math.max(keep - w, Math.min(width - keep, camX + dx))
    camY = Math.max(topRoom + keep - h, Math.min(height - keep, camY + dy))
  }
  function zoomAt(px, py, factor) {
    var z = _clampZoom(zoom * factor)
    camX = px - (px - camX) * z / zoom
    camY = py - (py - camY) * z / zoom
    sx = px - (px - sx) * z / zoom
    sy = py - (py - sy) * z / zoom
    zoom = z
  }
  property bool userTouched: false
  function userMoved() { follow = false; userTouched = true; stopMotion(); unfreeze.stop(); freeze.opacity = 0 }
  function home() {
    if (!grid.width) return
    var w = world.width / u, z = _clampZoom(Math.min(1, (width - 64) / w))
    glideTo((width - w * z) / 2, topRoom + 8, z)
  }
  function rehome() {
    if (userTouched || !_placed) return
    if (follow && activeIndex >= 0) centerOn(activeIndex, 1)
    else home()
  }
  Timer { id: rehomeSoon; interval: 120; onTriggered: root.rehome() }
  onWidthChanged: rehomeSoon.restart()
  onHeightChanged: rehomeSoon.restart()
  onTopRoomChanged: rehomeSoon.restart()
  function glideTo(x, y, z) {
    glide.stop()
    if (Math.abs(z - zoom) < 0.001) { camX = x; camY = y; return }
    gx.to = x; gy.to = y; gz.to = z
    glide.start()
  }
  function nodeItem(i) { return i < gridCount ? nodeRepeater.itemAt(i) : hasOutside ? outsideCard : null }
  function centerOn(i, z) {
    var item = nodeItem(i)
    if (!item) return
    var target = z === undefined ? Math.max(zoom, 0.8) : z, k = target / u
    var x = width / 2 - (item.x + item.width / 2) * k
    var y = topRoom + Math.max(24, (height - topRoom) / 2 - item.height * k / 2) - item.y * k
    if (item.height * k > height - topRoom - 48) y = topRoom + 24 - item.y * k
    glideTo(x, y, target)
  }
  function overview() {
    if (!grid.width) return
    var w = world.width / u, h = world.height / u
    var z = _clampZoom(Math.min(1, (width - 96) / w, (height - topRoom - 72) / h))
    glideTo((width - w * z) / 2, topRoom + 8, z)
  }
  function moveCursor(delta) {
    if (!nodes.length) return
    userTouched = true
    cursor = Math.max(0, Math.min(nodes.length - 1, cursor + delta))
    follow = false
    centerOn(cursor)
  }
  function toggleDetail(i) {
    var e = Object.assign({}, expanded)
    e[i] = !e[i]
    expanded = e
  }

  onActiveIndexChanged: if (follow && activeIndex >= 0) { cursor = activeIndex; Qt.callLater(centerOn, activeIndex) }
  property bool _placed: false
  onNodesChanged: if (!_placed && nodes.length && width > 0) { _placed = true; placeTimer.start() }
  Timer {
    id: placeTimer
    interval: 60
    onTriggered: {
      root.home()
      glide.complete()
      if (root.activeIndex >= 0) { root.cursor = root.activeIndex; diveIn.start() }
      else root.cursor = Math.max(0, root.nodes.findIndex(n => n.kind === "step"))
    }
  }
  Timer { id: diveIn; interval: 450; onTriggered: if (root.follow) root.centerOn(root.activeIndex, 1) }

  ParallelAnimation {
    id: glide
    onRunningChanged: if (!running) { root.sx = root.camX; root.sy = root.camY; root.svx = 0; root.svy = 0 }
    NumberAnimation { id: gx; target: root; property: "camX"; duration: 340; easing.type: Easing.OutCubic }
    NumberAnimation { id: gy; target: root; property: "camY"; duration: 340; easing.type: Easing.OutCubic }
    NumberAnimation { id: gz; target: root; property: "zoom"; duration: 340; easing.type: Easing.OutCubic }
  }
  // The newtab canvas camera: inputs move camX/camY, and the view springs after them.
  FrameAnimation {
    running: root.springing && !glide.running
    onTriggered: {
      var left = Math.min(frameTime, 0.05), h = 1 / 240
      while (left > 0) {
        var dt = Math.min(h, left)
        root.svx += (200 * (root.camX - root.sx) - 30 * root.svx) * dt
        root.svy += (200 * (root.camY - root.sy) - 30 * root.svy) * dt
        root.sx += root.svx * dt
        root.sy += root.svy * dt
        left -= dt
      }
      if (Math.abs(root.camX - root.sx) + Math.abs(root.camY - root.sy) < 0.05 && Math.abs(root.svx) + Math.abs(root.svy) < 0.5) {
        root.sx = root.camX; root.sy = root.camY; root.svx = 0; root.svy = 0; root.springing = false
      }
    }
  }
  onZoomChanged: settle.restart()
  Timer {
    id: settle
    interval: 160
    onTriggered: {
      if (glide.running || pinch.active) { restart(); return }
      if (Math.abs(root.u - root.zoom) < 0.001) return
      var s = root.zoom / root.u
      shot.sourceRect = Qt.rect(-world.x / s, -world.y / s, root.width / s, root.height / s)
      freeze.fx = world.x; freeze.fy = world.y
      unfreeze.stop()
      freeze.opacity = 0.01
      shot.scheduleUpdate()
      commit.restart()
    }
  }
  // Re-laying text out at the new zoom shifts it slightly; fade from a frozen frame so it never pops.
  // A hidden ShaderEffectSource never captures, hence the 1% opacity while it grabs.
  Timer {
    id: commit
    interval: 34
    onTriggered: {
      unfreeze.stop()
      freeze.opacity = 1
      root.settling = true
      root.u = root.zoom
      unsettle.restart()
      unfreeze.start()
    }
  }
  NumberAnimation { id: unfreeze; target: freeze; property: "opacity"; to: 0; duration: 160; easing.type: Easing.OutCubic }
  Timer { id: unsettle; interval: 60; onTriggered: root.settling = false }

  Rectangle { anchors.fill: parent; color: root.ground }

  DragHandler {
    id: drag
    target: null
    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchScreen | PointerDevice.Stylus
    maximumPointCount: 1
    property vector2d last
    onActiveChanged: {
      if (active) { root.userMoved(); last = Qt.vector2d(0, 0); root.forceActiveFocus() }
    }
    onActiveTranslationChanged: {
      if (!active) return
      var gain = centroid.device.type === PointerDevice.TouchScreen ? 2 : 1
      root.panBy((activeTranslation.x - last.x) * gain, (activeTranslation.y - last.y) * gain)
      last = activeTranslation
    }
  }
  PinchHandler {
    id: pinch
    target: null
    onActiveChanged: if (active) root.userMoved()
    onScaleChanged: delta => root.zoomAt(centroid.position.x, centroid.position.y, delta)
    onTranslationChanged: delta => { if (centroid.device.type === PointerDevice.TouchScreen) root.panBy(delta.x, delta.y) }
  }
  function wheelStep(touchpad, angle, pixel) {
    return touchpad ? angle * 1.2 : (pixel !== 0 ? pixel : angle / 8) * 5
  }
  function wheel(event, touchpad) {
    root.userMoved()
    if (event.modifiers & Qt.ControlModifier) {
      var notch = touchpad ? event.angleDelta.y * 1.2 : event.angleDelta.y
      root.zoomAt(wheelV.point.position.x, wheelV.point.position.y, Math.pow(1.0018, notch))
      return
    }
    var dx = wheelStep(touchpad, event.angleDelta.x, event.pixelDelta.x)
    var dy = wheelStep(touchpad, event.angleDelta.y, event.pixelDelta.y)
    if (event.modifiers & Qt.ShiftModifier && dx === 0) { dx = dy; dy = 0 }
    root.panBy(dx, dy)
  }
  WheelHandler {
    id: wheelV
    target: null
    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
    onWheel: event => root.wheel(event, point.device.type === PointerDevice.TouchPad)
  }
  WheelHandler {
    target: null
    orientation: Qt.Horizontal
    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
    onWheel: event => {
      if (event.angleDelta.y !== 0 || event.pixelDelta.y !== 0) { event.accepted = false; return }
      root.wheel(event, point.device.type === PointerDevice.TouchPad)
    }
  }
  TapHandler {
    onTapped: root.forceActiveFocus()
    onDoubleTapped: {
      root.follow = false
      root.userTouched = true
      if (root.zoom < 0.95) root.home(); else root.overview()
    }
  }

  Keys.onPressed: event => {
    var k = event.key, shift = event.modifiers & Qt.ShiftModifier
    if (event.modifiers & Qt.ControlModifier) {
      if (k === Qt.Key_L || k === Qt.Key_H) { root.focusRequested(k === Qt.Key_L ? "right" : "left"); event.accepted = true }
      return
    }
    if (shift && (k === Qt.Key_H || k === Qt.Key_J || k === Qt.Key_K || k === Qt.Key_L)) {
      root.userMoved()
      var step = 160
      glideTo(camX + (k === Qt.Key_H ? step : k === Qt.Key_L ? -step : 0), camY + (k === Qt.Key_K ? step : k === Qt.Key_J ? -step : 0), zoom)
    }
    else if (root.empty && (k === Qt.Key_J || k === Qt.Key_Down || k === Qt.Key_L || k === Qt.Key_Right)) cursor = Math.min(mapped.length - 1, cursor + 1)
    else if (root.empty && (k === Qt.Key_K || k === Qt.Key_Up || k === Qt.Key_H || k === Qt.Key_Left)) cursor = Math.max(0, cursor - 1)
    else if (root.empty && (k === Qt.Key_Return || k === Qt.Key_Enter) && mapped[cursor]) sessionRequested(mapped[cursor].name)
    else if (k === Qt.Key_H || k === Qt.Key_Left) moveCursor(-1)
    else if (k === Qt.Key_L || k === Qt.Key_Right) moveCursor(1)
    else if (k === Qt.Key_J || k === Qt.Key_Down) moveCursor(hasOutside && cursor + cols >= gridCount ? nodes.length - 1 - cursor : cols)
    else if (k === Qt.Key_K || k === Qt.Key_Up) moveCursor(hasOutside && cursor === nodes.length - 1 ? Math.max(0, gridCount - cols) - cursor : -cols)
    else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) toggleDetail(cursor)
    else if (k === Qt.Key_Plus || k === Qt.Key_Equal) { follow = false; userTouched = true; glideTo(width / 2 - (width / 2 - camX) * _clampZoom(zoom * 1.25) / zoom, height / 2 - (height / 2 - camY) * _clampZoom(zoom * 1.25) / zoom, _clampZoom(zoom * 1.25)) }
    else if (k === Qt.Key_Minus) { follow = false; userTouched = true; glideTo(width / 2 - (width / 2 - camX) * _clampZoom(zoom / 1.25) / zoom, height / 2 - (height / 2 - camY) * _clampZoom(zoom / 1.25) / zoom, _clampZoom(zoom / 1.25)) }
    else if (k === Qt.Key_0) { follow = false; userTouched = true; overview() }
    else if (k === Qt.Key_F) { follow = true; userTouched = false; if (activeIndex >= 0) { cursor = activeIndex; centerOn(activeIndex) } }
    else if (k === Qt.Key_G && shift) { cursor = nodes.length - 1; centerOn(cursor) }
    else if (k === Qt.Key_G) { cursor = 0; centerOn(0) }
    else return
    event.accepted = true
  }

  Item {
    id: world
    x: glide.running ? root.camX : root.sx
    y: glide.running ? root.camY : root.sy
    scale: root.zoom / root.u
    transformOrigin: Item.TopLeft
    width: grid.width
    height: hasOutside ? outsideCard.y + outsideCard.height : grid.height
    onWidthChanged: if (!root.settling) rehomeSoon.restart()

    Repeater {
      model: CountModel { size: Math.max(0, root.flowCount - 1) }
      delegate: Shape {
        id: edge
        required property int index
        readonly property Item a: { nodeRepeater.count; return root.nodeItem(index) }
        readonly property Item b: { nodeRepeater.count; return root.nodeItem(index + 1) }
        readonly property real hy: 27 * root.u
        readonly property bool wraps: !!a && !!b && b.y > a.y + 1
        readonly property real midY: b ? b.y - grid.rowSpacing / 2 : 0
        readonly property var points: !a || !b ? [] : !wraps
          ? [Qt.point(a.x + a.width, a.y + hy), Qt.point(b.x - 3 * root.u, b.y + hy)]
          : [Qt.point(a.x + a.width, a.y + hy), Qt.point(a.x + a.width + grid.columnSpacing / 2, a.y + hy),
             Qt.point(a.x + a.width + grid.columnSpacing / 2, midY), Qt.point(b.x - grid.columnSpacing / 2, midY),
             Qt.point(b.x - grid.columnSpacing / 2, b.y + hy), Qt.point(b.x - 3 * root.u, b.y + hy)]
        readonly property bool pending: !!b && b.node.status === "pending"
        readonly property color ink: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, pending ? 0.14 : 0.28)
        function rounded(pts, r) {
          if (pts.length < 2) return ""
          var d = "M " + pts[0].x + " " + pts[0].y
          for (var i = 1; i < pts.length - 1; i++) {
            var p0 = pts[i - 1], p1 = pts[i], p2 = pts[i + 1]
            var l1 = Math.hypot(p1.x - p0.x, p1.y - p0.y), l2 = Math.hypot(p2.x - p1.x, p2.y - p1.y)
            var k = Math.min(r, l1 / 2, l2 / 2)
            d += " L " + (p1.x - (p1.x - p0.x) / l1 * k) + " " + (p1.y - (p1.y - p0.y) / l1 * k)
              + " Q " + p1.x + " " + p1.y + " " + (p1.x + (p2.x - p1.x) / l2 * k) + " " + (p1.y + (p2.y - p1.y) / l2 * k)
          }
          return d + " L " + pts[pts.length - 1].x + " " + pts[pts.length - 1].y
        }
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
          strokeColor: edge.ink
          strokeWidth: 1.25 * root.u
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathSvg { path: edge.rounded(edge.points, 12 * root.u) }
        }
        ShapePath {
          strokeColor: edge.ink
          strokeWidth: 1.25 * root.u
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathPolyline {
            path: edge.b ? [Qt.point(edge.b.x - 8 * root.u, edge.b.y + edge.hy - 4 * root.u), Qt.point(edge.b.x - 3 * root.u, edge.b.y + edge.hy),
                            Qt.point(edge.b.x - 8 * root.u, edge.b.y + edge.hy + 4 * root.u)] : []
          }
        }
      }
    }

    Grid {
      id: grid
      columns: root.cols
      columnSpacing: root.gap * root.u
      rowSpacing: root.gap * 0.8 * root.u
      move: Transition {
        enabled: !root.settling
        NumberAnimation { properties: "x,y"; duration: 260; easing.type: Easing.OutCubic }
      }
      add: Transition {
        enabled: !root.settling
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 260; easing.type: Easing.OutCubic }
        NumberAnimation { property: "scale"; from: 0.94; to: 1; duration: 320; easing.type: Easing.OutCubic }
      }
      Repeater {
        id: nodeRepeater
        model: CountModel { size: root.gridCount }
        delegate: PlanMapNode {
          required property int index
          node: root.nodes[index] || ({ kind: "step", title: "", status: "pending", detail: [], files: [] })
          u: root.u
          nodeWidth: root.nodeW
          showFiles: root.showFiles
          expanded: !!root.expanded[index]
          selected: root.cursor === index && root.activeFocus
          onTapped: { root.cursor = index; root.follow = false; root.forceActiveFocus(); root.toggleDetail(index) }
          onFileTapped: path => root.fileRequested(root.sid, path, 0)
        }
      }
    }
    PlanMapNode {
      id: outsideCard
      readonly property int index: root.nodes.length - 1
      visible: root.hasOutside
      x: (grid.width - width) / 2
      y: grid.height + root.gap * 1.1 * root.u
      node: root.hasOutside ? root.nodes[index] : ({ kind: "outside", title: "", status: "outside", detail: [], files: [] })
      u: root.u
      nodeWidth: Math.min(grid.width / root.u, root.nodeW * 2 + root.gap)
      showFiles: root.showFiles
      expanded: !!root.expanded[index]
      selected: root.cursor === index && root.activeFocus
      opacity: visible ? 1 : 0
      Behavior on y { enabled: !root.settling; NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
      onTapped: { root.cursor = index; root.follow = false; root.forceActiveFocus(); root.toggleDetail(index) }
      onFileTapped: path => root.fileRequested(root.sid, path, 0)
    }
  }

  Item {
    id: freeze
    property real fx
    property real fy
    anchors.fill: parent
    opacity: 0
    visible: opacity > 0
    Rectangle { anchors.fill: parent; color: root.ground }
    ShaderEffectSource {
      id: shot
      sourceItem: world
      live: false
      x: world.x - freeze.fx; y: world.y - freeze.fy
      width: root.width; height: root.height
      textureSize: Qt.size(Math.ceil(root.width * Screen.devicePixelRatio), Math.ceil(root.height * Screen.devicePixelRatio))
    }
  }
  Rectangle {
    anchors { left: parent.left; right: parent.right; top: parent.top }
    height: header.height + 40
    gradient: Gradient {
      GradientStop { position: 0; color: root.ground }
      GradientStop { position: 0.72; color: root.ground }
      GradientStop { position: 1; color: Qt.rgba(root.ground.r, root.ground.g, root.ground.b, 0) }
    }
  }
  Column {
    id: header
    visible: !root.empty
    x: 32; y: 22
    width: Math.min(parent.width - 64, 820)
    spacing: 6
    Row {
      spacing: 10
      Text {
        text: root.doc.found ? root.doc.title : root.plan ? root.plan : "This session"
        color: Theme.fg; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize + 4; font.weight: 600
      }
      Text {
        anchors.baseline: parent.children[0].baseline
        visible: root.totalSteps > 0
        text: root.doneSteps + " of " + root.totalSteps + " steps"
        color: Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      }
    }
    Text {
      width: parent.width
      visible: text.length > 0
      text: root.doc.found ? root.doc.goal : ""
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      maximumLineCount: 4
      elide: Text.ElideRight
      color: Theme.fg_secondary; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      lineHeight: 1.2
    }
  }
  Column {
    anchors.centerIn: parent
    visible: root.empty
    spacing: 14
    Text {
      anchors.horizontalCenter: parent.horizontalCenter
      text: root.plan ? "Couldn't find the plan \"" + root.plan + "\" yet" : "This session has no plan and hasn't changed any files"
      color: Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize
    }
    Text {
      anchors.horizontalCenter: parent.horizontalCenter
      visible: root.mapped.length > 0
      text: "Sessions with a map"
      color: Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 3; font.letterSpacing: 0.8; font.weight: 600
    }
    Repeater {
      model: root.mapped
      delegate: Rectangle {
        required property var modelData
        required property int index
        readonly property bool current: root.cursor === index && root.activeFocus
        anchors.horizontalCenter: parent.horizontalCenter
        width: 420; height: 52
        radius: 12
        color: current || pick.hovered ? Theme.surface1 : "transparent"
        border.width: 1
        border.color: current ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.55) : Theme.hairline
        Column {
          anchors { left: parent.left; leftMargin: 16; verticalCenter: parent.verticalCenter }
          spacing: 3
          Text { text: modelData.name; color: Theme.fg; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize; font.weight: 600 }
          Text { text: "plan " + modelData.plan + (modelData.status === "streaming" ? " · working" : ""); color: Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 3 }
        }
        HoverHandler { id: pick; cursorShape: Qt.PointingHandCursor }
        TapHandler { onTapped: root.sessionRequested(modelData.name) }
      }
    }
  }
  Rectangle {
    visible: !root.empty
    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
    height: 56
    gradient: Gradient {
      GradientStop { position: 0; color: Qt.rgba(root.ground.r, root.ground.g, root.ground.b, 0) }
      GradientStop { position: 0.6; color: root.ground }
    }
  }
  Text {
    visible: !root.empty
    anchors { left: parent.left; bottom: parent.bottom; margins: 18 }
    text: (root.deck ? "d-pad  step  ·  A  details  ·  drag or left pad  pan  ·  pinch  zoom  ·  double-tap  whole map"
                     : "hjkl  step  ·  enter  details  ·  drag or scroll  pan  ·  ctrl+scroll or +/-  zoom  ·  0 or double-click  whole map  ·  f  follow")
      + (!root.deck && root.follow ? " (on)" : "")
    color: Theme.fg_secondary; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - (root.deck ? 0 : 2)
    opacity: root.activeFocus ? 0.85 : 0.5
    Behavior on opacity { NumberAnimation { duration: 160 } }
  }
}
