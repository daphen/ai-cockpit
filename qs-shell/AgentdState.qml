import QtQuick
import Quickshell
import Quickshell.Io
import QsLib

// Client for agentd's unix socket ($XDG_RUNTIME_DIR/agentd-<scope>.sock).
// On connect the daemon pushes {type:"roster",sessions:[...]}; it also streams
// per-session events (message_*/turn_*/agent_*) — feed wiring comes next.
// Commands go back as one-line JSON: {type:"prompt",session,text} (human, no `from`).
Item {
  id: root

  property string scope: "lovable"
  property string selectedSession: ""
  onSelectedSessionChanged: {
    for (var sid in feeds) if (sid !== selectedSession) _finishLiveText(sid)
  }
  property var configuredSockPaths: null
  property bool connected: false
  property var sessions: []      // merged roster across every scope, each tagged .scope
  property int gen: 0            // bumped on every roster push

  function cockpitEnv(name) {
    return Quickshell.env("COCKPIT_" + name) || Quickshell.env("HEIDR_" + name)
  }

  // One socket per scope. COCKPIT_AGENTD_SOCKS (comma-separated) shows the local
  // orchestrator and a tunneled lovbox side by side; COCKPIT_AGENTD_SOCK (singular)
  // still selects a single daemon. Order matters: on a name collision the EARLIER
  // socket wins, so list the local scope first to keep it addressable.
  function envSockPaths() {
    if (configuredSockPaths !== null) return configuredSockPaths
    var multi = String(cockpitEnv("AGENTD_SOCKS") || "").trim()
    if (multi) return multi.split(",").map(p => p.trim()).filter(p => p.length > 0)
    var one = cockpitEnv("AGENTD_SOCK")
    return [one || (Quickshell.env("XDG_RUNTIME_DIR") + "/agentd-" + root.scope + ".sock")]
  }
  property var sockPaths: envSockPaths()
  function attachSocket(path) {
    var p = String(path || "").trim()
    var prefix = Quickshell.env("XDG_RUNTIME_DIR") + "/agentd-lovbox-"
    if (!p.startsWith(prefix) || !p.endsWith(".sock") || p.indexOf(",") >= 0) return false
    if (sockPaths.indexOf(p) >= 0) return true
    sockPaths = sockPaths.concat([p])
    settled = false
    return true
  }
  property var _rosters: ({})
  property var _health: ({})      // socket index -> daemon health string ("" = ok)
  property int healthGen: 0
  function healthSummary() {
    var out = []
    for (var k in _health) if (_health[k]) out.push(_health[k])
    return out.join(" · ")
  }   // socket index -> its sessions[]
  property var _sockOf: ({})    // session name -> owning socket index (routing table)
  property var _socks: ({})     // socket index -> Socket object
  property string presenceSession: ""

  function _scopeOf(path) {
    var m = String(path).match(/agentd-([^/]+)\.sock$/)
    return m ? m[1] : String(path)
  }
  function _rebuildSessions() {
    var out = [], owner = {}
    for (var i = 0; i < sockPaths.length; i++) {
      // agentd lists sessions in Go map order, which reshuffles on every push.
      var arr = (_rosters[i] || []).slice().sort((x, y) => String(x.name) < String(y.name) ? -1 : String(x.name) > String(y.name) ? 1 : 0)
      var sc = _scopeOf(sockPaths[i])
      var up = !!(_socks[i] && _socks[i].connected)
      for (var j = 0; j < arr.length; j++) {
        var s = arr[j]
        if (owner[s.name] !== undefined) continue   // earlier socket owns the name
        owner[s.name] = i
        var tagged = {}
        for (var k in s) if (k !== "currentTool") tagged[k] = s[k]
        tagged.scope = sc
        tagged.offline = !up
        if (!up) tagged.status = "offline"   // its daemon is gone; whatever it was
                                             // doing, we can no longer see or reach it
        out.push(tagged)
      }
    }
    _sockOf = owner
    if (!_sameSessions(out, root.sessions)) {
      root.sessions = out
      root.gen++
    }
    for (var k in _socks) _writePresence(k)
  }
  // Every consumer re-evaluates when sessions is reassigned, which blocked typing for
  // ~100ms per push. Tool changes reach the UI via _curTool; cost only matters as > 0.
  function _sameSessions(a, b) {
    if (!b || a.length !== b.length) return false
    for (var i = 0; i < a.length; i++) {
      var x = a[i], y = b[i], keys = {}
      for (var k in x) keys[k] = true
      for (var k2 in y) keys[k2] = true
      for (var key in keys) {
        if (key === "costUsd") { if ((x.costUsd > 0) !== (y.costUsd > 0)) return false; continue }
        var u = x[key], v = y[key]
        if (u !== v && (typeof u !== "object" || typeof v !== "object" || JSON.stringify(u) !== JSON.stringify(v))) return false
      }
    }
    return true
  }
  // True once every CONNECTED socket has pushed its first roster, so consumers can
  // wait before picking a landing session. Without this the rail latches onto
  // whichever daemon answered first and then jumps (re-cd'ing nvim) when the second
  // one arrives a beat later.
  property bool settled: false
  property var _reported: ({})
  Timer {
    id: settleTimer
    interval: 2500   // a socket that connects but never pushes must not block forever
    onTriggered: root.settled = true
  }
  function _noteReported(i) {
    _reported[i] = true
    if (!settled && !settleTimer.running) settleTimer.start()
    for (var k in _socks)
      if (_socks[k] && _socks[k].connected && !_reported[k]) return
    settled = true
  }
  function _registerSock(i, obj) {
    _socks[i] = obj
    _recomputeConnected()
    _writePresence(i)
  }
  function _recomputeConnected() {
    var any = false
    for (var k in _socks) if (_socks[k] && _socks[k].connected) { any = true; break }
    root.connected = any
  }
  function _writePresence(i) {
    var s = _socks[i]
    if (!s || !s.connected) return
    var owner = presenceSession && _sockOf[presenceSession] !== undefined
              ? _sockOf[presenceSession] : -1
    s.write(JSON.stringify({ type: "presence", session: owner === Number(i) ? presenceSession : "" }) + "\n")
  }
  function setPresence(sid) {
    presenceSession = sid || ""
    for (var k in _socks) _writePresence(k)
  }

  // Per-session activity feed. `feeds` is mutated in place; `feedGen` bumps so
  // bindings recompute, and feedFor() returns a fresh slice so ListView refreshes.
  property var feeds: ({})
  property int feedGen: 0
  readonly property int feedCap: 200
  property var _availableModels: new Map()
  property int availableModelsGen: 0
  function modelsFor(sid) {
    availableModelsGen
    return _availableModels.get(sid) || []
  }

  // Pending ask_user questions (extension_ui_request): sid -> request obj
  // {id, method:"confirm"|"select"|"input"|"editor", title, message, options[]}.
  signal editMarksSnapshot(string sid, string path, var rows, double at, int line, string editId)
  signal fileActivity(string sid, string path, int line, string needleB64, var addedLines, string editId)
  signal sessionSettled(string sid)
  signal entriesLoaded(string sid)
  signal modelChangeResult(string sid, bool success, string detail)
  signal openInNvimRequested(string sid, string path, int line, int column)
  // The edit's most distinctive inserted line (longest trimmed, >=3 chars),
  // base64ed for safe transport through --remote-expr quoting.
  function _editNeedle(tn, args) {
    var txt = ""
    if (args.edits && args.edits.length) {
      var last = args.edits[args.edits.length - 1]
      txt = String((last && (last.newText || last.new_text)) || "")
    }
    if (!txt) txt = String(args.newText || args.new_text || args.new_string || args.content || args.text || "")
    if (!txt) return ""
    var lines = txt.split("\n"), best = ""
    for (var i = 0; i < lines.length; i++) {
      var tl = lines[i].replace(/^\s+/, "").replace(/\s+$/, "")
      if (tl.length >= 3 && tl.length > best.length) best = tl
    }
    return best.length >= 3 ? Qt.btoa(best) : ""
  }
  // What the session is DOING right now (last tool started this exchange) — feeds
  // the working orb's action hue.
  // sid -> Date.now() while a compaction is in flight (live glance feedback).
  property var _compacting: ({})
  function compactingSince(sid) { return _compacting[sid] || 0 }
  // sid -> Date.now() of the last session-tagged event (roster recency sort).
  // Map, not a plain object: these are written on EVERY daemon event, and inserting a
  // new key into a long-lived `property var` object is the exact path all four
  // quickshell segfaults died in (Object::insertMember, via the socket read handler).
  property var _lastAct: new Map()
  function lastActFor(sid) { return _lastAct.get(sid) || 0 }
  property var _curTool: new Map()
  property var _curToolAt: new Map()     // sid -> Date.now() of the RUNNING tool call
  property var _curToolLive: new Map()   // sid -> true while a tool call is executing
  property var _curToolId: new Map()     // sid -> toolCallId of the RUNNING call (feed row highlight)
  property int curToolGen: 0
  function curToolFor(sid) { return _curTool.get(sid) || "" }
  function curToolAtFor(sid) { return _curToolAt.get(sid) || 0 }
  function curToolLiveFor(sid) { return _curToolLive.get(sid) === true }
  function curToolIdFor(sid) { return _curToolId.get(sid) || "" }
  function _reconcileCurrentTools() {
    var authoritative = new Map()
    for (var index in _rosters) {
      var roster = _rosters[index] || []
      for (var i = 0; i < roster.length; i++) {
        var session = roster[i]
        var name = session.name || session.id || ""
        if (name && session.currentTool)
          authoritative.set(name, String(session.currentTool))
      }
    }

    var changed = false
    for (const name of Array.from(_curTool.keys())) {
      if (authoritative.has(name)) continue
      _curTool.delete(name)
      _curToolAt.delete(name)
      _curToolLive.delete(name)
      _curToolId.delete(name)
      changed = true
    }
    for (const [name, tool] of authoritative) {
      if (_curTool.get(name) === tool) continue
      _curTool.set(name, tool)
      changed = true
    }
    if (changed) curToolGen++
  }
  // Kill just the running tool call's subprocesses; the turn survives.
  function abortTool(sid) { send({ type: "abort_tool", session: sid }) }
  // Last file each session touched — so switching TO a mid-turn session can land
  // on the work instead of the dashboard.
  property var _lastEdit: ({})
  function lastEditFor(sid) { return _lastEdit[sid] || "" }
  function _isCodeEdit(path) {
    return !!path && !/\.(progress|review)\.json$/.test(path)
      && !/(^|\/)\.plans\/[^/]+\.md$/.test(path)
      && !/\/notes\/storage\/plans\/[^/]+\.md$/.test(path)
  }

  property var asks: ({})
  property var _answerEchoes: ({})
  property var _answerIntents: ({})
  property int askGen: 0
  // A session stopped on a question — fired once per ask id, so the UI can badge
  // the roster and raise a desktop notification for NON-selected sessions (a
  // blocked background worker read as "working" for as long as nobody looked).
  signal askRaised(string sid, string title)
  signal askAnswered(string sid)
  function askCount() { var n = 0; for (var k in asks) n++; return n }
  function askFor(sid) { return asks[sid] || null }
  function isUserBashAsk(ask) { return ask && ask.title === "__cockpit_user_bash__" }
  function userBashPayload(ask) {
    if (!isUserBashAsk(ask)) return null
    try { return JSON.parse(String(ask.message || "")) } catch (e) { return null }
  }
  function answerAsk(sid, payload) {
    if (!asks[sid] || _answerIntents[sid]) return false
    var response = Object.assign({}, payload)
    var intents = Object.assign({}, _answerIntents)
    intents[sid] = response.discussing ? "discussing" : "answering"
    delete response.discussing
    _answerIntents = intents
    if (!send({ type: "answer", session: sid, response: response })) {
      intents = Object.assign({}, _answerIntents)
      delete intents[sid]
      _answerIntents = intents
      _setTransient(sid, "answer-failed", "error", "Reply not sent — disconnected. Try again.", 60000)
      return false
    }
    return true
  }

  // Per-session changed-files (from the daemon's `changes` diff broadcast).
  property var changes: ({})       // sid -> [{path, add, del}]
  property var changesCwd: ({})    // sid -> cwd (to resolve absolute paths)
  property var changeErrors: ({})
  property int changesGen: 0
  function changesFor(sid)    { return (changes[sid] || []).slice() }
  function changesCwdFor(sid) { return changesCwd[sid] || "" }

  // Sockets are per-scope (see the Instantiator below); route each command to the
  // one that owns the target session, falling back to the first for global calls.
  function send(obj) {
    var idx = (obj && obj.session !== undefined && _sockOf[obj.session] !== undefined)
              ? _sockOf[obj.session] : 0
    var s = _socks[idx]
    if (!s || !s.connected) return false   // caller MUST surface this; a dropped
                                           // prompt that still echoed in the feed
                                           // looked exactly like a sent one.
    s.write(JSON.stringify(obj) + "\n")
    return true
  }
  // Sessions we've prompted but haven't heard back from yet. agentd only pushes a
  // roster when IT sees a state change, and over the tunnel the first event can be
  // ~40s out — so the badge said "idle" while the agent was already working and the
  // session looked hung. Treat "we just sent" as busy until the daemon confirms.
  property var pendingSends: ({})
  property int pendingGen: 0
  function isBusy(sid) {
    if (!sid) return false
    if (pendingGen >= 0 && pendingSends[sid]) return true
    for (var i = 0; i < sessions.length; i++)
      if (sessions[i].name === sid) return sessions[i].status === "streaming"
    return false
  }
  function isInterrupting(sid) {
    pendingGen
    return pendingSends[sid] === "abort"
  }
  function _clearPending(sid) {
    if (!pendingSends[sid]) return
    var p = Object.assign({}, pendingSends); delete p[sid]; pendingSends = p; pendingGen++
  }
  // Local echoes that must SURVIVE transcript rebuilds. A steered message sits in pi's
  // queue until the next tool boundary, so it is absent from get_entries for seconds to
  // minutes — and the rebuild wiped the optimistic row, making mid-turn sends silently
  // vanish and then "all show up at once" when pi finally consumed them.
  property var _localEcho: ({})   // sid -> [{text}, …] not yet seen in the transcript
  property int _sendSerial: 0
  property var _runEndedAt: ({})
  Timer {
    id: lostEchoCheck
    interval: root.lostEchoAfterMs + 100
    onTriggered: {
      var sid = root.selectedSession
      if ((root._localEcho[sid] || []).length && root._sessionStatus(sid) !== "streaming") root.refreshEntries(sid)
    }
  }
  readonly property int lostEchoAfterMs: 3000
  // The run ended, then a fresh transcript covering the send still lacks it: pi
  // dropped it, so offer resend instead of pinning it to the bottom forever.
  function _echoLost(sid, echo, entries, trimmed) {
    var ended = _runEndedAt[sid] || 0
    if (!echo.at || echo.at >= ended || Date.now() - ended < lostEchoAfterMs) return false
    if (echo.delivery === "failed" || echo.delivery === "handled" || _sessionStatus(sid) === "streaming") return false
    var first = entries.length ? Date.parse((entries[0] || {}).timestamp || "") : NaN
    return !trimmed || first <= echo.at
  }
  function _sendId() { return "cockpit-send:" + Date.now() + ":" + (++_sendSerial) }
  function _echoTrack(sid, text, id, delivery, steered) {
    var m = Object.assign({}, _localEcho)
    m[sid] = (m[sid] || []).concat([{ text: text, id: id, delivery: delivery, steered: steered === true, at: Date.now() }])
    _localEcho = m
    _push(sid, { kind: "user", text: text, deliveryId: id, delivery: delivery, steered: steered === true })
  }
  function localDeliveryFor(sid, id) {
    var entry = (_localEcho[sid] || []).find(item => item.id === id)
    return entry ? entry.delivery : ""
  }
  function dismissLocalEcho(sid, id) {
    var echoes = Object.assign({}, _localEcho)
    echoes[sid] = (echoes[sid] || []).filter(entry => entry.id !== id)
    _localEcho = echoes
    feeds[sid] = (feeds[sid] || []).filter(entry => entry.deliveryId !== id)
    feedGen++
  }
  function resendLocalEcho(sid, id) {
    var entry = (_localEcho[sid] || []).find(item => item.id === id && item.delivery === "failed")
    if (!entry) return
    dismissLocalEcho(sid, id)
    submit(sid, entry.text)
  }
  function _echoDelivery(sid, id, delivery) {
    var echoes = Object.assign({}, _localEcho)
    echoes[sid] = (echoes[sid] || []).map(entry => entry.id === id ? Object.assign({}, entry, { delivery: delivery }) : entry)
    _localEcho = echoes
    feeds[sid] = (feeds[sid] || []).map(entry => entry.deliveryId === id ? Object.assign({}, entry, { delivery: delivery }) : entry)
    feedGen++
  }
  function _settleEcho(sid, text) {
    var list = _localEcho[sid] || []
    for (var i = list.length - 1; i >= 0; i--) {
      if (list[i].text === text && !list[i].settled) {
        list[i] = Object.assign({}, list[i], { settled: true })
        var echoes = _localEcho; echoes[sid] = list; _localEcho = echoes
        return
      }
    }
  }
  function _sessionStatus(sid) {
    for (var i = 0; i < sessions.length; i++)
      if (sessions[i].id === sid || sessions[i].name === sid) return sessions[i].status || ""
    return ""
  }
  function _taskCommand(sid, text) {
    if (!/^\/task(?:\s|$)/.test(String(text || ""))) return false
    if (!send({ type: "prompt", session: sid, message: text, id: "cockpit-task:" + Date.now() })) _undelivered(sid, text)
    return true
  }
  function sendPrompt(sid, text) {
    if (_taskCommand(sid, text)) return
    // Moving on ends the interrupt bridge: without this, an accidental Esc
    // kept re-appending "interrupted by you" after every later message until
    // the 60s cap.
    var nmk = _marks; delete nmk[sid]; _marks = nmk
    // Pi stays busy after agent_end while it auto-compacts; followUp only applies then.
    var id = _sendId()
    if (!send({ type: "prompt", session: sid, message: text, id: id, streamingBehavior: "followUp" })) {
      _echoTrack(sid, text, id, "failed", false); _undelivered(sid, text); return
    }
    _echoTrack(sid, text, id, "pending", false)
    var p = Object.assign({}, pendingSends); p[sid] = true; pendingSends = p; pendingGen++
  }
  // Mid-turn redirect. pi's steer is BEST-EFFORT: if the turn ends within a moment of
  // the steer it was too short to have consumed the message, and pi strands it unread.
  // Record when we steered so the turn_end handler can re-send it as a normal prompt —
  // the same strand-fallback the nvim rail runs.
  readonly property int steerGraceMs: 4000
  property var _steerPending: ({})
  function steer(sid, text) {
    if (_taskCommand(sid, text)) return
    if (isInterrupting(sid)) { enqueue(sid, text); return }
    var id = _sendId()
    if (!send({ type: "steer", session: sid, message: text, id: id })) {
      _echoTrack(sid, text, id, "failed", true); _undelivered(sid, text); return
    }
    _echoTrack(sid, text, id, "pending", true)
    var pending = _steerPending
    var list = pending[sid] || []
    list.push({ text: text, id: id, at: Date.now() })
    pending[sid] = list
    _steerPending = pending
  }
  // Queued prompts. Enter while the agent runs STEERS (redirect the live turn — the
  // default, it is what you usually mean); Ctrl+Enter QUEUES: the message waits for the
  // turn to end — a completed turn or an abort, both emit agent_end — then goes out as a
  // normal prompt. So aborting a turn with something queued picks the queued item up
  // immediately, the Claude Code model.
  property var queued: ({})        // sid -> [text, …] in send order
  property int queuedGen: 0
  function queuedFor(sid) { return (queued[sid] || []).length }
  function queuedFirst(sid) { var q = queued[sid] || []; return q.length ? q[0] : "" }
  function _flushQueue(sid) {
    var q = queued[sid] || []
    if (!q.length) return
    // One per turn boundary: the next flush happens on the next agent_end, so several
    // queued messages become a conversation, not a pile-up on pi's stdin.
    var nq = queued; nq[sid] = q.slice(1); if (!nq[sid].length) delete nq[sid]
    queued = nq; queuedGen++
    sendPrompt(sid, q[0])
  }
  function enqueue(sid, text) {
    if (_taskCommand(sid, text)) return
    if (!isBusy(sid)) { sendPrompt(sid, text); return }   // nothing to wait for
    var q = queued; (q[sid] = q[sid] || []).push(text); queued = q; queuedGen++
  }
  function submit(sid, text) {
    if (_taskCommand(sid, text)) return
    // A prompt IS the answer to a stale ask ("send a prompt with your answer to
    // continue"), so sending one retires the notice — leaving it up read as unanswered.
    dismissStaleAsk(sid)
    if (isBusy(sid)) steer(sid, text)
    else sendPrompt(sid, text)
  }
  function _undelivered(sid, text) {
    _push(sid, { kind: "cmd", tool: "error",
                 text: "not delivered — the " + _scopeOfSid(sid) + " daemon is disconnected" })
  }
  function _scopeOfSid(sid) {
    var i = _sockOf[sid]
    return (i === undefined) ? "agentd" : _scopeOf(sockPaths[i])
  }
  // Pull the authoritative transcript for a session without touching selection state
  // (select() also re-pins the feed). Used to keep a streaming session's chat live:
  // prose arrives via get_entries, not via message_* events, so a client that joins
  // mid-turn otherwise shows a frozen snapshot until the turn ends.
  // One outstanding history request per session. A session whose transcript is huge
  // (160-190MB here) can take minutes to serialize, and the roster tick re-asks
  // whenever the feed is still empty — so the request was restarted before it could
  // ever finish, and pi spent its time re-serializing instead of answering prompts.
  property var _entriesAskedAt: ({})
  readonly property int entriesRetryMs: 120000
  // Every session's transcript is fetched once in the background, one at a time, so the
  // first switch to it shows its cards at once instead of waiting on the fetch.
  property string _prefetching: ""
  property var _prefetched: ({})
  // Sessions that finished a turn off screen, refetched one at a time so a switch reveals them current.
  property var _refreshQueue: []
  readonly property var _unsaved: new Set(["message_start", "message_update", "tool_execution_start", "tool_execution_update",
    "tool_execution_end", "turn_start", "turn_end", "agent_start"])
  // Parsing a transcript can block the window for 100ms+, so background fetches wait for typing to pause.
  property real typedAt: 0
  readonly property Timer prefetchNext: Timer {
    interval: 400
    onTriggered: {
      if (Date.now() - root.typedAt < 1500) { restart(); return }
      var list = root.sessions || []
      for (var q = 0; q < root._refreshQueue.length; q++) {
        var due = root._refreshQueue[q]
        if (due === root.selectedSession || !root._unseen[due]) { root._refreshQueue.splice(q--, 1); continue }
        // A busy session saves a message every few seconds; a work transcript is megabytes over the tunnel.
        if (Date.now() - (root._refreshedAt[due] || 0) < 4000) continue
        root._refreshQueue.splice(q, 1)
        root._refreshedAt[due] = Date.now()
        root._unseen[due] = "fetching"
        root._prefetching = due
        root.send({ type: "get_entries", session: due })
        prefetchGiveUp.restart()
        return
      }
      for (var i = 0; i < list.length; i++) {
        var sid = list[i].name
        if (!sid || root._prefetched[sid] || root._activityRequested.has(sid) || (root.feeds[sid] || []).length) continue
        root._prefetched[sid] = true
        if (Date.now() - (root._entriesAskedAt[sid] || 0) < root.entriesRetryMs) continue
        root._prefetching = sid
        root.refreshEntries(sid)
        prefetchGiveUp.restart()
        return
      }
      if (root._refreshQueue.length) restart()
    }
  }
  property var _refreshedAt: ({})
  readonly property Timer prefetchGiveUp: Timer {
    interval: 30000
    onTriggered: { root._prefetching = ""; root.prefetchNext.restart() }
  }
  function refreshEntries(sid) {
    if (!sid) return
    var at = _entriesAskedAt[sid] || 0
    if (Date.now() - at < entriesRetryMs) return
    var m = _entriesAskedAt; m[sid] = Date.now(); _entriesAskedAt = m
    send({ type: "get_entries", session: sid })
  }
  // Interrupt = abort the in-flight TURN; the session survives, idle, transcript
  // intact. This is pi's own rpc `abort` (Esc in its TUI) forwarded by agentd — and it
  // passes the daemon's blocked-on-a-question bounce, so it is also the escape hatch
  // for a session parked inside ask_user. Distinct from stop() below, which tears the
  // whole session down (kills pi, drops it from the roster).
  // Interrupt markers never exist in pi's transcript, so a plain _push vanished on the
  // next rebuild — an accidental Esc-abort looked like nothing happened at all. Keep the
  // last few per session and re-append them after every rebuild.
  // Transient status rows (retries, compaction, extension errors): pushed live AND
  // re-appended after transcript rebuilds — they are not transcript entries, so a
  // rebuild otherwise wipes them mid-retry. Keyed per kind so an end-event replaces
  // or clears its start; ttl caps anything whose end never arrives.
  property var _transients: ({})   // sid -> { kindKey: {tool, text, at, ttl} }
  // quiet: record the transient WITHOUT pushing a feed row. A row pushed here is
  // permanent — _clearTransient drops the record but cannot retract the row — so a
  // progress message with a terminal event ("compacting context…") sat in the feed
  // forever once the work finished. Progress belongs in the live indicator
  // (compactingSince); the feed keeps only durable facts, e.g. errors.
  function _setTransient(sid, key, tool, text, ttl, quiet) {
    var t = _transients; (t[sid] = t[sid] || {})[key] = { tool: tool, text: text, at: Date.now(), ttl: ttl, quiet: quiet === true }
    _transients = t
    if (!quiet) _setFeedValue(sid, "transient:" + key, { kind: "cmd", tool: tool, text: text })
  }
  // The row shown while the model is still writing a tool call's arguments.
  function _clearToolPreview(sid) {
    _setFeedValue(sid, "toolcall-preview", null)
    if (_curToolId.get(sid) === "toolcall-preview") { _curToolId.delete(sid); curToolGen++ }
  }
  function _clearTransient(sid, key) {
    var t = _transients
    if (t[sid] && t[sid][key]) { delete t[sid][key]; _transients = t }
    _setFeedValue(sid, "transient:" + key, null)
  }
  property var _marks: ({})   // sid -> [text, …] (capped)
  property var _myAbortAt: ({})   // sid -> ms of the last abort WE sent (attribution)
  function myAbortAgoFor(sid) { return _myAbortAt[sid] ? (Date.now() - _myAbortAt[sid]) : -1 }
  function interrupt(sid) {
    if (!sid) return
    if (!send({ type: "abort", session: sid })) {
      _push(sid, { kind: "cmd", tool: "error", text: "interrupt not delivered — daemon disconnected" })
      return
    }
    var ab = _myAbortAt; ab[sid] = Date.now(); _myAbortAt = ab
    delete _steerPending[sid]
    var p = Object.assign({}, pendingSends); p[sid] = "abort"; pendingSends = p; pendingGen++
    _push(sid, { kind: "cmd", tool: "info", text: "interrupt requested — waiting for confirmation" })
  }
  function _confirmInterrupt(sid) {
    if (!isInterrupting(sid)) return
    _clearPending(sid)
    var mk = _marks; var l = (mk[sid] = mk[sid] || [])
    l.push({ text: "⏹ interrupted by you", at: Date.now() })
    if (l.length > 3) l.shift()
    _marks = mk
    _push(sid, { kind: "cmd", tool: "error", text: "⏹ interrupted — turn aborted" })
  }
  function stop(sid) {
    send({ type: "stop", session: sid })
    delete _steerPending[sid]      // an aborted turn must not resurrect the steer
    _clearPending(sid)
  }
  function feedFor(sid)          { return (feeds[sid] || []).slice() }

  // "/skill:plan-ticket EVERY-2741" + 400 lines of skill body → just the invocation,
  // with the size noted so it's clear something was expanded rather than lost.
  function _foldSlashBody(t) {
    var s0 = String(t || "")
    // pi expands a /skill invocation into an inline <skill ...>...</skill> block
    // (the whole SKILL.md); render it as a one-line chip, keep any real text.
    var sk = /<skill\s+name="([^"]+)"[^>]*>[\s\S]*?<\/skill>\s*/g
    if (sk.test(s0)) {
      s0 = s0.replace(sk, function(_, n) { return "_(/" + n + " — skill instructions folded)_\n" }).trim()
    }
    if (s0.charAt(0) !== "/") return s0
    var nl = s0.indexOf("\n")
    if (nl < 0 || s0.length < 400) return s0
    var head = s0.slice(0, nl).trim()
    var lines = s0.slice(nl + 1).split("\n").length
    return head + "\n\n_(expanded " + lines + " lines of skill instructions)_"
  }
  function _base(p)  { var s = String(p); var i = s.lastIndexOf("/"); return i >= 0 ? s.slice(i + 1) : s }
  function _rel(p)   { var s = String(p || ""); return s.replace(/^\/home\/daphen\//, "~/") }
  function _clip(s)  { s = String(s || "").replace(/\s+/g, " "); return s.length > 72 ? s.slice(0, 69) + "…" : s }
  function _safeJson(value) {
    if (value === undefined) return ""
    try {
      return JSON.stringify(value, function(key, item) {
        if (key === "data" && this && this.type === "image") return "[base64 omitted]"
        return item
      })
    } catch (e) { return String(value) }
  }
  function _contentText(content) {
    if (content === undefined || content === null) return ""
    if (!Array.isArray(content)) return typeof content === "string" ? content : _safeJson(content)
    var out = []
    for (var i = 0; i < content.length; i++) {
      var block = content[i]
      if (block && block.type === "text") out.push(String(block.text || ""))
      else if (block && block.type === "image") {
        var meta = {}
        for (var key in block) if (key !== "data" && key !== "type") meta[key] = block[key]
        out.push("[image" + (meta.mimeType ? " " + meta.mimeType : "") + "; base64 omitted"
                 + (Object.keys(meta).length > (meta.mimeType ? 1 : 0) ? "; " + _safeJson(meta) : "") + "]")
      } else out.push(_safeJson(block))
    }
    return out.filter(function(text) { return text.length > 0 }).join("\n")
  }
  function _resultFields(result, partial) {
    var value = result
    if (value === undefined || value === null) return { result: "", detailsText: "", partial: partial === true }
    return {
      result: value.content !== undefined ? _contentText(value.content)
              : (value.output !== undefined ? String(value.output) : _contentText(value)),
      detailsText: value.details !== undefined ? _safeJson(value.details) : "",
      partial: partial === true
    }
  }
  function _numberText(value) {
    var text = String(Math.round(Number(value) || 0)), out = ""
    while (text.length > 3) { out = "," + text.slice(-3) + out; text = text.slice(0, -3) }
    return text + out
  }
  function _usageItem(data) {
    data = data || {}
    var tokens = data.tokens || {}, lines = [], parts = []
    if (tokens.total !== undefined && tokens.total !== null) parts.push(_numberText(tokens.total) + " tokens")
    if (data.cost !== undefined && data.cost !== null) parts.push("$" + Number(data.cost).toFixed(4))
    var context = data.contextUsage
    if (context && context.tokens !== undefined && context.tokens !== null) {
      var contextText = "context " + _numberText(context.tokens)
      if (context.contextWindow !== undefined && context.contextWindow !== null)
        contextText += " / " + _numberText(context.contextWindow)
      if (context.percent !== undefined && context.percent !== null)
        contextText += " (" + Number(context.percent).toFixed(1).replace(/\.0$/, "") + "%)"
      parts.push(contextText)
    }
    if (parts.length) lines.push(parts.join(" · "))
    var breakdown = []
    if (tokens.input !== undefined && tokens.input !== null) breakdown.push("input " + _numberText(tokens.input))
    if (tokens.output !== undefined && tokens.output !== null) breakdown.push("output " + _numberText(tokens.output))
    if (tokens.cacheRead !== undefined && tokens.cacheRead !== null) breakdown.push("cache read " + _numberText(tokens.cacheRead))
    if (tokens.cacheWrite !== undefined && tokens.cacheWrite !== null) breakdown.push("cache write " + _numberText(tokens.cacheWrite))
    if (breakdown.length) lines.push(breakdown.join(" · "))
    if (!lines.length) return null
    var percent = context && context.percent !== undefined && context.percent !== null ? Number(context.percent) : -1
    return { kind: "sys", tool: "usage", text: lines.join("\n"), detailsText: _safeJson(data),
             contextPercent: percent, contextTokens: context ? context.tokens : null, contextWindow: context ? context.contextWindow : null }
  }
  function contextUsage(sid) {
    void feedGen
    var rows = feeds[sid] || []
    for (var i = rows.length - 1; i >= 0; i--)
      if (rows[i].feedKey === "session-usage") return rows[i].contextPercent >= 0 ? rows[i] : null
    return null
  }
  function _findToolItem(sid, id) {
    var rows = feeds[sid] || []
    for (var i = rows.length - 1; i >= 0; i--) {
      var children = rows[i].items || rows[i].cmds || [rows[i]]
      for (var j = children.length - 1; j >= 0; j--)
        if (children[j].id === id) return children[j]
    }
    return null
  }
  function _toolItemInRows(rows, id) {
    if (!id) return null
    for (var i = 0; i < rows.length; i++) {
      var children = rows[i].items || rows[i].cmds || [rows[i]]
      for (var j = 0; j < children.length; j++) if (children[j].id === id) return children[j]
    }
    return null
  }
  function _setFeedValue(sid, key, item) {
    var rows = feeds[sid] || [], found = -1
    for (var i = rows.length - 1; i >= 0; i--)
      if (rows[i].feedKey === key) { found = i; break }
    if (!item) {
      if (found >= 0) { rows.splice(found, 1); feeds[sid] = rows; feedGen++ }
      return
    }
    item.feedKey = key
    item.liveDirective = true
    if (found >= 0) rows[found] = item
    else rows.push(item)
    if (rows.length > feedCap) rows = rows.slice(rows.length - feedCap)
    feeds[sid] = rows
    feedGen++
  }

  // Mirror of the nvim rail's tool_hint: name + the bit that matters. MCP calls
  // become "mcp <server> <tool>" / "mcp <server> search:<x>" — not "bash mcp".
  // Normalize an ask_user result into the words the user chose: {"confirmed":true}
  // reads as approved, a typed value reads as itself.
  // User-bash approval asks carry a sentinel title + JSON payload; render the actual command.
  function _askQuestion(a) {
    var q = String(a.title || a.message || "question")
    if (a.title === "__cockpit_user_bash__") {
      try { q = "! " + String(JSON.parse(String(a.message || "")).command || "") } catch (e) {}
    }
    return q
  }
  function _askAnswerText(r) {
    if (r === undefined || r === null) return ""
    if (typeof r === "string") {
      try { r = JSON.parse(r) } catch (e) { return r }
    }
    if (r && r.content) {
      var out = []
      for (var i = 0; i < r.content.length; i++)
        if (r.content[i].type === "text") out.push(String(r.content[i].text || ""))
      return _askAnswerText(out.join("\n"))
    }
    if (r && r.cancelled) return "cancelled"
    if (r && r.confirmed !== undefined) return r.confirmed ? "approved" : "declined"
    if (r && r.value !== undefined) return String(r.value)
    return typeof r === "object" ? JSON.stringify(r) : String(r)
  }
  function toolHint(name, a) {
    a = a || {}
    if (name === "read" || name === "apply_patch") {
      var p = a.path || a.file_path || a.filePath || ""
      var first = Number(a.offset) || 0, count = Number(a.limit) || 0
      var range = first || count ? ":" + (first || 1) + (count ? "-" + ((first || 1) + count - 1) : "+") : ""
      return name + (p ? " " + _rel(p) + range : "")
    }
    if (name === "edit" || name === "write" || name === "create" || name === "str_replace") {
      var target = a.path || a.file_path || a.filePath || ""
      return name + (target ? " " + _rel(target) : "")
    }
    if (name === "bash" || name === "shell")       return "bash " + _clip(a.command || a.cmd)
    var where = a.path || a.dir || a.directory || ""
    where = where ? " in " + _rel(where) : ""
    if (name === "grep" || name === "ripgrep" || name === "search_files") return "grep \"" + _clip(a.pattern || a.query || a.regex) + "\"" + where
    if (name === "glob" || name === "find")        return "find " + _clip(a.pattern || a.glob || a.query) + where
    if (name === "list" || name === "ls")          { var d = a.path || a.dir || a.directory || ""; return "ls " + (d ? _rel(d) : "") }
    if (name === "webfetch" || name === "web_fetch" || name === "fetch") return "fetch " + _clip(a.url || a.uri)
    if (name === "websearch" || name === "web_search") return "web " + _clip(a.query || a.q)
    if (name === "codemode") {
      var code = String(a.code || ""), calls = [], m, re = /\btools\.(\w+)\s*\(/g
      while ((m = re.exec(code))) if (calls.indexOf(m[1]) < 0) calls.push(m[1])
      return "script " + _clip(calls.length ? calls.join(", ") : code.replace(/^\s*\/\/ @options:.*\n/, ""))
    }
    if (name === "agent_send")   return "send → " + (a.agent || "?") + " · " + _clip(a.message)
    if (name === "agent_steer")  return "steer → " + (a.agent || "?") + " · " + _clip(a.message)
    if (name === "agent_spawn")  return "spawn → " + (a.name || _base(a.dir || "?")) + (a.detached ? " (top-level)" : "")
    if (name === "agent_read")   return "read ← " + (a.agent || "?")
    if (name === "agent_review") return "review PR " + (a.pr || "")
    if (name === "mcp") {
      var bits = []
      if (a.server) bits.push(a.server)
      if (a.tool) bits.push(a.tool)
      else if (a.search) bits.push("search:" + a.search)
      return "mcp " + bits.join(" ")
    }
    return name
  }
  function _countDiff(diff) {
    var a = 0, d = 0
    var ls = String(diff).split("\n")
    for (var i = 0; i < ls.length; i++) {
      var c = ls[i].charAt(0)
      if (c === "+") a++; else if (c === "-") d++
    }
    return [a, d]
  }
  // Parse a `git diff --unified=0` into per-file {path, add, del}.
  function _parseChanges(diff) {
    var files = [], cur = null
    var ls = String(diff).split("\n")
    for (var i = 0; i < ls.length; i++) {
      var ln = ls[i]
      if (ln.indexOf("diff --git ") === 0) { cur = { path: "", add: 0, del: 0 }; files.push(cur) }
      else if (cur && ln.indexOf("+++ b/") === 0) { cur.path = ln.slice(6) }
      else if (cur && ln.indexOf("--- a/") === 0 && !cur.path) { cur.path = ln.slice(6) }
      else if (cur) {
        var c = ln.charAt(0)
        if (c === "+" && ln.indexOf("+++") !== 0) cur.add++
        else if (c === "-" && ln.indexOf("---") !== 0) cur.del++
      }
    }
    return files.filter(f => f.path && f.path !== "/dev/null")
  }

  // Cross-session activity digest. Keys dedupe the transcript backfill against live events.
  property var activity: []
  property int activityGen: 0
  property var _activityKeys: new Map()
  property var _editWhy: ({})
  property var _reviewText: ({})
  function _isReview(path) { return /\/reviews\/pr-\d+\.md$/.test(String(path || "")) }
  // The review-pr document: "# PR #N — title", "## Verdict" (bold verdict + why), "## Findings" ("### <severity> · …").
  function _reviewDigest(text) {
    var section = name => { var m = text.match(new RegExp("^##\\s+" + name + "\\s*$([\\s\\S]*?)(?=^##\\s|(?![\\s\\S]))", "mi")); return m ? m[1] : "" }
    var head = text.match(/^#\s+PR\s+#?(\d+)\s*[\u2014\u2013:-]?\s*(.*)$/m)
    var verdictText = section("Verdict").replace(/\s+/g, " ").trim()
    var v = (verdictText.match(/\b(approve|request[- ]changes|comment)\b/i) || [])[1] || ""
    var rest = verdictText.replace(/^\*\*[^*]*\*\*\s*/, "").replace(/^[\s\u2014\u2013:.-]+/, ""), why = (rest.match(/^[\s\S]*?[.!?](?=\s|$)/) || [rest])[0]
    var count = sev => (section("Findings").match(new RegExp("^###\\s+" + sev + "\\b", "gim")) || []).length
    return { pr: head ? head[1] : "", title: head ? head[2].trim() : "", verdict: v.toLowerCase().replace(" ", "-"), why: why,
             blocker: count("blocker"), should: count("should-fix"), nit: count("nit") }
  }
  property var _activityQueue: []
  property var _activityRequested: new Map()
  // The agent's note right before each tool call in one message: why that edit was made.
  function _whyByCall(message) {
    var out = {}, note = ""
    for (var b of (message && message.content) || []) {
      if (b.type === "text" && String(b.text || "").trim())
        note = String(b.text).split(/\n\s*\n/).map(p => p.replace(/^\s*⟢.*$/gm, "").replace(/\s+/g, " ").trim()).filter(p => p).pop() || note
      else if ((b.type === "toolCall" || b.type === "tool_use") && b.id) out[b.id] = note.length < 40 ? "" : note.length > 240 ? note.slice(0, 239) + "\u2026" : note
    }
    return out
  }
  function _closingLine(text) {
    var lines = String(text || "").split("\n")
    for (var i = lines.length - 1; i >= 0; i--)
      if (/^\s*⟢/.test(lines[i])) return lines[i].replace(/^\s*⟢\s*/, "").trim()
    return ""
  }
  function _promptActivity(sid, message, at) {
    var s = _contentText(message.content), from = "you", relay = s.match(/^⇄ ([^\n]+)\n/)
    if (relay) { from = relay[1].replace(/\s*\(.*\)\s*$/, "").trim(); s = s.slice(relay[0].length) }
    var line = s.split("\n").map(l => l.trim()).find(l => l.length) || ""
    return line ? { key: "prompt:" + sid + ":" + (message.timestamp || line), sid: sid, at: at, kind: "prompt", from: from, text: line } : null
  }
  function _summaryActivity(sid, message, at) {
    var text = _contentText((message.content || []).filter ? message.content.filter(b => b && b.type === "text") : message.content), line = _closingLine(text)
    return line ? { key: "summary:" + sid + ":" + (message.timestamp || line), sid: sid, at: at, kind: "summary", text: line } : null
  }
  function _taskActivity(sid, action, title, at) {
    return { key: "task:" + sid + ":" + action + ":" + title, sid: sid, at: at, kind: "task", action: action, text: title }
  }
  // Keeps only the changed lines of a numbered diff ("+ 12 text"), capped, so rows stay small.
  // Keeps the numbered diff with its context lines ("+ 12 text"), capped, so rows stay small.
  function _editActivity(sid, id, at, path, details, content, why, written) {
    var diff = details && details.diff ? String(details.diff) : "", counts = diff ? _countDiff(diff) : [0, 0]
    var lines = diff.split("\n").filter(l => l.length)
    if (!diff && content) counts = [String(content).split("\n").length, 0]
    var changed = lines.find(l => /^[+-]\s*\d+ /.test(l))
    var first = changed ? Number(changed.match(/^[+-]\s*(\d+)/)[1]) : 1
    return { key: "edit:" + id, sid: sid, at: at, kind: "edit", path: String(path), add: counts[0], del: counts[1],
             line: Number(details && details.firstChangedLine) || first, why: String(why || ""), lines: lines.length, whole: !diff && (!!content || !!written),
             diff: lines.slice(0, 40).map(l => l.length > 200 ? l.slice(0, 200) : l),
             review: _isReview(path) && content ? _reviewDigest(String(content)) : null }
  }
  // agentd can only replay transcripts of sessions it still tracks, so finished sessions' activity lives here.
  property string activityStorePath: ""
  property bool _activityStoreRead: false
  FileView {
    id: activityStore
    path: root.activityStorePath
    printErrors: false
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      try { root._noteActivity(JSON.parse(text())) } catch (_) {}
      root._activityStoreRead = true
    }
    onLoadFailed: root._activityStoreRead = true
  }
  onActivityGenChanged: if (activityStorePath && _activityStoreRead) activitySave.restart()
  Timer {
    id: activitySave
    interval: 1500
    onTriggered: {
      var since = Date.now() - 14 * 86400000
      activityStore.setText(JSON.stringify(root.activity.filter(r => r.at >= since)))
    }
  }
  function _noteActivity(rows) {
    var list = activity, added = false
    for (var row of rows) {
      if (!row || _activityKeys.has(row.key)) continue
      _activityKeys.set(row.key, true)
      list.push(row)
      added = true
    }
    if (!added) return
    if (list.length > 3000) list = list.sort((a, b) => a.at - b.at).slice(list.length - 3000)
    activity = list
    activityGen++
  }
  function _activityFromEntries(sid, entries) {
    var rows = [], edits = {}, why = {}
    for (var e of entries) {
      var msg = e.message || {}
      var at = Number(msg.timestamp) || Date.parse(e.timestamp || "") || 0
      if (e.type === "custom" && e.customType === "cockpit-session-task" && e.data
          && (e.data.action === "switch" || e.data.action === "finish") && String(e.data.title || "").trim())
        rows.push(_taskActivity(sid, e.data.action, String(e.data.title).trim(), at))
      if (e.type !== "message") continue
      if (msg.role === "user") rows.push(_promptActivity(sid, msg, at))
      else if (msg.role === "assistant") {
        rows.push(_summaryActivity(sid, msg, at))
        Object.assign(why, _whyByCall(msg))
        for (var b of msg.content || []) {
          if (b.type !== "toolCall") continue
          var a = b.arguments || {}
          if (b.name === "ask_user") rows.push({ key: "ask:" + b.id, sid: sid, at: at, kind: "ask", text: _askQuestion(a) })
          else if (["edit", "write", "create", "str_replace"].indexOf(b.name) >= 0 && _isCodeEdit(String(a.path || "")))
            edits[b.id] = { path: String(a.path), content: (b.name === "write" || b.name === "create") && a.content ? String(a.content) : "" }
        }
      } else if (msg.role === "toolResult" && !msg.isError && edits[msg.toolCallId]) {
        rows.push(_editActivity(sid, msg.toolCallId, at, edits[msg.toolCallId].path, msg.details, edits[msg.toolCallId].content, why[msg.toolCallId]))
      }
    }
    return rows
  }
  function loadActivityHistory() {
    for (var s of sessions) {
      if (_activityRequested.has(s.name)) continue
      _activityRequested.set(s.name, true)
      // Any transcript reply records its activity, so one already asked for is not asked again.
      if (_entriesAskedAt[s.name]) continue
      _activityQueue.push(s.name)
    }
    if (_activityQueue.length) activityPull.start()
  }
  Timer {
    id: activityPull
    interval: 350; repeat: true
    onTriggered: {
      var sid = root._activityQueue.shift()
      if (sid) root.send({ type: "get_entries", session: sid })
      else stop()
    }
  }
  function _push(sid, item) {
    var arr = feeds[sid] || []
    arr.push(item)
    if (arr.length > feedCap) arr = arr.slice(arr.length - feedCap)
    feeds[sid] = arr
    feedGen++
  }

  function _finishLiveText(sid) {
    var items = feeds[sid] || [], changed = false
    for (var i = 0; i < items.length; i++) {
      if (items[i].liveText) { items[i].liveText = false; changed = true }
    }
    if (changed) feedGen++
  }
  function _liveText(sid) {
    var items = feeds[sid] || [], msg = _msgSeq[sid] || 0
    for (var i = items.length - 1; i >= 0; i--) if (items[i].liveText) return items[i]
    var item = { kind: "text", text: "", liveText: true, arrivedAt: Date.now(), msg: msg, mid: "live:" + Date.now() + ":" + items.length }
    _push(sid, item)
    return item
  }
  function _msgText(sid) {
    var items = feeds[sid] || [], msg = _msgSeq[sid] || 0
    for (var i = items.length - 1; i >= 0; i--)
      if (items[i].kind === "text" && items[i].msg === msg) return items[i]
    return null
  }
  // Counts assistant messages per session, so a reasoning block that stopped typing is still found by message_end.
  property var _msgSeq: ({})
  function _liveThink(sid, contentIndex, model) {
    var items = feeds[sid] || [], msg = _msgSeq[sid] || 0
    var fallback = null
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].kind === "think" && items[i].msg === msg) {
        if (items[i].contentIndex === contentIndex) {
          if (model) items[i].model = String(model)
          return items[i]
        }
        if (!fallback && items[i].liveThink && items[i].contentIndex === 0) fallback = items[i]
      }
    }
    if (fallback) {
      fallback.contentIndex = contentIndex
      if (model) fallback.model = String(model)
      return fallback
    }
    var item = { kind: "think", text: "thinking", full: "", liveThink: true, arrivedAt: Date.now(),
                 model: String(model || ""), contentIndex: contentIndex, msg: msg, mid: "think:" + Date.now() + ":" + contentIndex }
    _push(sid, item)
    return item
  }
  function _finishLiveThink(sid) {
    var items = feeds[sid] || [], changed = false
    for (var i = 0; i < items.length; i++)
      if (items[i].liveThink) { items[i].liveThink = false; changed = true }
    if (changed) feedGen++
  }

  // Selecting a session: pull its transcript AND its current changed files.
  // Sessions that had events while another one was on screen: their saved feed is behind.
  property var _unseen: ({})
  function feedReady(sid) { return (feeds[sid] || []).length > 0 && !_unseen[sid] }
  // Returns whether a fresh transcript is on its way; a session already up to date is shown as saved.
  function select(sid) {
    if (!sid || !String(sid).length) return false
    // A background fetch already on its way serves the selection too.
    var asked = !feedReady(sid) && (_prefetching === sid || send({ type: "get_entries", session: sid }))
    send({ type: "get_session_stats", session: sid })
    refreshChanges(sid)
    return asked
  }

  function refreshChanges(sid) {
    if (!sid) return
    changes[sid] = []
    changeErrors[sid] = send({ type: "get_changes", session: sid })
      ? "Waiting for source diff…" : "Diff unavailable: daemon disconnected"
    changesGen++
  }

  // Expand an assistant message's content blocks into feed items (mirror of the
  // nvim rail's msg_text): prose (text), collapsed thinking, and tool calls.
  function _expandAssistant(content, items, toolErrs, toolResults) {
    toolErrs = toolErrs || {}
    toolResults = toolResults || {}
    var c = content || []
    for (var i = 0; i < c.length; i++) {
      var b = c[i]
      if (b.type === "text" && b.text) {
        var txt = String(b.text).replace(/\s*<system-reminder>[\s\S]*?<\/system-reminder>\s*/g, "\n").trim()
        if (txt) items.push({ kind: "text", text: txt })
      } else if (b.type === "thinking") {
        var th = String(b.thinking || b.text || "")
        if (th.replace(/\s/g, "") !== "") {
          var mm = th.match(/\*\*([\s\S]*?)\*\*/) || th.match(/^\s*([^\n]+)/)
          // Keep the full reasoning (`full`) alongside the short header (`text`)
          // so the expanded view can show the entire thought process.
          items.push({ kind: "think",
                       text: (mm ? mm[1] : "thinking").replace(/\s+/g, " ").trim().slice(0, 90),
                       full: th.trim() })
        }
      } else if (b.type === "toolCall" || b.type === "tool_use") {
        var name = b.name || b.tool || "tool"
        var a = b.arguments || b.input || b.args || {}
        var resultInfo = toolResults[b.id] || { result: "", detailsText: "" }
        if (name === "edit" || name === "write" || name === "create" || name === "str_replace") {
          var p = a.path || a.file_path || a.filePath || ""
          var add = 0, del = 0
          if (name === "write" || name === "create") {
            add = a.content ? String(a.content).split("\n").length : 0
          } else if (a.edits && a.edits.length) {
            for (var ei = 0; ei < a.edits.length; ei++) {
              var ed = a.edits[ei]
              if (ed.newText) add += String(ed.newText).split("\n").length
              if (ed.oldText) del += String(ed.oldText).split("\n").length
            }
          } else {
            if (a.new_string) add += String(a.new_string).split("\n").length
            if (a.old_string) del += String(a.old_string).split("\n").length
          }
          items.push({ kind: "edit", tool: name, file: _base(p), path: p, add: add, del: del,
                       id: b.id, failed: toolErrs[b.id] === true, needle: _editNeedle(name, a),
                       argumentsText: _safeJson(a), result: resultInfo.result,
                       detailsText: resultInfo.detailsText, partial: false })
        } else if (name === "request_user_bash") {
          var ub = resultInfo.result
          items.push({ kind: "userbash", tool: name, id: b.id, command: String(a.command || ""),
                       reason: String(a.reason || ""), result: ub, text: ub,
                       argumentsText: _safeJson(a), detailsText: resultInfo.detailsText,
                       partial: false, failed: toolErrs[b.id] === true })
        } else if (name === "ask_user") {
          // The QUESTION AND ANSWER live here in the transcript (the answer is the
          // tool call's result) — render them as a persistent row, or the answered
          // question only ever existed as an optimistic push the next rebuild ate.
          var q = _askQuestion(a)
          var ans = _askAnswerText(resultInfo.result)
          items.push({ kind: "cmd", tool: "ask", id: b.id,
                       text: ans ? ("❯ " + q + "  ↳ " + _clip(ans)) : ("❯ " + q),
                       command: ans.length > 72 ? ans : "", argumentsText: _safeJson(a),
                       result: resultInfo.result, detailsText: resultInfo.detailsText,
                       partial: false, failed: toolErrs[b.id] === true })
        } else {
          items.push({ kind: "cmd", tool: name, text: toolHint(name, a), id: b.id,
                       failed: toolErrs[b.id] === true, argumentsText: _safeJson(a),
                       result: resultInfo.result, detailsText: resultInfo.detailsText, partial: false,
                       command: (name === "bash" || name === "shell") ? (a.command || a.cmd || "") : "" })
        }
      }
    }
  }

  // Reconstruct the active branch (leaf→root via parentId) into a flat feed.
  // Formatting only — takes the message tail (from here or from the worker) and builds
  // feed items. Cheap: it never sees more than CHAT_CAP messages.
  function _msgsToFeed(msgs, toolErrs, sid, toolResults) {
    toolErrs = toolErrs || {}
    toolResults = toolResults || {}
    var items = []
    for (var mi = 0; mi < msgs.length; mi++) {
      var msg = msgs[mi]
      var isLast = (mi === msgs.length - 1)
      var prevAborted = mi > 0 && msgs[mi - 1].role === "assistant" && msgs[mi - 1].stopReason === "aborted"
      var _from = items.length
      if (msg.role === "sessionTask") {
        items.push({ kind: "sys", tool: "task", taskAction: msg.action, taskTitle: msg.title,
                     outcome: msg.outcome, timestamp: msg.timestamp, clipped: msg._clipped === true,
                     text: (msg.action === "switch" ? "Task · " : "Finished · ") + msg.title + (msg.outcome ? " — " + msg.outcome : "") })
      } else if (msg.role === "userBashApproval") {
        items.push({ kind: "cmd", tool: "ask",
                     text: "❯ ! " + String(msg.command || "") + "  ↳ approved" })
      } else if (msg.role === "bashExecution") {
        items.push({ kind: "cmd", tool: "bash", text: toolHint("bash", {command: msg.command || ""}),
                     command: String(msg.command || ""), argumentsText: _safeJson({command: msg.command || ""}),
                     result: String(msg.output || ""), detailsText: _safeJson({exitCode: msg.exitCode,
                       cancelled: msg.cancelled === true, truncated: msg.truncated === true,
                       fullOutputPath: msg.fullOutputPath || "", excludeFromContext: msg.excludeFromContext === true}),
                     partial: false, failed: msg.cancelled === true || (msg.exitCode !== undefined && msg.exitCode !== 0) })
      } else if (msg.role === "custom") {
        if (msg.display !== false && msg.displayToUser !== false) {
          var customText = _contentText(msg.content)
          if (customText) items.push({ kind: "sys", tool: "info", text: customText,
                                       detailsText: msg.details !== undefined ? _safeJson(msg.details) : "" })
        }
      } else if (msg.role === "user") {
        var uc = msg.content || [], ut = ""
        for (var k = 0; k < uc.length; k++) if (uc[k].type === "text" && uc[k].text) ut += (ut ? "\n" : "") + uc[k].text
        ut = ut.replace(/\s*<system-reminder>[\s\S]*?<\/system-reminder>\s*/g, "\n").trim()
        ut = _foldSlashBody(ut)
        if (ut) {
          // Relayed prompts arrive sender-stamped by the daemon ("⇄ <name>" first
          // line, #84): lift the sender into the row instead of showing it as text.
          var sender = ""
          if (ut.indexOf("\u21c4 ") === 0) {
            var nl = ut.indexOf("\n")
            sender = (nl > 0 ? ut.slice(2, nl) : ut.slice(2)).trim()
            ut = nl > 0 ? ut.slice(nl + 1).trim() : ""
          }
          if (ut || sender) items.push({ kind: "user", text: ut, steered: prevAborted, sender: sender })
        }
      } else if (msg._compaction) {
        // sys, not cmd: compaction is housekeeping between turns — inlining it in
        // the following turn's card made its neighbors ("output truncated") read
        // as compaction failures.
        items.push({ kind: "sys", tool: "info", text: msg.fromHook === true || (msg.details && msg.details.strategy === "deterministic-auto-v3") ? "context rolled over" : "context compacted" })
      } else {
        _expandAssistant(msg.content, items, toolErrs, toolResults)
        // A failed assistant turn carries its reason on the MESSAGE, not the content —
        // it rendered as a bare "1 error" chip with nothing to read. Name it: a user
        // abort gets the interrupt grammar, anything else shows the provider's message.
        if (msg.stopReason === "aborted") {
          // Three different events share stopReason "aborted":
          //   mid-chain  → a steer redirected the turn and work continued (muted)
          //   trailing + we sent an abort recently → YOU interrupted (red ⏹)
          //   trailing, no abort of ours → something ELSE stopped it — another
          //     client, the orchestrator, or the agent tripping its own keybinds
          if (msg._stalledFor && msg._stallResending) {
            items.push({ kind: "cmd", tool: "info", text: "⏱ the model was silent for " + msg._stalledFor + "s; " + msg._stallResending })
          } else if (msg._stalledFor) {
            items.push({ kind: "cmd", tool: "error", text: "⏱ stalled — the model was silent for " + msg._stalledFor + "s, so the stall guard cancelled this turn" })
          } else if (!isLast) {
            items.push({ kind: "cmd", tool: "info", text: "· redirected mid-turn (steer)" })
          } else if (sid && _myAbortAt[sid] && (Date.now() - _myAbortAt[sid]) < 600000) {
            items.push({ kind: "cmd", tool: "error", text: "⏹ interrupted by you" })
          } else {
            items.push({ kind: "cmd", tool: "error", text: "⚡ aborted externally — another client or the agent itself stopped this turn" })
          }
        } else if (/^Anthropic stream stalled/.test(String(msg.errorMessage || "")) && (isLast ? isBusy(sid) : msgs[mi + 1].role === "assistant")) {
          // anthropic-stall-guard ends a ping-only stream so pi's own retry resends it; that recovers by itself.
          items.push({ kind: "cmd", tool: "info", text: "⏱ the model stream never started; " + (isLast ? "retrying automatically" : "retried automatically") })
        } else if (msg.stopReason === "error" || msg.errorMessage) {
          var em = String(msg.errorMessage || "unknown error")
          items.push({ kind: "cmd", tool: "error",
                       text: /abort/i.test(em) ? "⏹ interrupted — turn aborted (yours or a steer)"
                                               : "✗ " + em })
        } else if (msg.stopReason === "length") {
          // The reply hit the output cap: pi/Claude Code warn; silence read as a
          // complete answer that just… ended.
          items.push({ kind: "cmd", tool: "error", text: "⚠ response hit its output cap and was cut off — send “continue” to resume" })
        } else {
          // Every agent card must STATE ITS OUTCOME. A turn-closing assistant message
          // with tools but no prose (the ⟢-summary contract violated, usually after
          // tool errors) rendered as bare chips — say mechanically what happened.
          // isLast alone is NOT "the turn ended": mid-turn, the newest assistant message
          // is always last while more tool calls are still coming, so a running turn got
          // labelled as ended without a summary. A live session closes nothing.
          var closes = (isLast && _sessionStatus(sid) !== "streaming")
            || (msgs[mi + 1] && (msgs[mi + 1].role === "user" || msgs[mi + 1]._compaction))
          if (closes) {
            var ntools = 0, nerrs = 0, hastext = false
            for (var si = _from; si < items.length; si++) {
              var it = items[si]
              if (it.kind === "text") hastext = true
              if (it.kind === "cmd" || it.kind === "edit") { ntools++; if (it.failed) nerrs++ }
            }
            if (!hastext && ntools > 0)
              items.push({ kind: "cmd", tool: nerrs ? "error" : "info",
                           text: "· turn ended without a summary — " + ntools + " tool call" + (ntools > 1 ? "s" : "")
                               + (nerrs ? " (" + nerrs + " failed)" : "") })
            else if (!hastext && ntools === 0)
              items.push({ kind: "cmd", tool: "info", text: "· turn produced no output" })
          }
        }
      }
      for (var ti = _from; ti < items.length; ti++) {
        if (msg.role === "assistant" && msg.model && !items[ti].model)
          items[ti].model = String(msg.model)
        // (message id, nth item OF THAT MESSAGE) — `ti` alone is the index into the
        // whole items array, which slides with the window and is not an identity.
        if (msg._mid && !items[ti].mid) items[ti].mid = msg._mid + ":" + (ti - _from)
      }
    }
    return _coalesce(items)
  }

  property string _feedSid: ""
  function _entriesToFeed(entries, leafId, olderTasks) {
    var byid = {}
    for (var i = 0; i < entries.length; i++) if (entries[i].id) byid[entries[i].id] = entries[i]
    var cur = leafId
    if (!cur && entries.length) cur = entries[entries.length - 1].id
    var chain = [], seen = {}
    while (cur && byid[cur] && !seen[cur]) { seen[cur] = true; chain.push(byid[cur]); cur = byid[cur].parentId }
    for (var oi = (olderTasks || []).length - 1; oi >= 0; oi--) if (!seen[olderTasks[oi].id]) chain.push(Object.assign({ _older: true }, olderTasks[oi]))
    // Collect user/assistant messages chronologically, then only format the TAIL —
    // a big transcript (3000+ entries / 7MB) is otherwise multi-second to expand.
    var msgs = [], toolErrs = {}, toolResults = {}, stalledFor = 0
    for (var j = chain.length - 1; j >= 0; j--) {
      var e = chain[j]
      // Failed tool calls: the isError flag lives on the toolResult MESSAGE, not the
      // call — collect per callId so the call's row can render as a failure.
      if (e.type === "message" && e.message && e.message.role === "toolResult") {
        if (e.message.toolCallId) {
          if (e.message.isError) toolErrs[e.message.toolCallId] = true
          toolResults[e.message.toolCallId] = {
            result: _contentText(e.message.content),
            detailsText: e.message.details !== undefined ? _safeJson(e.message.details) : ""
          }
        }
        continue
      }
      // Compaction is a fact about the conversation; pi/Claude Code both mark it.
      if (e.type === "compaction") {
        msgs.push({ role: "assistant", content: [], _compaction: true, fromHook: e.fromHook, details: e.details, _mid: e.id })
        continue
      }
      if (e.type === "custom" && e.customType === "cockpit-session-task" && e.data
          && (e.data.action === "switch" || e.data.action === "finish") && typeof e.data.title === "string" && e.data.title.trim()) {
        msgs.push({ role: "sessionTask", action: e.data.action, title: e.data.title.trim(),
                    outcome: typeof e.data.outcome === "string" ? e.data.outcome : "", timestamp: e.timestamp || "", _mid: e.id, _clipped: e._older === true })
        continue
      }
      if (e.type === "custom" && e.customType === "stall-guard-abort") {
        stalledFor = (e.data && e.data.seconds) || 1
        continue
      }
      if (e.type === "custom" && e.customType === "cockpit-user-bash-approval"
          && e.data && e.data.decision === "approved") {
        msgs.push({ role: "userBashApproval", command: e.data.command || "", _mid: e.id })
        continue
      }
      if (e.type === "custom_message" && e.customType === "stall-guard" && msgs.length && msgs[msgs.length - 1]._stalledFor) {
        var resend = /resends automatically at ([\d:]+)|goes out in about (\d+ minutes?)/.exec(String(e.content || ""))
        // Folded into the stall's line: recovering on its own is not an error the user must act on.
        if (resend) {
          msgs[msgs.length - 1]._stallResending = resend[1] ? "resending automatically at " + resend[1] : "your message goes out in about " + resend[2]
          continue
        }
      }
      if (e.type === "custom_message" && e.display !== false && e.displayToUser !== false) {
        msgs.push({ role: "custom", customType: e.customType, content: e.content,
                    details: e.details, display: true, _mid: e.id })
        continue
      }
      if (e.type === "message" && e.message && (e.message.role === "user" || e.message.role === "assistant"
          || e.message.role === "custom" || e.message.role === "bashExecution")) {
        // Stamp the entry id onto the message: feed rows need an identity that survives
        // the CHAT_CAP window sliding, or every row's INDEX shifts by one per new message
        // and anything keyed on it (the cursor, expanded groups) lands on a neighbour.
        e.message._mid = e.id
        if (e.message.role === "assistant") {
          if (stalledFor && e.message.stopReason === "aborted") e.message._stalledFor = stalledFor
          stalledFor = 0
        }
        msgs.push(e.message)
      }
    }
    var CHAT_CAP = 60
    var capStart = Math.max(0, msgs.length - CHAT_CAP)
    var visibleMsgs = []
    for (var mi = 0; mi < capStart; mi++)
      if (msgs[mi].role === "sessionTask") visibleMsgs.push(Object.assign({}, msgs[mi], { _clipped: true }))
    visibleMsgs = visibleMsgs.concat(msgs.slice(capStart))
    return _msgsToFeed(visibleMsgs, toolErrs, _feedSid, toolResults)
  }

  // Collapse runs of 3+ consecutive same-tool calls into one group item.
  function _coalesce(items) {
    var out = [], i = 0
    while (i < items.length) {
      var it = items[i]
      if (it.kind === "cmd" && it.tool) {
        var j = i
        while (j < items.length && items[j].kind === "cmd" && items[j].tool === it.tool) j++
        if (j - i >= 3) {
          var cmds = []
          for (var k = i; k < j; k++) cmds.push(items[k])
          out.push({ kind: "group", tool: it.tool, cmds: cmds, mid: it.mid, model: it.model || "" })
          i = j
          continue
        }
      }
      out.push(it)
      i++
    }
    return out
  }

  // agentd trims a get_entries reply to its last entries before relaying, so what lands
  // here is a few MB rather than the whole history — parsing it inline is fine.
  //
  // It was NOT fine before that trim, and the failure was subtle: pi returns ~20MB for a
  // long-running session, and Quickshell's socket reader truncates the line about 23KB
  // short, so the json never parsed on ANY thread. A WorkerScript detour only moved the
  // failure — and handing it a 20MB string aborted the process outright.
  readonly property int maxLineBytes: 32 * 1024 * 1024
  function onLine(data, sockIdx) {
    if (data.length > maxLineBytes) return
    let m
    try { m = JSON.parse(data) } catch (e) { return }
    if (!m) return
    const t = m.type
    if (t === "roster") {
      var si = sockIdx || 0
      _rosters[si] = m.sessions || []
      // Daemon-level health (boot self-check): "" = fine; anything else is a broken
      // pi contract every session on that daemon shares — surface it, loudly.
      var hh = _health
      if (String(m.health || "") !== String(hh[si] || "")) { hh[si] = String(m.health || ""); _health = hh; healthGen++ }
      _noteReported(si)
      _rebuildSessions()
      if (selectedSession && _sockOf[selectedSession] === si && !(feeds[selectedSession] || []).length)
        refreshEntries(selectedSession)
      if (!_prefetching && !prefetchNext.running) prefetchNext.restart()
      _reconcileCurrentTools()
      // Rosters are authoritative for asks: clearing used to depend solely on
      // catching the ask_answered event, so a rail that was relaunching or
      // disconnected at that moment kept a ghost card forever — which hides
      // the composer. Prune any ask no daemon still claims.
      var claimed = {}
      for (var rsi in _rosters) {
        var lst = _rosters[rsi] || []
        for (var rj = 0; rj < lst.length; rj++) if (lst[rj].ask) claimed[lst[rj].name] = true
      }
      var prunedAsk = false
      var a2 = asks
      for (var ak in a2) if (!claimed[ak]) { delete a2[ak]; prunedAsk = true }
      if (prunedAsk) { asks = a2; askGen++ }
      return
    }
    if (t === "response" && m.command === "abort") {
      if (isInterrupting(m.session)) {
        if (m.success) { _confirmInterrupt(m.session); _flushQueue(m.session) }
        else {
          _clearPending(m.session)
          _push(m.session, { kind: "cmd", tool: "error", text: "interrupt failed: " + String(m.error || "no confirmation") })
        }
      }
      return
    }
    if (t === "response" && (m.command === "prompt" || m.command === "steer") && String(m.id || "").indexOf("cockpit-send:") === 0) {
      _echoDelivery(m.session, m.id, !m.success ? "failed" : (m.data || {}).disposition === "handled" ? "handled" : "accepted")
      if (!m.success) {
        _clearPending(m.session)
        _steerPending[m.session] = (_steerPending[m.session] || []).filter(entry => entry.id !== m.id)
        _push(m.session, { kind: "cmd", tool: "error", text: "not delivered — " + String(m.error || "Pi rejected the message") })
      }
      return
    }
    if (t === "response" && m.command === "prompt" && String(m.id || "").indexOf("cockpit-task:") === 0) {
      if (m.session === selectedSession && m.success) refreshEntries(m.session)
      if (!m.success) _push(m.session, { kind: "cmd", tool: "error", text: "task change failed: " + String(m.error || "unknown error") })
      return
    }
    if (t === "response" && m.command === "get_entries") {
      if (m.success && m.session) _noteActivity(_activityFromEntries(m.session, (m.data || {}).entries || []))
      var background = m.session === _prefetching
      if (background) { _prefetching = ""; prefetchNext.restart() }
      if (!m.success && _unseen[m.session] === "fetching") _unseen[m.session] = true
      if (m.session === selectedSession || (m.success && !feedReady(m.session))) {
        onEntries(m, m.session !== selectedSession)
        // "fetching" means no event arrived since the background refetch was sent.
        if (m.success && (m.session === selectedSession || _unseen[m.session] === "fetching")) { var u = _unseen; delete u[m.session]; _unseen = u }
        entriesLoaded(m.session)
      }
      return
    }
    if (t === "response" && m.command === "get_session_stats" && m.success === true && m.session) {
      _setFeedValue(m.session, "session-usage", _usageItem(m.data))
      return
    }
    if (t === "response" && m.command === "set_model" && m.session) {
      modelChangeResult(m.session, m.success === true,
        m.success ? String(m.data.id) : String(m.error || "Model change failed"))
      return
    }
    if (t === "response" && m.command === "get_available_models" && m.session) {
      _availableModels.set(m.session, (m.data && m.data.models) || [])
      availableModelsGen++
      return
    }
    const sid = m.session
    if (!sid) return
    // Streaming and tool progress never reach the transcript, so they leave a background copy current.
    if (sid !== selectedSession && !_unsaved.has(t)) {
      _unseen[sid] = true
      if ((t === "message_end" || t === "agent_end") && (feeds[sid] || []).length && _refreshQueue.indexOf(sid) < 0) {
        _refreshQueue.push(sid)
        if (!_prefetching && !prefetchNext.running) prefetchNext.restart()
      }
    }
    // pi died: its queue and any message it had not yet written are gone with it.
    if (t === "reconnecting") {
      _setFeedValue(sid, "pi-queue", null)
      _clearPending(sid)
      delete _steerPending[sid]
      for (const echo of (_localEcho[sid] || []))
        if (!echo.settled && echo.delivery !== "failed") _echoDelivery(sid, echo.id, "failed")
      return
    }
    if (t === "message_start" && m.message && m.message.role === "assistant") _msgSeq[sid] = (_msgSeq[sid] || 0) + 1
    if (sid === selectedSession) {
      if (t === "message_start" && m.message && m.message.role === "assistant") {
        _finishLiveText(sid)
        _finishLiveThink(sid)
      } else if (t === "message_start" && m.message && m.message.role === "custom"
                 && m.message.display !== false && m.message.displayToUser !== false) {
        var shown = _contentText(m.message.content)
        if (shown) _push(sid, { kind: "sys", tool: "info", text: shown,
                                detailsText: m.message.details !== undefined ? _safeJson(m.message.details) : "" })
      } else if (t === "message_start" && m.message && m.message.role === "bashExecution") {
        _push(sid, { kind: "cmd", tool: "bash", text: toolHint("bash", {command:m.message.command || ""}),
                     command: String(m.message.command || ""), argumentsText: _safeJson({command:m.message.command || ""}),
                     result: String(m.message.output || ""), detailsText: _safeJson({exitCode:m.message.exitCode,
                       cancelled:m.message.cancelled === true, truncated:m.message.truncated === true}),
                     partial: false, failed: m.message.cancelled === true || (m.message.exitCode !== undefined && m.message.exitCode !== 0) })
      } else if (t === "message_update" && m.assistantMessageEvent) {
        var delta = m.assistantMessageEvent
        if (delta.type === "text_start") {
          _finishLiveThink(sid)
          var start = _liveText(sid)
          if (start.text.length) start.text += "\n\n"
        } else if (delta.type === "text_delta") {
          _liveText(sid).text += String(delta.delta || "")
          feedGen++
        } else if (delta.type === "thinking_start") {
          _liveThink(sid, Number(delta.contentIndex) || 0, m.message && m.message.model)
        } else if (delta.type === "thinking_delta") {
          var thought = _liveThink(sid, Number(delta.contentIndex) || 0, m.message && m.message.model)
          thought.full += String(delta.delta || "")
          if (!thought._hasHeading) {
            var headSlice = thought.full.length > 512 ? thought.full.slice(0, 512) : thought.full
            var boldHeading = headSlice.match(/\*\*([\s\S]*?)\*\*/)
            if (boldHeading) {
              thought.text = boldHeading[1].replace(/\s+/g, " ").trim().slice(0, 90)
              thought._hasHeading = true
            } else {
              var lineHeading = headSlice.match(/^\s*([^\n]+)/)
              thought.text = (lineHeading ? lineHeading[1] : "thinking").replace(/\s+/g, " ").trim().slice(0, 90)
              if (thought.full.length > 512) thought._hasHeading = true
            }
          }
          feedGen++
        } else if (delta.type === "toolcall_start" || delta.type === "toolcall_delta") {
          if (delta.type === "toolcall_start") { _finishLiveThink(sid); _finishLiveText(sid) }
          var call = delta.partial && delta.partial.content ? delta.partial.content[Number(delta.contentIndex) || 0] : null
          if (call && call.name) {
            _setFeedValue(sid, "toolcall-preview", { kind: "cmd", tool: call.name, id: "toolcall-preview",
                                                    text: toolHint(call.name, call.arguments || {}) + " …" })
            if (_curToolId.get(sid) !== "toolcall-preview") { _curToolId.set(sid, "toolcall-preview"); curToolGen++ }
          }
        }
      } else if (t === "message_end" && m.message && m.message.role === "assistant") {
        _clearToolPreview(sid)
        var textItems = []
        _expandAssistant(m.message.content, textItems)
        var prose = textItems.filter(function(item) { return item.kind === "text" }).map(function(item) { return item.text }).join("\n\n")
        if (prose.length) {
          var existingText = _msgText(sid)
          if (existingText) { existingText.text = prose; feedGen++ }
          else _liveText(sid).text = prose
        }
        var endedContent = m.message.content || []
        for (var endedIndex = 0; endedIndex < endedContent.length; endedIndex++) {
          if (endedContent[endedIndex].type !== "thinking") continue
          var fullThought = String(endedContent[endedIndex].thinking || endedContent[endedIndex].text || "")
          if (!fullThought.trim()) continue
          var liveThought = _liveThink(sid, endedIndex, m.message.model)
          liveThought.full = fullThought.trim()
          var thoughtHeading = liveThought.full.match(/\*\*([\s\S]*?)\*\*/) || liveThought.full.match(/^\s*([^\n]+)/)
          liveThought.text = (thoughtHeading ? thoughtHeading[1] : "thinking").replace(/\s+/g, " ").trim().slice(0, 90)
        }
        _finishLiveText(sid)
        _finishLiveThink(sid)
      }
    }
    // Recency: any session-tagged event is activity. Silent (no gen bump) — the
    // roster re-sorts on the daemon's own roster pushes, which land at exactly
    // the status boundaries where order should change.
    _lastAct.set(sid, Date.now())
    if (t === "message_end" && m.message && m.message.role === "assistant") {
      _editWhy = Object.assign({}, _editWhy, _whyByCall(m.message))
      for (var rb of m.message.content || [])
        if (rb.type === "toolCall" && _isReview(rb.arguments && rb.arguments.path) && rb.arguments.content) _reviewText[rb.id] = String(rb.arguments.content)
      _noteActivity([_summaryActivity(sid, m.message, Date.now())])
    }
    if (t === "message_end" && m.message && m.message.role === "user") _noteActivity([_promptActivity(sid, m.message, Date.now())])
    // The daemon is talking about this session, so its real status is authoritative now.
    if (t === "agent_end") {
      root._confirmInterrupt(sid)
      var ends = _runEndedAt; ends[sid] = Date.now(); _runEndedAt = ends
      lostEchoCheck.restart()
    }
    if (t === "agent_end" || t === "error" || (t === "turn_end" && !isInterrupting(sid))) root._clearPending(sid)
    if (t === "agent_end") { _clearToolPreview(sid); _curTool.delete(sid); curToolGen++ }
    if (t === "agent_end" && ((_transients[sid] || {}).compact || {}).tool === "info") _clearTransient(sid, "compact")
    // The whole turn is over (completed or aborted) → the next queued message goes out.
    if (t === "agent_end") root._flushQueue(sid)
    // A daemon bounce (undeliverable prompt, lineage refusal) was invisible — the send
    // echoed optimistically and then nothing. Surface it as a feed row.
    if (t === "error" && m.error) {
      var failedIntents = Object.assign({}, _answerIntents)
      delete failedIntents[sid]; _answerIntents = failedIntents
      _push(sid, { kind: "cmd", tool: "error", text: String(m.error) })
      if (String(m.error).indexOf("not delivered:") === 0) {
        var unconfirmed = (_localEcho[sid] || []).filter(entry => entry.delivery === "pending")
        if (unconfirmed.length === 1) {
          _echoDelivery(sid, unconfirmed[0].id, "failed")
          _steerPending[sid] = (_steerPending[sid] || []).filter(entry => entry.id !== unconfirmed[0].id)
        }
      }
    }
    // Strand fallback: the turn ended too soon after a steer to have consumed it, so
    // pi dropped the message. Re-send it as a fresh prompt (already echoed in the feed).
    if (t === "turn_end" || t === "agent_end") {
      var pendingSteers = _steerPending[sid]
      var steers = Array.isArray(pendingSteers) ? pendingSteers : (pendingSteers ? [pendingSteers] : [])
      delete _steerPending[sid]
      for (var spi = 0; spi < steers.length; spi++) {
        var sp = steers[spi]
        if ((Date.now() - sp.at) < steerGraceMs)
          send({ type: "prompt", session: sid, message: sp.text })
        else
          _settleEcho(sid, sp.text)
      }
    }

    if (t === "prompt_accepted") {
      var accepted = String(m.message || "")
      if (accepted.length) {
        var echoed = (_localEcho[sid] || []).some(entry => entry.text === accepted)
        if (!echoed) {
          _push(sid, { kind: "user", text: accepted, steered: m.steered === true })
        } else if (m.steered === true) {
          var acceptedRows = feeds[sid] || []
          for (var ar = acceptedRows.length - 1; ar >= 0; ar--) {
            if (acceptedRows[ar].kind === "user" && acceptedRows[ar].text === accepted) {
              acceptedRows[ar].steered = true; feedGen++; break
            }
          }
        }
      }
      return
    }
    if (t === "goal_set") {
      var goal = String(m.goal || "")
      _setTransient(sid, "goal-receipt", "info",
                    goal.length ? "↳ goal pinned (watchdog on): " + goal : "↳ goal cleared", 60000)
      return
    }
    if (t === "plan_set") {
      var plan = String(m.plan || "")
      _setTransient(sid, "plan-receipt", "info",
                    plan.length ? "↳ plan bound: " + plan : "↳ plan cleared", 60000)
      return
    }
    if (t === "ask_answered") {
      var intent = _answerIntents[sid] || ""
      var intents = Object.assign({}, _answerIntents); delete intents[sid]; _answerIntents = intents
      var label = m.cancelled ? (intent === "discussing" ? "discussing instead" : "cancelled")
                : (m.confirmed !== undefined ? (m.confirmed ? "approved" : "declined")
                : (m.value !== undefined ? String(m.value) : ""))
      var asked = asks[sid]
      var bp = userBashPayload(asked)
      var liveAsk = (feeds[sid] || []).slice().reverse().find(it => it.kind === "cmd" && it.tool === "ask" && it.partial)
      if (label && !bp && liveAsk) {
        liveAsk.text = liveAsk.text.split("  ↳ ")[0] + "  ↳ " + label
        feedGen++
      } else if (label && !bp) {
        // Carry the QUESTION with the echo: the card vanishes on answer, so a bare
        // "↳ approved" left no trace of what was approved — consecutive answers read
        // as one duplicated reply.
        var q = asked ? String(asked.title || asked.message || "").split("\n")[0] : ""
        if (q.length > 72) q = q.slice(0, 71) + "…"
        var echo = "↳ " + label + (q ? " — " + q : "")
        var echoes = _answerEchoes
        var list = (echoes[sid] || []).slice(-4)
        list.push({ text: echo, at: Date.now(), q: q })
        echoes[sid] = list
        _answerEchoes = echoes
        _push(sid, { kind: "user", text: echo })
      }
      var answered = asks; delete answered[sid]; asks = answered; askGen++
      if (intent) askAnswered(sid)
      return
    }
    if (t === "extension_ui_request") {
      var mm = m.method
      if (mm === "confirm" || mm === "select" || mm === "input" || mm === "editor") {
        var isNew = !asks[sid] || asks[sid].id !== m.id
        if (isNew) {
          var intents = Object.assign({}, _answerIntents); delete intents[sid]; _answerIntents = intents
        }
        var na = asks; na[sid] = m; asks = na; askGen++
        if (isNew) askRaised(sid, String(m.title || m.message || "needs your input"))
      }
      if (mm === "notify") {
        var notifyTool = m.notifyType === "error" ? "error" : (m.notifyType === "warning" ? "warning" : "info")
        _setFeedValue(sid, "extension-notify:" + String(m.id || Date.now()),
          { kind: "sys", tool: notifyTool, text: String(m.message || "") })
      } else if (mm === "setStatus") {
        _setFeedValue(sid, "extension-status:" + String(m.statusKey || ""),
          m.statusText === undefined ? null : { kind: "sys", tool: "status", text: String(m.statusText) })
      } else if (mm === "setWidget") {
        var widgetText = Array.isArray(m.widgetLines) ? m.widgetLines.join("\n") : ""
        _setFeedValue(sid, "extension-widget:" + String(m.widgetKey || ""),
          m.widgetLines === undefined ? null : { kind: "sys", tool: "widget", text: widgetText,
            placement: String(m.widgetPlacement || "") })
      } else if (mm === "setTitle") {
        _setFeedValue(sid, "extension-title", { kind: "sys", tool: "title", text: String(m.title || "") })
      }
      return
    }
    if (t === "queue_update") {
      var steeringQueue = m.steering || [], followUpQueue = m.followUp || []
      if (!steeringQueue.length && !followUpQueue.length) _setFeedValue(sid, "pi-queue", null)
      else {
        var queueLines = []
        for (var sq = 0; sq < steeringQueue.length; sq++) queueLines.push("steer: " + String(steeringQueue[sq]))
        for (var fq = 0; fq < followUpQueue.length; fq++) queueLines.push("follow-up: " + String(followUpQueue[fq]))
        _setFeedValue(sid, "pi-queue", { kind: "cmd", tool: "queue",
          text: "queued · " + steeringQueue.length + " steer · " + followUpQueue.length + " follow-up",
          command: queueLines.join("\n\n") })
      }
      return
    }
    if (t === "changes" || (t === "response" && m.command === "get_changes" && !m.success)) {
      if (_sockOf[sid] !== (sockIdx || 0)) return
      for (var ci = 0; ci < sessions.length; ci++)
        if ((sessions[ci].id === sid || sessions[ci].name === sid) && m.cwd && sessions[ci].cwd !== m.cwd) return
      changeErrors[sid] = m.error ? "Diff unavailable: " + m.error : ""
      changes[sid] = m.error ? [] : (m.files || _parseChanges(m.diff || ""))
      changesCwd[sid] = m.cwd || ""
      changesGen++
      return
    }
    if (t === "tool_execution_start") {
      _clearToolPreview(sid)
      const tn = m.toolName || ""
      const args = m.args || {}
      if (tn === "open_in_nvim" && args.path)
        root.openInNvimRequested(sid, String(args.path), Math.max(1, Number(args.line) || 1), Math.max(1, Number(args.column) || 1))
      _curTool.set(sid, AgentActivity.classify(tn, args))
      _curToolAt.set(sid, Date.now())
      _curToolLive.set(sid, true)
      _curToolId.set(sid, m.toolCallId || "")
      curToolGen++
      if (tn === "session_task" && (args.action === "switch" || args.action === "finish") && String(args.title || "").trim())
        _noteActivity([_taskActivity(sid, args.action, String(args.title).trim(), Date.now())])
      if (tn === "ask_user") {
        _noteActivity([{ key: "ask:" + m.toolCallId, sid: sid, at: Date.now(), kind: "ask", text: _askQuestion(args) }])
        _push(sid, { kind: "cmd", tool: "ask", text: "❯ " + _askQuestion(args), command: "", id: m.toolCallId,
                     argumentsText: _safeJson(args), result: "", detailsText: "", partial: true, failed: false })
      } else if (tn === "edit" || tn === "write" || tn === "create" || tn === "str_replace") {
        _push(sid, { kind: "edit", tool: tn, file: _base(args.path || ""), path: args.path || "",
                     add: (tn === "write" || tn === "create") && args.content ? String(args.content).split("\n").length : 0,
                     del: 0, id: m.toolCallId, needle: _editNeedle(tn, args),
                     argumentsText: _safeJson(args), result: "", detailsText: "", partial: true, failed: false })
      } else {
        // bash/mcp/grep/read/… → one-line hint; keep the raw payload so the row
        // can EXPAND: bash shows its command, agent_* shows target + full message.
        var raw = ""
        if (tn === "bash" || tn === "shell") raw = args.command || args.cmd || ""
        else if (tn === "agent_send" || tn === "agent_steer")
          raw = "to: " + (args.agent || "?") + "\n\n" + (args.message || "")
        else if (tn === "agent_spawn")
          raw = "dir: " + (args.dir || "?") + (args.name ? "\nname: " + args.name : "")
              + (args.profile ? "\nprofile: " + args.profile : "") + (args.detached ? "\ndetached: true" : "")
              + (args.prompt ? "\n\nseed prompt:\n" + args.prompt : "")
        _push(sid, { kind: "cmd", tool: tn, text: toolHint(tn, args), command: raw, id: m.toolCallId,
                     argumentsText: _safeJson(args), result: "", detailsText: "", partial: true, failed: false })
      }
    } else if (t === "tool_execution_update") {
      var updated = _findToolItem(sid, m.toolCallId)
      if (updated) {
        var partialFields = _resultFields(m.partialResult, true)
        updated.result = partialFields.result
        updated.detailsText = partialFields.detailsText
        updated.partial = true
        feedGen++
      }
    } else if (t === "auto_retry_start") {
      _setTransient(sid, "retry", "info",
                    "↻ retrying (" + (m.attempt || 1) + "/" + (m.maxAttempts || "?") + ") — "
                    + _clip(String(m.errorMessage || "transient provider error")), 180000)
    } else if (t === "auto_retry_end") {
      _clearTransient(sid, "retry")
      if (m.success === false)
        _setTransient(sid, "retry", "error", "✗ retries exhausted — " + _clip(String(m.finalError || "provider error")), 120000)
    } else if (t === "compaction_start") {
      _setTransient(sid, "compact", "info", "· compacting context…", 300000, true)
      var cm = _compacting; cm[sid] = Date.now(); _compacting = cm; curToolGen++
    } else if (t === "compaction_end") {
      _clearTransient(sid, "compact")
      var cm2 = _compacting; delete cm2[sid]; _compacting = cm2; curToolGen++
      // Only FAILURE gets a transient. The success marker already arrives as a
      // `compaction` event in the transcript and renders as its own card at the
      // boundary; a tail transient duplicated it 60s and read as a stray message.
      // policy-reset compacts without the summary when the run settles, so this refusal recovers.
      if (/request was blocked|Usage Policy/i.test(String(m.errorMessage || "")))
        _setTransient(sid, "compact", "info", "· the provider refused the summary; the context is compacted without one when this run ends", 300000)
      else if (m.errorMessage)
        _setTransient(sid, "compact", "error",
                      "✗ compaction failed — " + _clip(String(m.errorMessage)), 60000)
    } else if (t === "extension_error") {
      _setTransient(sid, "ext:" + _clip(String(m.error || m.message || "")).slice(0, 24), "error",
                    "✗ extension error — " + _clip(String(m.error || m.message || "unknown")), 120000)
    } else if (t === "tool_aborted") {
      _setTransient(sid, "toolkill", "error",
                    "⨯ killed the running tool call (" + (m.killed || 0) + " process" + ((m.killed || 0) === 1 ? "" : "es") + ") — the turn continues", 60000)
    } else if (t === "tool_execution_end") {
      if (m.toolName === "session_task" && sid === selectedSession) refreshEntries(sid)
      _curToolLive.delete(sid)
      _curToolId.delete(sid)
      curToolGen++
      const det = m.result && m.result.details
      const failed = m.isError === true || !!(m.result && m.result.isError)
      var activity = _findToolItem(sid, m.toolCallId)
      var finalFields = _resultFields(m.result, false)
      if (activity) {
        activity.result = finalFields.result
        activity.detailsText = finalFields.detailsText
        activity.partial = false
        activity.failed = failed
        if (activity.tool === "ask") {
          var answer = _askAnswerText(finalFields.result)
          if (answer) activity.text = activity.text.split("  ↳ ")[0] + "  ↳ " + _clip(answer)
        }
        feedGen++
      }
      if (!activity && m.toolName === "edit" && det && det.patch) {
        var patchPath = String(det.patch).match(/^\+\+\+ (.+)$/m)
        if (patchPath) activity = { kind: "edit", path: patchPath[1] }
      }
      if (!failed && activity && activity.kind === "edit" && _isCodeEdit(String(activity.path || ""))) {
        var le = _lastEdit; le[sid] = String(activity.path); _lastEdit = le
        var location = Number(det && det.firstChangedLine) || 0
        var added = det && det.diff ? String(det.diff).split("\n").reduce(function(lines, text) {
          var match = text.match(/^\+\s*(\d+) /)
          if (match) lines.push(Number(match[1]))
          return lines
        }, []) : null
        if (added === null && (activity.tool === "write" || activity.tool === "create"))
          added = Array.from({length: activity.add || 0}, (_, row) => row + 1)
        if (added && added.length) location = added[0]
        root.fileActivity(sid, String(activity.path), location, String(activity.needle || ""), added, String(m.toolCallId || ""))
      }
      if (det && det.diff && activity) {
        const ad = _countDiff(det.diff)
        activity.add = ad[0]
        activity.del = ad[1]
        feedGen++
      }
      if (!failed && activity && activity.kind === "edit" && _isCodeEdit(String(activity.path || ""))) {
        var editRow = _editActivity(sid, m.toolCallId, Date.now(), activity.path, det, _reviewText[m.toolCallId] || "", _editWhy[m.toolCallId], activity.tool === "write" || activity.tool === "create")
        var whys = _editWhy; delete whys[m.toolCallId]; delete _reviewText[m.toolCallId]
        if (!editRow.add && !editRow.del) { editRow.add = activity.add || 0; editRow.del = activity.del || 0 }
        _noteActivity([editRow])
      }
    } else if (t === "agent_end" && sid === selectedSession) {
      refreshEntries(sid)
      send({ type: "get_session_stats", session: sid })
      sessionSettled(sid)
    }
  }

  // get_entries response → rebuild the session's feed from the full transcript.
  function onEntries(m, background) {
    if (!m.data || !m.data.entries) return
    var esid = m.session
    if (!esid) return
    var am = _entriesAskedAt; delete am[esid]; _entriesAskedAt = am
    _feedSid = esid
    var rebuilt = _entriesToFeed(m.data.entries, m.data.leafId, m.data.olderTasks)
    var liveItems = (feeds[esid] || []).filter(function(item) {
      if (!(item.liveText || item.liveThink || item.liveDirective || item.partial === true)) return false
      var rebuiltTool = item.partial === true ? _toolItemInRows(rebuilt, item.id) : null
      if (!rebuiltTool) return true
      rebuiltTool.result = item.result
      rebuiltTool.detailsText = item.detailsText
      rebuiltTool.partial = true
      rebuiltTool.failed = item.failed
      if (!rebuiltTool.command && item.command) rebuiltTool.command = item.command
      return false
    })
    feeds[esid] = rebuilt.concat(liveItems)
    // Answer echoes are a BRIDGE, not history (same contract as the interrupt
    // marks below): pi's transcript renders the answered ask itself once the
    // toolResult lands ("❯ question ↳ answer"), so an echo re-appended past that
    // point duplicates the answer at the bottom of every later rebuild — hard
    // 60s cap, exactly like the marks' never-caught-up guard.
    // An echo is spent as soon as the rebuilt transcript renders the answered
    // ask itself ("❯ question ↳ answer") — and, regardless, after 10s. It exists
    // only to bridge the rebuild that would otherwise eat the just-pushed echo;
    // user-bash approvals never produce a transcript ask row (the command renders
    // as its own bash card), so a long clock meant the echo kept re-appending
    // BELOW newer turns on every rebuild. Brief and gone beats sticky and wrong.
    var answers = (_answerEchoes[esid] || []).filter(a => {
      if (typeof a !== "object" || (Date.now() - (a.at || 0)) >= 10000) return false
      var qkey = String(a.q || "").slice(0, 40)
      if (!qkey.length) return true
      for (var fi = 0; fi < feeds[esid].length; fi++) {
        var it = feeds[esid][fi]
        if (it.kind === "cmd" && it.tool === "ask"
            && String(it.text || "").indexOf("↳") >= 0
            && String(it.text || "").indexOf(qkey) >= 0) return false
      }
      return true
    })
    var ne = _answerEchoes
    if (answers.length) ne[esid] = answers; else delete ne[esid]
    _answerEchoes = ne
    for (var ai = 0; ai < answers.length; ai++)
      feeds[esid].push({ kind: "user", text: answers[ai].text })
    // Interrupt markers are a BRIDGE, not history: pi records the aborted turn
    // itself (stopReason → the "⏹ interrupted" item), so once the rebuilt feed
    // carries any interrupt row the marks are duplicates — drop them for good.
    // Before that they re-append FIRST, echoes second: the user's just-steered
    // message is the newest thing they did.
    var mks = _marks[esid] || []
    if (mks.length) {
      // A mark bridges rebuilds only until pi's own stopReason row lands — and if the
      // abort never reached a turn (dead pi), that row never comes, so a hard 60s cap
      // keeps a mark from re-appending forever after every later message.
      var caughtUp = false
      for (var fi = 0; fi < feeds[esid].length && !caughtUp; fi++) {
        // Any abort-derived row counts: once later messages exist, pi's own
        // row renders as the mid-chain steer marker, not "⏹ interrupted".
        var mt = String(feeds[esid][fi].text || "")
        caughtUp = mt.indexOf("⏹ interrupted") === 0 || mt.indexOf("· redirected mid-turn") === 0
                   || mt.indexOf("⚡ aborted externally") === 0 || mt.indexOf("⏱ stalled") === 0
      }
      mks = caughtUp ? [] : mks.filter(mm => (Date.now() - (mm.at || 0)) < 60000)
      var nm = _marks
      if (mks.length) nm[esid] = mks; else delete nm[esid]
      _marks = nm
    }
    for (var mi = 0; mi < mks.length; mi++)
      feeds[esid].push({ kind: "cmd", tool: "error", text: mks[mi].text !== undefined ? mks[mi].text : mks[mi] })
    var trs = _transients[esid] || {}
    for (var tk in trs) {
      if (Date.now() - trs[tk].at > trs[tk].ttl) { _clearTransient(esid, tk); continue }
      // Visible transients are live rows that already survived the rebuild.
      if (trs[tk].quiet) feeds[esid].push({ kind: "cmd", tool: trs[tk].tool, text: trs[tk].text })
    }
    // Keep local echoes the transcript has not caught up with. Consumed steers that pi
    // never records stay anchored before their response instead of following the bottom.
    var q = _localEcho[esid] || []
    if (q.length) {
      var corpus = []
      for (var i = 0; i < m.data.entries.length; i++) {
        var msg = (m.data.entries[i] || {}).message
        if (msg && msg.role === "user")
          for (var c = 0; c < (msg.content || []).length; c++)
            if (msg.content[c].type === "text") corpus.push(String(msg.content[c].text || ""))
      }
      var joined = corpus.join("\n\u0000")
      var left = []
      var settledAnchor = feeds[esid].length, settledMid = ""
      for (var au = feeds[esid].length - 1; au >= 0; au--) {
        if (feeds[esid][au].kind !== "user") continue
        settledAnchor = Math.min(au + 1, feeds[esid].length)
        if (settledAnchor < feeds[esid].length)
          settledMid = String(feeds[esid][settledAnchor].mid || "")
        break
      }
      for (var qi = 0; qi < q.length; qi++) {
        var qe = q[qi], qt = qe.text !== undefined ? qe.text : String(qe)
        if (joined.indexOf(qt) >= 0) continue             // transcript caught up
        // A /skill invocation is RECORDED expanded (<skill name=...> replaces the
        // literal text), so the echo never matched and re-appended forever.
        var sk = qt.match(/^\/(?:skill:)?([\w-]+)\b/)
        if (sk && joined.indexOf('<skill name="' + sk[1] + '"') >= 0) continue
        if (qe.delivery === "handled") continue          // extension command: pi records nothing
        // A tailed transcript that starts after the send has already recorded it, out of view.
        if (m.data.trimmedFrom !== undefined && Date.parse((m.data.entries[0] || {}).timestamp || "") > qe.at) continue
        var insertAt = feeds[esid].length
        if (qe.beforeMid) {
          for (var bi = 0; bi < feeds[esid].length; bi++)
            if (feeds[esid][bi].mid === qe.beforeMid) { insertAt = bi; break }
        } else if (qe.settled) {
          insertAt = settledAnchor
          if (settledMid) {
            qe = Object.assign({}, qe, { beforeMid: settledMid })
            for (var si = 0; si < feeds[esid].length; si++)
              if (feeds[esid][si].mid === settledMid) { insertAt = si; break }
          }
        }
        if (_echoLost(esid, qe, m.data.entries, m.data.trimmedFrom !== undefined))
          qe = Object.assign({}, qe, { delivery: "failed" })
        left.push(qe)
        feeds[esid].splice(insertAt, 0, { kind: "user", text: qt, deliveryId: qe.id, delivery: qe.delivery, steered: qe.steered === true })
      }
      var le = _localEcho
      if (left.length) le[esid] = left; else delete le[esid]
      _localEcho = le
    }
    var latestCode = ""
    for (var li = feeds[esid].length - 1; li >= 0; li--) {
      var lit = feeds[esid][li]
      var lp = lit.kind === "edit" && !lit.failed && _isCodeEdit(lit.path) ? lit.path
             : (lit.kind === "turn" && lit.items) ? (function (its) {
                 for (var lj = its.length - 1; lj >= 0; lj--)
                   if (its[lj].kind === "edit" && !its[lj].failed && root._isCodeEdit(its[lj].path)) return its[lj].path
                 return ""
               })(lit.items) : ""
      if (lp) { latestCode = String(lp); break }
    }
    var le2 = _lastEdit; le2[esid] = latestCode; _lastEdit = le2
    var codeEdits = {}, markedRows = [], markedPath = "", markedAt = 0, markedLine = 1, markedId = ""
    var editSession = sessions.find(session => session.id === esid || session.name === esid)
    var editCwd = editSession ? String(editSession.cwd || "") : ""
    for (var historyEntry of m.data.entries || []) {
      var historyMessage = historyEntry.message || {}
      if (historyMessage.role === "assistant") {
        for (var block of historyMessage.content || []) {
          if (block.type !== "toolCall" || ["edit", "write", "create", "str_replace"].indexOf(block.name) < 0) continue
          var args = block.arguments || {}, file = String(args.path || args.file_path || args.filePath || "")
          if (file && _isCodeEdit(file)) codeEdits[block.id] = {
            path: file.charAt(0) === "/" ? file : editCwd + "/" + file.replace(/^\.\//, ""),
            written: (block.name === "write" || block.name === "create") && args.content ? String(args.content).split("\n").length : 0
          }
        }
      } else if (historyMessage.role === "toolResult" && !historyMessage.isError && codeEdits[historyMessage.toolCallId]) {
        var completedEdit = codeEdits[historyMessage.toolCallId], editedPath = completedEdit.path
        if (editedPath !== markedPath) { markedPath = editedPath; markedRows = [] }
        var removed = [], added = []
        for (var diffLine of String((historyMessage.details || {}).diff || "").split("\n")) {
          var changed = diffLine.match(/^([+-])\s*(\d+) /)
          if (changed) (changed[1] === "+" ? added : removed).push(Number(changed[2]))
        }
        if (!(historyMessage.details || {}).diff && completedEdit.written) {
          markedRows = []
          added = Array.from({length: completedEdit.written}, (_, row) => row + 1)
        }
        added.sort((a, b) => a - b)
        markedRows = markedRows.filter(row => removed.indexOf(row) < 0).map(function(row) {
          var mapped = row - removed.filter(deleted => deleted < row).length
          for (var inserted of added) if (inserted <= mapped) mapped++
          return mapped
        })
        markedRows = Array.from(new Set(markedRows.concat(added))).sort((a, b) => a - b)
        markedAt = Number(historyMessage.timestamp) || Date.parse(historyEntry.timestamp) || 0
        markedLine = added[0] || Number((historyMessage.details || {}).firstChangedLine) || 1
        markedId = String(historyMessage.toolCallId || "")
      }
    }
    if (markedPath && !background) root.editMarksSnapshot(esid, markedPath, markedRows, markedAt, markedLine, markedId)
    feedGen++
    _recoverAsk(esid, m.data.entries)
  }

  // A pending ask is normally learned from a live extension_ui_request. A client that
  // wasn't connected when it fired — or that reloaded since — never sees it, so the
  // session sits blocked while the UI shows nothing but "thinking". Rebuild it from the
  // transcript: an ask_user call with no matching result is still waiting on you.
  function _recoverAsk(sid, entries) {
    var calls = [], answered = {}, lastCallId = ""
    function visit(o) {
      if (!o || typeof o !== "object") return
      if (o.type === "toolCall") {
        lastCallId = o.id || lastCallId          // track the most recent call of ANY kind
        if (o.name === "ask_user") {
          calls.push(o)
          if (o.result !== undefined) answered[o.id] = true
        }
      }
      var rid = o.toolCallId
      if (rid && (o.type === "toolResult" || o.result !== undefined || o.output !== undefined))
        answered[rid] = true
    }
    // Tool calls and results live only on entries, their message, and its content blocks;
    // walking every nested value of a multi-MB transcript froze the window for ~80ms.
    for (var i = 0; i < entries.length; i++) {
      var e = entries[i], msg = e && e.message
      visit(e)
      if (!msg || typeof msg !== "object") continue
      visit(msg)
      var blocks = msg.content
      if (Array.isArray(blocks)) for (var n = 0; n < blocks.length; n++) visit(blocks[n])
    }
    var open = null
    for (var j = calls.length - 1; j >= 0; j--)
      if (!answered[calls[j].id]) { open = calls[j]; break }
    _applyRecoveredAsk(sid, open, lastCallId)
  }

  // An ask rebuilt from a transcript is NOT answerable. pi mints the request id with
  // crypto.randomUUID() and keeps the resolver in the live process's memory (rpc-mode's
  // createDialogPromise), so that id never reaches the transcript and dies with the
  // process. Answering a recovered card therefore sent an id pi had never heard of: it
  // was ignored, the transcript stayed unanswered, and the next 5s refresh republished
  // the SAME question — a card that came back forever no matter how often you answered.
  // So recovered asks go here, separate from the answerable `asks`, and surface as a
  // dismissible notice instead.
  property var staleAsks: ({})        // sid -> {id, title, message}
  property int staleAskGen: 0
  property var _askDismissed: ({})    // ask id -> true, so a dismissal survives refreshes
  function staleAskFor(sid) { return staleAsks[sid] || null }
  function dismissStaleAsk(sid) {
    var a = staleAsks[sid]
    if (!a) return
    var d = _askDismissed; d[a.id] = true; _askDismissed = d
    var n = staleAsks; delete n[sid]; staleAsks = n; staleAskGen++
  }
  function _publishStaleAsk(sid, open) {
    if (_askDismissed[open.id]) return
    if (staleAsks[sid] && staleAsks[sid].id === open.id) return
    var a = open.arguments || {}
    var n = staleAsks
    n[sid] = { id: open.id, title: a.title || "", message: a.message || "" }
    staleAsks = n; staleAskGen++
  }

  // An unanswered ask_user in the transcript means a turn STOPPED on a question. Surface
  // it only if it is the transcript's final tool call — work after it means the agent
  // moved on and the question no longer needs anyone.
  function _applyRecoveredAsk(sid, open, lastCallId) {
    // Publish only for an IDLE session. While pi streams, an open-looking transcript ask
    // is either genuinely pending — the daemon replays those as ANSWERABLE cards now — or
    // already answered with the toolResult not yet written: the 5s refresh raced a live
    // answer and raised "send your answer to continue" over an agent that was already
    // continuing. Idle + open is the one case the resolver is really gone.
    var live = open && (!lastCallId || open.id === lastCallId) && !isBusy(sid)
    if (!live) {
      // Self-heal a published notice the moment the transcript (or status) moves on —
      // it used to linger until manually dismissed even after the ask was answered.
      if (staleAsks[sid]) { var n = staleAsks; delete n[sid]; staleAsks = n; staleAskGen++ }
      return
    }
    _publishStaleAsk(sid, open)
  }

  // One Socket per scope, each in its own Loader so a re-dial gets a fresh object
  // (wedge recovery, same pattern as PaletteState) without disturbing the others.
  // A tunneled remote (autossh -L …) presents as a local socket, so the rail stays
  // transport-agnostic like the nvim thin client.
  Instantiator {
    model: root.sockPaths
    delegate: Item {
      // Context properties, not `required` ones: Instantiator over a plain JS array
      // doesn't satisfy required-property binding.
      readonly property int idx: index
      readonly property string sockPath: modelData
      Loader {
        id: ld
        active: true
        sourceComponent: Socket {
          path: sockPath
          connected: true
          parser: SplitParser { onRead: data => root.onLine(data, idx) }
          // A dead socket's last roster must not keep claiming "working", but dropping
          // it loses the session AND its cached transcript. Keep the rows, mark them
          // offline (see _rebuildSessions) — context stays, the lie goes.
          onConnectionStateChanged: {
            root._registerSock(idx, ld.item)
            root._rebuildSessions()
          }
        }
        onLoaded: root._registerSock(idx, item)
      }
      Timer {
        interval: 2000; repeat: true
        running: !(ld.item && ld.item.connected)
        onTriggered: { ld.active = false; ld.active = true }
      }
    }
  }
}
