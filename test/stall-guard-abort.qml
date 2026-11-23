import QtQuick
import Quickshell
import "."
ShellRoot {
  id: test
  property int phase: 0
  readonly property string stalled: "the model was silent for 45s, so the stall guard cancelled this turn"
  AgentdState { id: state; selectedSession: rail.selectedRaw; function send(message) { return true } }
  FloatingWindow { visible: true; width: 650; height: 800
    Rail { id: rail; anchors.fill: parent; agentd: state; scopeMode: "personal"; instanceName: "stall-proof" }
  }
  function visibleText(item) {
    if (!item || item.visible === false) return ""
    var text = typeof item.text === "string" ? item.text : ""
    for (var i = 0; item.children && i < item.children.length; i++) text += "\n" + visibleText(item.children[i])
    return text
  }
  Timer { interval: 200; repeat: true; running: true
    onTriggered: {
      if (test.phase === 0) state.onLine(JSON.stringify({type:"roster",sessions:[{id:"nixos",name:"nixos",cwd:"/tmp",status:"idle"}]}),0)
      else if (test.phase === 1) {
        rail.jumpToSession("nixos")
        state.onLine(JSON.stringify({type:"response",command:"get_entries",session:"nixos",data:{leafId:"other",entries:[
          {type:"message",id:"user",parentId:null,message:{role:"user",content:[{type:"text",text:"status?"}]}},
          {type:"custom",id:"mark",parentId:"user",customType:"stall-guard-abort",data:{seconds:45}},
          {type:"message",id:"stall",parentId:"mark",message:{role:"assistant",content:[],stopReason:"aborted"}},
          {type:"custom_message",id:"note",parentId:"stall",customType:"stall-guard",display:true,content:"The model stream went silent for 45s before producing anything. It resends automatically at 19:02:18, after the provider's stall window."},
          {type:"message",id:"user1",parentId:"note",message:{role:"user",content:[{type:"text",text:"status again?"}]}},
          {type:"custom",id:"mark1",parentId:"user1",customType:"stall-guard-abort",data:{seconds:45}},
          {type:"message",id:"stall1",parentId:"mark1",message:{role:"assistant",content:[],stopReason:"aborted"}},
          {type:"message",id:"user2",parentId:"stall1",message:{role:"user",content:[{type:"text",text:"again"}]}},
          {type:"message",id:"user3",parentId:"user2",message:{role:"user",content:[{type:"text",text:"once more"}]}},
          {type:"message",id:"held",parentId:"user3",message:{role:"assistant",content:[],stopReason:"error",errorMessage:"Anthropic stream stalled: no message_start after 90s (timed out)"}},
          {type:"message",id:"ok",parentId:"held",message:{role:"assistant",content:[{type:"text",text:"answered after the retry"}],stopReason:"stop"}},
          {type:"message",id:"user4",parentId:"ok",message:{role:"user",content:[{type:"text",text:"and again"}]}},
          {type:"message",id:"failed",parentId:"user4",message:{role:"assistant",content:[],stopReason:"error",errorMessage:"Anthropic stream stalled: no message_start after 90s (timed out)"}},
          {type:"message",id:"user5",parentId:"failed",message:{role:"user",content:[{type:"text",text:"last"}]}},
          {type:"message",id:"other",parentId:"user5",message:{role:"assistant",content:[],stopReason:"aborted"}}
        ]}}),0)
      } else if (test.phase === 4) {
        var text = test.visibleText(rail)
        if (text.indexOf(test.stalled) < 0) throw new Error("stall-guard abort is not named as a stall")
        if (text.indexOf("the model was silent for 45s; resending automatically at 19:02:18") < 0) throw new Error("a stall that resends itself does not say when")
        if (text.indexOf("It resends automatically") >= 0) throw new Error("the resend notice was not folded into the stall line")
        if (text.split(test.stalled).length !== 2) throw new Error("only the stall with no automatic resend should read as an error")
        if (text.indexOf("the model stream never started; retried automatically") < 0) throw new Error("a retried ping-only stall still reads as an error")
        if (text.split("Anthropic stream stalled").length !== 2) throw new Error("only the stall pi gave up on should show the raw error")
        if (text.split("aborted externally").length !== 2) throw new Error("only the unmarked abort should read as external")
        console.log("PASS: stall-guard abort is named; an unmarked abort still reads as external")
        Qt.quit()
      }
      test.phase++
    }
  }
}
