import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import QsLib

Item {
  id: lane
  property var agentd
  property string sid: ""
  property string cwd: ""
  property string plan: ""
  property bool remote: false
  property bool titled: false
  property bool focused: false
  property int cursor: -1
  property int cols: 1
  property real nodeW: 300
  property real gap: 72
  signal nodeTapped(int index)
  signal fileRequested(string path)
  signal titleTapped()

  property var doc: ({ found: false })
  property string problem: ""
  property bool loaded: false
  property var expanded: ({})

  // Planless sessions get a drafted map: the last three tasks and the blocks that make up each.
  // A plan untouched for 3 days is finished or abandoned; the session's recent work is the better map.
  readonly property bool adhoc: !plan || (doc.found === true && Date.now() / 1000 - Number(doc.touched || 0) > 3 * 86400)
  property var tasks: []
  property string taskError: ""
  property int taskCur: -1
  readonly property int taskIndex: tasks.length ? (taskCur < 0 ? tasks.length - 1 : Math.min(taskCur, tasks.length - 1)) : -1
  readonly property var task: taskIndex >= 0 ? tasks[taskIndex] : null
  readonly property bool drafting: drafter.running
  onAdhocChanged: if (adhoc && visible) draft()
  readonly property var shownDoc: !adhoc ? doc : !task ? { found: false, changes: doc.changes || {} } : {
    found: true, title: task.title, goal: task.goal, loose: [], outside: [], changes: doc.changes || {},
    steps: task.blocks.map(b => ({ title: b.title, planned: true, status: b.status, detail: b.detail,
      files: b.files.map(f => ({ path: f, status: b.status === "done" ? "done" : "pending" })) }))
  }
  FileView {
    id: taskFile
    path: lane.adhoc && lane.sid ? Quickshell.env("HOME") + "/.cache/cockpit/task-maps/" + lane.sid.replace(/[^A-Za-z0-9._-]/g, "_") + ".json" : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var next = null
      try { next = JSON.parse(text()) } catch (_) {}
      if (!next) return
      lane.tasks = next.tasks || []
      lane.taskError = next.error || ""
    }
  }
  function _turns() {
    var turns = [], strip = p => cwd && p.indexOf(cwd + "/") === 0 ? p.slice(cwd.length + 1) : p
    var take = function(item) {
      if (!turns.length) return
      var t = turns[turns.length - 1]
      if (item.kind === "edit" && item.path && !item.failed && t.files.indexOf(strip(String(item.path))) < 0) t.files.push(strip(String(item.path)))
      else if (item.kind === "text" && String(item.text || "").trim()) t.said = String(item.text).trim().slice(-300)
    }
    for (var item of agentd.feeds[sid] || []) {
      if (item.kind === "user" && String(item.text || "").trim()) turns.push({ ask: String(item.text).trim().slice(0, 500), said: "", files: [] })
      else if (item.kind === "turn") for (var inner of item.items || []) take(inner)
      else take(item)
    }
    return turns
  }
  function draft() {
    if (!adhoc || !agentd || !sid || drafter.running) return
    var turns = _turns()
    if (!turns.length) return
    drafter.input = JSON.stringify({ sid: sid, turns: turns.slice(-60) })
    drafter.running = true
  }
  Process {
    id: drafter
    property string input: ""
    command: ["python3", Qt.resolvedUrl("task-map.py").toString().replace(/^file:\/\//, "")]
    stdinEnabled: true
    onStarted: { write(input); stdinEnabled = false }
    // The script replaces the file by rename, which the watcher misses.
    onExited: { stdinEnabled = true; taskFile.reload() }
  }
  function toggleDetail(i) {
    var e = Object.assign({}, expanded)
    e[i] = !e[i]
    expanded = e
  }

  function _scanTouched() {
    if (!agentd || !sid) return ""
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
  // Hidden cached maps skip the feed scan, which would otherwise run on every streamed token.
  property string touchedKey: ""
  Connections {
    target: lane.agentd
    enabled: lane.visible
    function onFeedGenChanged() {
      lane.touchedKey = lane._scanTouched()
      if (!lane.tasks.length && !lane.taskError) lane.draft()
    }
    function onSessionSettled(settled) { if (settled === lane.sid) { lane.refresh(); lane.draft() } }
  }
  onVisibleChanged: if (visible) { touchedKey = _scanTouched(); refresh(); draft() }
  onCwdChanged: touchedKey = _scanTouched()
  readonly property var touched: touchedKey ? touchedKey.split("\n") : []

  function _same(a, b) { return a === b || a.endsWith("/" + b) || b.endsWith("/" + a) }
  function _changeOf(path) {
    var changes = shownDoc.changes || {}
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
    var doc = shownDoc, out = [], live = adhoc && task ? [] : touched.slice(), number = 0
    var claim = function(file) {
      var hit = live.findIndex(p => lane._same(p, file.path))
      if (hit < 0) return lane._withChange(file)
      live.splice(hit, 1)
      return lane._withChange(Object.assign({}, file, { status: file.status === "done" ? "done" : "touched" }))
    }
    var make = function(kind, title, status, detail, files) {
      return { kind: kind, title: title, status: status, detail: detail, files: files, change: lane._stepChange(files),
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
    var outside = (doc.outside || []).map(claim).concat(live.map(p => lane._withChange({ path: p, status: "touched" })))
    if (outside.length) out.push(make("outside", doc.found ? "Outside the plan" : "Changed in this session",
      doc.found ? "outside" : (agentd && agentd.isBusy(sid) ? "active" : "done"), [], outside))
    return out
  }
  readonly property bool hasOutside: nodes.length > 0 && nodes[nodes.length - 1].kind === "outside"
  readonly property int gridCount: nodes.length - (hasOutside ? 1 : 0)
  readonly property bool empty: loaded && !nodes.length
  readonly property int flowCount: nodes.filter(n => n.kind === "step" || n.kind === "context").length
  readonly property int activeIndex: nodes.findIndex(n => n.status === "active")
  readonly property int doneSteps: nodes.filter(n => n.kind === "step" && n.status === "done").length
  readonly property int totalSteps: nodes.filter(n => n.kind === "step").length
  function nodeItem(i) { return i < gridCount ? nodeRepeater.itemAt(i) : hasOutside ? outsideCard : null }

  readonly property string vaultDir: Quickshell.env("HOME") + "/personal/notes/storage/plans/"
  function refresh() { reload.restart() }
  Timer {
    id: reload
    interval: 150
    onTriggered: {
      if (!lane.cwd) { lane.loaded = true; return }
      if (runner.running) { restart(); return }
      runner.command = ["python3", Qt.resolvedUrl("plan-map.py").toString().replace(/^file:\/\//, ""),
        JSON.stringify({ cwd: lane.cwd, plan: lane.plan, remote: lane.remote })]
      runner.running = true
    }
  }
  Process {
    id: runner
    stdout: StdioCollector {
      onStreamFinished: {
        var next = null
        try { next = JSON.parse(text) } catch (_) {}
        lane.problem = !next ? "couldn't read the map" : next.error || ""
        if (next && !next.stale) lane.doc = next
        lane.loaded = true
      }
    }
    onExited: (code, status) => {
      if (code === 0) return
      lane.problem = "couldn't read the map"
      lane.loaded = true
    }
  }
  Component.onCompleted: { touchedKey = _scanTouched(); refresh(); draft() }
  Repeater {
    model: lane.plan && !lane.remote ? [lane.vaultDir + lane.plan, lane.cwd + "/.plans/" + lane.plan]
      .reduce((all, base) => all.concat([base + ".md", base + ".progress.json"]), []) : []
    delegate: Item {
      required property string modelData
      FileView { path: modelData; watchChanges: true; printErrors: false; onFileChanged: lane.refresh(); onLoaded: lane.refresh() }
    }
  }
  Timer { interval: 4000; repeat: true; running: lane.remote && lane.visible && !!lane.plan; onTriggered: lane.refresh() }

  width: Math.max(grid.width, titled ? title.implicitWidth : 0)
  height: body.y + (hasOutside ? outsideCard.y + outsideCard.height : grid.height)

  Column {
    id: title
    visible: lane.titled
    spacing: 4
    Row {
      spacing: 10
      Text {
        text: lane.sid
        color: Theme.fg; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize + 4; font.weight: 600
      }
      Text {
        anchors.baseline: parent.children[0].baseline
        text: (lane.doc.found ? lane.doc.title : lane.plan) + (lane.totalSteps > 0 ? "  ·  " + lane.doneSteps + " of " + lane.totalSteps + " steps" : "")
          + (lane.problem ? "  ·  out of date: " + lane.problem : lane.empty ? "  ·  no map yet" : "")
        color: lane.problem ? Theme.yellow : Theme.fg_muted; font.family: Theme.fontFamily; font.pixelSize: Theme.fontSize - 1
      }
    }
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: lane.titleTapped() }
  }

  Item {
    id: body
    y: lane.titled ? title.height + 22 : 0
    width: grid.width
    height: lane.hasOutside ? outsideCard.y + outsideCard.height : grid.height

    Repeater {
      model: CountModel { size: Math.max(0, lane.flowCount - 1) }
      delegate: Shape {
        id: edge
        required property int index
        readonly property Item a: { nodeRepeater.count; return lane.nodeItem(index) }
        readonly property Item b: { nodeRepeater.count; return lane.nodeItem(index + 1) }
        readonly property real hy: 27
        readonly property bool wraps: !!a && !!b && b.y > a.y + 1
        readonly property real midY: b ? b.y - grid.rowSpacing / 2 : 0
        readonly property var points: !a || !b ? [] : !wraps
          ? [Qt.point(a.x + a.width, a.y + hy), Qt.point(b.x - 3, b.y + hy)]
          : [Qt.point(a.x + a.width, a.y + hy), Qt.point(a.x + a.width + grid.columnSpacing / 2, a.y + hy),
             Qt.point(a.x + a.width + grid.columnSpacing / 2, midY), Qt.point(b.x - grid.columnSpacing / 2, midY),
             Qt.point(b.x - grid.columnSpacing / 2, b.y + hy), Qt.point(b.x - 3, b.y + hy)]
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
          strokeWidth: 1.25
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathSvg { path: edge.rounded(edge.points, 12) }
        }
        ShapePath {
          strokeColor: edge.ink
          strokeWidth: 1.25
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathPolyline {
            path: edge.b ? [Qt.point(edge.b.x - 8, edge.b.y + edge.hy - 4), Qt.point(edge.b.x - 3, edge.b.y + edge.hy),
                            Qt.point(edge.b.x - 8, edge.b.y + edge.hy + 4)] : []
          }
        }
      }
    }

    Grid {
      id: grid
      columns: lane.cols
      columnSpacing: lane.gap
      rowSpacing: lane.gap * 0.8
      move: Transition {
        NumberAnimation { properties: "x,y"; duration: 260; easing.type: Easing.OutCubic }
      }
      add: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 260; easing.type: Easing.OutCubic }
        NumberAnimation { property: "scale"; from: 0.94; to: 1; duration: 320; easing.type: Easing.OutCubic }
      }
      Repeater {
        id: nodeRepeater
        model: CountModel { size: lane.gridCount }
        delegate: PlanMapNode {
          required property int index
          node: lane.nodes[index] || ({ kind: "step", title: "", status: "pending", detail: [], files: [] })
          nodeWidth: lane.nodeW
          expanded: !!lane.expanded[index]
          selected: lane.cursor === index && lane.focused
          onTapped: lane.nodeTapped(index)
          onFileTapped: path => lane.fileRequested(path)
        }
      }
    }
    PlanMapNode {
      id: outsideCard
      readonly property int index: lane.nodes.length - 1
      visible: lane.hasOutside
      x: (grid.width - width) / 2
      y: grid.height + lane.gap * 1.1
      node: lane.hasOutside ? lane.nodes[index] : ({ kind: "outside", title: "", status: "outside", detail: [], files: [] })
      nodeWidth: Math.min(grid.width, lane.nodeW * 2 + lane.gap)
      expanded: !!lane.expanded[index]
      selected: lane.cursor === index && lane.focused
      opacity: visible ? 1 : 0
      Behavior on y { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
      onTapped: lane.nodeTapped(index)
      onFileTapped: path => lane.fileRequested(path)
    }
  }
}
