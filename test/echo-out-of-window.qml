import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  AgentdState { id: state; selectedSession: "worker"; function send(message) { return true } }
  function event(message) { state.onLine(JSON.stringify(message), 0) }
  function userRows(text) { return (state.feeds["worker"] || []).filter(r => r.kind === "user" && r.text === text) }
  function fail(message) { console.error("Error: " + message); Qt.exit(1) }
  function entries(trimmed) {
    var later = new Date(Date.now() + 1000).toISOString()
    var rows = [{type:"message",id:"a",parentId:null,timestamp:later,message:{role:"assistant",content:[{type:"text",text:"newer work"}],stopReason:"stop"}}]
    var data = {leafId:"a",entries:rows}
    if (trimmed) data.trimmedFrom = 700
    return {type:"response",command:"get_entries",session:"worker",data:data}
  }
  Timer {
    interval: 100; running: true
    onTriggered: {
      test.event({type:"roster",sessions:[{id:"worker",name:"worker",cwd:"/tmp",status:"streaming"}]})
      state.submit("worker", "old message")
      test.event(test.entries(false))
      if (test.userRows("old message").length !== 1) return test.fail("a send the transcript has not reached yet must stay visible")
      // A huge transcript is tailed; this window starts after the send, so the send is behind it.
      test.event(test.entries(true))
      if (test.userRows("old message").length) return test.fail("a send older than the transcript window stays pinned to the bottom: " + JSON.stringify(state.feeds["worker"]))
      console.log("PASS: a sent message older than the tailed transcript window leaves the bottom of the feed")
      Qt.quit()
    }
  }
}
