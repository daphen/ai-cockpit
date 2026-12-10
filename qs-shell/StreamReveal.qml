import QtQuick

// Upstream often delivers a whole message in one burst, so content that arrives while
// the rail is watching types in at a reading pace instead of popping in; history and
// content you scroll back to render instantly. `fade` fades in an item created that way.
QtObject {
  id: root
  property string full: ""
  property bool live: false
  property real arrivedAt: 0
  property bool snapOnEnd: false
  // Waits, blank, before it starts typing while a block above it types; once started it never blanks.
  property bool hold: false
  property bool started: false
  readonly property bool active: started && revealing
  property Item fade: null
  property int shown: 0
  property int _painted: 0
  property bool typingOn: false
  readonly property bool revealing: live || shown < full.length
  property string text: ""
  property NumberAnimation typing: NumberAnimation { target: root; property: "shown" }
  property NumberAnimation fadeIn: NumberAnimation {
    target: root.fade; property: "opacity"; from: 0; to: 1; duration: 220; easing.type: Easing.BezierSpline; easing.bezierCurve: [0.23, 1, 0.32, 1, 1, 1]
  }
  function sync() {
    var wasRunning = typing.running
    if (typingOn && hold && !started) {
      typing.stop(); shown = 0; _painted = 0
    } else if (typingOn && !(snapOnEnd && !live) && full.length > shown) {
      started = true
      if (live && wasRunning && typing.to === full.length) return
      typing.stop()
      typing.from = shown; typing.to = full.length
      // Once the message is complete, the rest catches up fast so the next tool is not held behind it.
      var minLive = wasRunning ? 80 : 160
      typing.duration = live ? Math.max(minLive, Math.min(1200, (full.length - shown) * 4)) : Math.max(120, Math.min(300, (full.length - shown) * 2))
      typing.start()
    } else {
      typing.stop()
      shown = full.length
    }
    paint()
  }
  // Prose with unbalanced markers would flash raw `**`/`` ` `` until the closer typed in.
  property bool markdown: false
  // Whole words appear at once, so the text re-lays out per word rather than per frame;
  // a live tail that stops mid-stream (e.g. before a tool call) shows once deltas pause.
  property bool settled: false
  property Timer settle: Timer { interval: 150; onTriggered: { root.settled = true; root.paint() } }
  function paint() {
    if (shown >= full.length && !live) { _painted = full.length; text = full; return }
    if (shown === 0 || full.length < _painted) _painted = 0
    var cut = Math.min(shown, full.length)
    if (cut < full.length || !settled) {
      var space = full.slice(Math.max(0, cut - 24), cut + 1).search(/\s\S*$/)
      if (space >= 0) cut = Math.max(0, cut - 24) + space
    }
    // Never pull visible text backward when a new delta clears `settled` mid-word.
    if (cut < _painted) cut = Math.min(_painted, full.length)
    _painted = cut
    var t = full.slice(0, cut)
    text = markdown ? balance(t) : t
  }
  function balance(t) {
    if ((t.match(/```/g) || []).length % 2) return t
    var prose = t.replace(/```[\s\S]*?```/g, "")
    var tick = (prose.match(/`/g) || []).length % 2
    var bold = (prose.replace(/`[^`]*(`|$)/g, "").match(/\*\*/g) || []).length % 2
    t = t.replace(/\[([^\]]*)\]\([^)]*$/, "$1").replace(/\[([^\]]*)$/, "$1")
    return t + (tick ? "`" : "") + (bold ? "**" : "")
  }
  onShownChanged: paint()
  onFullChanged: { settled = false; if (live) settle.restart(); sync() }
  onLiveChanged: sync()
  onHoldChanged: sync()
  Component.onCompleted: {
    typingOn = live || (arrivedAt > 0 && Date.now() - arrivedAt < 3000)
    if (typingOn) shown = 0
    sync()
    if (fade && typingOn) fadeIn.start()
  }
}
