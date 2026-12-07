import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  property string opened: ""
  AgentdState { id: state; selectedSession: rail.selectedRaw; function send(message) { return true } }
  FloatingWindow {
    visible: true; width: 720; height: 700
    Rail {
      id: rail; anchors.fill: parent; agentd: state; scopeMode: "personal"; instanceName: "follow-glide-test"; focused: true
      onRequestFocus: forceActiveFocus()
      function openFileRef(path) { test.opened = String(path) }
      TestEvent { id: input }
    }
  }
  TestCase { id: gui; when: false }
  function check(value,message) { if (!value) throw new Error(message) }
  function find(item,predicate) {
    if (!item || !item.visible) return null
    if (predicate(item)) return item
    for (var child of item.children || []) { var match = find(child,predicate); if (match) return match }
    return null
  }
  function named(prefix) { return find(rail,item => String(item.objectName || "").indexOf(prefix) === 0) }
  function key(k, m) { gui.wait(20); input.keyClick(k, m || Qt.NoModifier, 0) }
  function event(message) { state.onLine(JSON.stringify(Object.assign({session:"worker"},message)),0) }
  property var log: []
  function view() { return find(rail, i => i.objectName === "feedView") }
  function msgs(n) {
    var e = [], parent = null
    for (var k = 0; k < n; k++) { e.push({type:"message",id:"m"+k,parentId:parent,message:{role:k%2?"assistant":"user",content:[{type:"text",text:"Message number " + k + " with a little text"}]}}); parent = "m"+k }
    return {type:"response",command:"get_entries",data:{leafId:parent,entries:e}}
  }
  function update(ev) { event({type:"message_update", message:{role:"assistant", model:"m"}, assistantMessageEvent: ev}) }
  FrameAnimation { running: test.phase >= 3 && test.phase < 12; onTriggered: {
    var v = test.view(); if (!v || v.count < 1) return
    var it = v.itemAtIndex(0); var top = it ? it.mapToItem(v, 0, 0).y : -1
    var last = v.itemAtIndex(v.count-1); var bot = last ? last.mapToItem(v, 0, last.height).y : -1
    test.log.push([test.phase, v.count, Math.round(v.contentY), Math.round(v.originY), Math.round(v.topMargin), Math.round(v.contentHeight), Math.round(top), Math.round(bot), v.moving?"M":"-", v.flicking?"F":"-", Math.round(v.verticalVelocity)].join(","))
  } }
  Timer {
    interval: 400; repeat: true; running: true
    onTriggered: {
      var p = phase++
      if (p === 0) {
        event({type:"roster",sessions:[{id:"worker",name:"worker",cwd:"/tmp",status:"idle"}]})
        rail.jumpToSession("worker")
        event(msgs(2))
      } else if (p === 4) {
        event({type:"message_start", message:{role:"user",content:[{type:"text",text:"A new question from me"}]}})
        event({type:"message_end", message:{role:"user",content:[{type:"text",text:"A new question from me"}]}})
        event({type:"agent_start"}); event({type:"message_start", message:{role:"assistant",content:[]}})
        update({type:"text_start", contentIndex:0})
      } else if (p >= 5 && p < 9) {
        update({type:"text_delta", contentIndex:0, delta:"Some reply words that wrap a bit. "})
      } else if (p === 12) {
        var after = test.log.filter(x => +x.split(",")[0] >= 5), ends = after.map(x => +x.split(",")[7])
        check(after.length > 10, "setup: too few frames " + after.length)
        var drift = Math.max(...ends) - Math.min(...ends)
        check(drift <= 6, "a short feed should keep its newest message at the bottom, but it moved " + drift + "px: " + ends.join(" "))
        console.log("PASS: a short feed stays pinned to the bottom as messages arrive (drift " + drift + "px)")
        Qt.quit()
      }
    }
  }
}
