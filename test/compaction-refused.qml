import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  AgentdState { id: state; selectedSession: "worker"; function send(message) { return true } }
  function event(message) { state.onLine(JSON.stringify(message), 0) }
  function rows() { return (state.feeds["worker"] || []).filter(r => /compact/.test(String(r.text || ""))) }
  function fail(message) { console.error("Error: " + message); Qt.exit(1) }
  Timer {
    interval: 100; running: true
    onTriggered: {
      test.event({type:"roster",sessions:[{id:"worker",name:"worker",cwd:"/tmp",status:"streaming"}]})
      test.event({type:"response",command:"get_entries",session:"worker",data:{entries:[]}})
      test.event({type:"compaction_start",session:"worker",reason:"threshold"})
      // policy-reset answers this refusal with a plain compaction when the run settles.
      test.event({type:"compaction_end",session:"worker",errorMessage:"Auto-compaction failed: Summarization failed: This request was blocked as it seems to violate our Usage Policy."})
      var during = test.rows()
      if (during.length !== 1 || during[0].tool === "error" || /failed/.test(during[0].text)) return test.fail("a refused summary reads as a failure: " + JSON.stringify(during))
      test.event({type:"agent_end",session:"worker",messages:[]})
      if (test.rows().length) return test.fail("the refused-summary note outlived the run: " + JSON.stringify(test.rows()))
      test.event({type:"compaction_end",session:"worker",errorMessage:"Summarization failed: network down"})
      if (!test.rows().some(r => r.tool === "error")) return test.fail("other compaction failures must stay errors")
      console.log("PASS: a usage-filter refusal of the compaction summary is noted until the fallback runs; other failures stay errors")
      Qt.quit()
    }
  }
}
