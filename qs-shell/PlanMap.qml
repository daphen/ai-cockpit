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

  property bool orchestrator: false
  readonly property var mapped: !agentd ? [] : agentd.sessions.filter(s => s.plan && s.name !== sid && s.id !== sid)
  readonly property var laneSessions: orchestrator ? mapped.map(s => ({ sid: s.name, cwd: String(s.cwd || ""), plan: String(s.plan) }))
    : [{ sid: sid, cwd: cwd, plan: plan }]
  property int laneCur: 0
  readonly property Item lane: { laneRepeater.count; return laneRepeater.itemAt(Math.max(0, Math.min(laneCur, laneRepeater.count - 1))) }
  readonly property var doc: lane ? lane.shownDoc : ({ found: false })
  readonly property bool taskMode: !orchestrator && !!lane && lane.adhoc
  readonly property var tasks: taskMode ? lane.tasks : []
  function switchTask(delta) {
    if (tasks.length < 2) return
    var next = Math.max(0, Math.min(tasks.length - 1, lane.taskIndex + delta))
    lane.taskCur = next === tasks.length - 1 ? -1 : next
    lane.expanded = ({})
    cursor = 0
    userTouched = false
    rehomeSoon.restart()
  }
  readonly property string problem: lane ? lane.problem : ""
  readonly property var nodes: lane ? lane.nodes : []
  readonly property bool hasOutside: !!lane && lane.hasOutside
  readonly property int gridCount: lane ? lane.gridCount : 0
  readonly property bool empty: orchestrator ? mapped.length === 0 : !!lane && lane.empty
  readonly property int activeIndex: lane && !orchestrator ? lane.activeIndex : -1
  readonly property int doneSteps: lane ? lane.doneSteps : 0
  readonly property int totalSteps: lane ? lane.totalSteps : 0

  readonly property real nodeW: 300
  readonly property real gap: 72
  readonly property real topRoom: header.height + 28
  readonly property int cols: Math.max(1, Math.min(4, Math.floor((width - 96 + gap) / (nodeW + gap))))
  readonly property real minZoom: 0.3
  readonly property real maxZoom: 2.2
  readonly property bool deck: Quickshell.env("COCKPIT_DECK") === "1"

  property real camX: 48
  property real camY: topRoom
  property real zoom: 1
  property real sx: 48
  property real sy: topRoom
  property bool springing: false
  onCamXChanged: springing = true
  onCamYChanged: springing = true
  property real svx: 0
  property real svy: 0
  property bool follow: true
  property int cursor: 0

  function _clampZoom(z) { return Math.max(minZoom, Math.min(maxZoom, z)) }
  function stopMotion() { glide.stop() }
  function panBy(dx, dy) {
    var w = world.width * zoom, h = world.height * zoom, keep = 160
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
  property bool wholeMap: false
  function userMoved() { follow = false; userTouched = true; wholeMap = false; stopMotion() }
  function home() {
    if (!world.width) return
    var w = world.width, z = _clampZoom(Math.min(1, (width - 64) / w))
    glideTo((width - w * z) / 2, topRoom + 8, z)
  }
  function rehome() {
    if (userTouched || !_placed) return
    if (!orchestrator && follow && activeIndex >= 0) centerOn(activeIndex, 1)
    else home()
  }
  Timer { id: rehomeSoon; interval: 120; onTriggered: root.rehome() }
  onWidthChanged: rehomeSoon.restart()
  onHeightChanged: rehomeSoon.restart()
  onTopRoomChanged: rehomeSoon.restart()
  function glideTo(x, y, z) {
    glide.stop()
    if (Math.abs(z - zoom) < 0.001) { camX = x; camY = y; if (settling.running) snap(); return }
    gx.to = x; gy.to = y; gz.to = z
    glide.start()
    if (settling.running) snap()
  }
  function snap() { glide.complete(); sx = camX; sy = camY; svx = 0; svy = 0; springing = false }
  // Layout keeps settling just after the first placement; re-centering then must jump, not slide.
  Timer { id: settling; interval: 500 }
  function nodeItem(i) { return lane ? lane.nodeItem(i) : null }
  function centerOn(i, z) {
    var item = nodeItem(i)
    if (!item) return
    var p = item.mapToItem(world, 0, 0)
    var target = z === undefined ? Math.max(zoom, 0.8) : z, k = target
    var x = width / 2 - (p.x + item.width / 2) * k
    var y = topRoom + Math.max(24, (height - topRoom) / 2 - item.height * k / 2) - p.y * k
    if (item.height * k > height - topRoom - 48) y = topRoom + 24 - p.y * k
    glideTo(x, y, target)
  }
  function overview() {
    if (!world.width) return
    var w = world.width, h = world.height
    var z = _clampZoom(Math.min(1, (width - 96) / w, (height - topRoom - 72) / h))
    glideTo((width - w * z) / 2, topRoom + 8, z)
  }
  function moveCursor(delta) {
    if (!nodes.length && !orchestrator) return
    userTouched = true
    follow = false
    var next = cursor + delta
    if (next < 0 && laneCur > 0) { laneCur--; cursor = Math.max(0, nodes.length - 1) }
    else if (next > nodes.length - 1 && laneCur < laneRepeater.count - 1) { laneCur++; cursor = 0 }
    else cursor = Math.max(0, Math.min(nodes.length - 1, next))
    centerOn(cursor)
  }
  function toggleDetail(i) { if (lane) lane.toggleDetail(i) }
  function zoomStep(f) {
    follow = false; userTouched = true
    var z = _clampZoom(zoom * f)
    glideTo(width / 2 - (width / 2 - camX) * z / zoom, height / 2 - (height / 2 - camY) * z / zoom, z)
  }
  // Deck left stick arrives as held F17-F20 (left, down, up, right); RT turns up/down into Shift zoom steps.
  property int stickX: 0
  property int stickY: 0
  onActiveFocusChanged: if (!activeFocus) { stickX = 0; stickY = 0 }
  FrameAnimation {
    running: root.stickX !== 0 || root.stickY !== 0
    onTriggered: root.panBy(-root.stickX * 900 * Math.min(frameTime, 0.05), root.stickY * 900 * Math.min(frameTime, 0.05))
  }
  Keys.onReleased: event => {
    if (event.isAutoRepeat) return
    if (event.key === Qt.Key_F17 || event.key === Qt.Key_F20) stickX = 0
    else if (event.key === Qt.Key_F18 || event.key === Qt.Key_F19) stickY = 0
  }

  onActiveIndexChanged: if (follow && activeIndex >= 0) { cursor = activeIndex; Qt.callLater(centerOn, activeIndex) }
  property bool _placed: false
  onNodesChanged: if (!_placed && nodes.length && width > 0) { _placed = true; placeTimer.start() }
  Timer {
    id: placeTimer
    interval: 60
    onTriggered: {
      if (root.activeIndex >= 0 && root.follow && !root.orchestrator) { root.cursor = root.activeIndex; root.centerOn(root.activeIndex, 1) }
      else { root.home(); root.cursor = Math.max(0, root.nodes.findIndex(n => n.kind === "step")) }
      root.snap()
      settling.start()
      root._shown = true
    }
  }
  property bool _shown: false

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
    if (k >= Qt.Key_F17 && k <= Qt.Key_F20) {
      if (shift) { if (!event.isAutoRepeat && (k === Qt.Key_F18 || k === Qt.Key_F19)) zoomStep(k === Qt.Key_F19 ? 1.25 : 0.8) }
      else if (!event.isAutoRepeat) {
        root.userMoved()
        if (k === Qt.Key_F17 || k === Qt.Key_F20) stickX = k === Qt.Key_F20 ? 1 : -1
        else stickY = k === Qt.Key_F19 ? 1 : -1
      }
      event.accepted = true
      return
    }
    if (k === Qt.Key_F8) {
      wholeMap = !wholeMap
      if (wholeMap) { follow = false; userTouched = true; overview() }
      else { follow = true; userTouched = false; if (activeIndex >= 0) { cursor = activeIndex; centerOn(activeIndex, 1) } else home() }
      event.accepted = true
      return
    }
    if (k === Qt.Key_BracketLeft || k === Qt.Key_BracketRight) { switchTask(k === Qt.Key_BracketLeft ? -1 : 1); event.accepted = true; return }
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
    else if (k === Qt.Key_Plus || k === Qt.Key_Equal) zoomStep(1.25)
    else if (k === Qt.Key_Minus) zoomStep(0.8)
    else if (k === Qt.Key_0) { follow = false; userTouched = true; overview() }
    else if (k === Qt.Key_F) { follow = true; userTouched = false; if (activeIndex >= 0) { cursor = activeIndex; centerOn(activeIndex) } }
    else if (k === Qt.Key_G && shift) { cursor = nodes.length - 1; centerOn(cursor) }
    else if (k === Qt.Key_G) { cursor = 0; centerOn(0) }
    else return
    event.accepted = true
  }

  Column {
    id: world
    x: glide.running ? root.camX : root.sx
    y: glide.running ? root.camY : root.sy
    opacity: root._shown ? 1 : 0
    scale: root.zoom
    transformOrigin: Item.TopLeft
    spacing: root.gap * 1.6
    onWidthChanged: rehomeSoon.restart()
    Repeater {
      id: laneRepeater
      model: root.laneSessions
      delegate: PlanMapLane {
        required property var modelData
        required property int index
        agentd: root.agentd
        sid: modelData.sid
        cwd: modelData.cwd
        plan: modelData.plan
        remote: root.remote
        titled: root.orchestrator
        focused: root.activeFocus
        cursor: root.laneCur === index ? root.cursor : -1
        cols: root.cols
        nodeW: root.nodeW
        gap: root.gap
        onNodeTapped: i => { root.laneCur = index; root.cursor = i; root.follow = false; root.forceActiveFocus(); toggleDetail(i) }
        onFileRequested: path => root.fileRequested(sid, path, 0)
        onTitleTapped: root.sessionRequested(sid)
      }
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
      visible: root.tasks.length > 1
      spacing: 8
      bottomPadding: 6
      Repeater {
        model: root.tasks
        delegate: Rectangle {
          required property var modelData
          required property int index
          readonly property bool current: root.lane && root.lane.taskIndex === index
          width: chip.implicitWidth + 24; height: 26; radius: 13
          color: current ? Theme.surface1 : chipHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04) : "transparent"
          border.width: 1
          border.color: current ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.4) : Theme.hairline
          Text {
            id: chip
            anchors.centerIn: parent
            width: Math.min(implicitWidth, 240)
            elide: Text.ElideRight
            text: modelData.title + (modelData.status === "active" ? "  ·  working" : "")
            color: current ? Theme.fg : Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 2
          }
          HoverHandler { id: chipHover; cursorShape: Qt.PointingHandCursor }
          TapHandler { onTapped: root.switchTask(index - root.lane.taskIndex) }
        }
      }
    }
    Row {
      spacing: 10
      Text {
        text: root.orchestrator ? "Every session's map" : root.doc.found ? root.doc.title : root.plan ? root.plan : "This session"
        color: Theme.fg; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize + 4; font.weight: 600
      }
      Text {
        anchors.baseline: parent.children[0].baseline
        visible: root.orchestrator || root.totalSteps > 0
        text: root.orchestrator ? root.mapped.length + (root.mapped.length === 1 ? " session" : " sessions") : root.doneSteps + " of " + root.totalSteps + " steps"
        color: Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      }
      Text {
        anchors.baseline: parent.children[0].baseline
        visible: !root.orchestrator && root.problem !== ""
        text: "out of date: " + root.problem
        color: Theme.yellow; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      }
      Text {
        anchors.baseline: parent.children[0].baseline
        visible: root.taskMode && (root.tasks.length > 0 || root.lane.drafting || root.lane.taskError !== "")
        text: root.lane && root.lane.taskError ? root.lane.taskError : root.lane && root.lane.drafting ? "updating the draft…" : "drafted from the session"
        color: root.lane && root.lane.taskError ? Theme.yellow : Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      }
    }
    Text {
      width: parent.width
      visible: text.length > 0
      text: !root.orchestrator && root.doc.found ? root.doc.goal : ""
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
      text: root.orchestrator ? "No session has a map yet" : root.problem ? "Map unavailable: " + root.problem
        : root.taskMode && root.lane.drafting ? "Drafting a map of this session's tasks…"
        : root.plan ? "Couldn't find the plan \"" + root.plan + "\" yet" : "This session has no plan and hasn't changed any files"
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
    text: (root.deck ? "d-pad  step  ·  A  details  ·  left stick  pan  ·  RT + stick  zoom  ·  L3  whole map"
                     : "hjkl  step  ·  enter  details  ·  drag or scroll  pan  ·  ctrl+scroll or +/-  zoom  ·  0 or double-click  whole map  ·  f  follow")
      + (!root.deck && root.follow ? " (on)" : "") + (!root.deck && root.tasks.length > 1 ? "  ·  [ ]  task" : "")
    color: Theme.fg_secondary; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - (root.deck ? 0 : 2)
    opacity: root.activeFocus ? 0.85 : 0.5
    Behavior on opacity { NumberAnimation { duration: 160 } }
  }
}
