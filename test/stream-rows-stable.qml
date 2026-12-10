import QtQuick
import Quickshell
import "."

ShellRoot {
  id: test
  property int phase: 0
  property int waits: 0
  property var summary: null
  readonly property int tools: 5

  AgentdState { id: state; selectedSession: rail.selectedRaw; function send(message) { return true } }
  FloatingWindow {
    visible: true; width: 720; height: 800
    Rail { id: rail; anchors.fill: parent; agentd: state; scopeMode: "personal"; instanceName: "stream-rows-test"; focused: true }
  }
  function check(value, message) { if (!value) throw new Error(message) }
  function event(message) { state.onLine(JSON.stringify(message), 0) }
  function find(item, predicate) {
    if (!item || !item.visible) return null
    if (predicate(item)) return item
    for (var child of item.children || []) { var match = find(child, predicate); if (match) return match }
    return null
  }
  function count() { var n = find(test.summary, x => x.digits !== undefined && x.value !== undefined); return n ? n.value : -1 }
  function tool(n) {
    event({type:"tool_execution_start",session:"worker",toolCallId:"bash-" + n,toolName:"bash",args:{command:"echo " + n}})
  }

  Timer {
    interval: 200; repeat: true; running: true
    onTriggered: {
      if (test.phase === 0) test.event({type:"roster",sessions:[{id:"worker",name:"worker",cwd:"/tmp",status:"streaming"}]})
      else if (test.phase === 1) {
        rail.jumpToSession("worker")
        test.event({type:"response",command:"get_entries",session:"worker",data:{entries:[]}})
        test.event({type:"prompt_accepted",session:"worker",message:"Run the tools"})
      } else if (test.phase === 2) test.tool(1)
      else if (test.phase === 3) {
        test.summary = find(rail, x => String(x.objectName).indexOf("work-summary:") === 0)
        if (!test.summary && ++test.waits < 12) return
        test.check(test.summary && count() === 1, "the first tool never showed in a work summary")
        test.tool(2)
      } else if (test.phase >= 4 && test.phase <= 6) test.tool(test.phase - 1)
      else if (test.phase === 8) {
        var now = find(rail, x => String(x.objectName).indexOf("work-summary:") === 0)
        test.check(now === test.summary, "the work summary was rebuilt as tool calls arrived")
        test.check(count() === test.tools, "the summary counted " + count() + " of " + test.tools + " tool calls")
        test.check(rail.probeActCreates === 0, "a closed card created " + rail.probeActCreates + " tool rows")
        console.log("PASS: new tool calls count into the same summary line without creating rows")
        Qt.quit()
      }
      test.phase++
    }
  }
}
