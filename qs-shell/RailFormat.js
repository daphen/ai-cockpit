.pragma library

function fuzzyScore(cand, q) {
  if (!q.length) return 0
  var c = cand.toLowerCase(), i = 0, first = -1, last = -1
  for (var k = 0; k < c.length && i < q.length; k++) {
    if (c[k] === q[i]) { if (first < 0) first = k; last = k; i++ }
  }
  if (i < q.length) return -1
  if (c.indexOf(q) === 0) return 1000
  var spread = last - first + 1
  return 500 - first * 4 - (spread - q.length) * 2
}

// A shell command's first line without output plumbing (redirects, a trailing tail/head); quoted text is kept.
function commandTitle(command) {
  var line = String(command || "").split("\n")[0].replace(/^\s*bash\s+/, "")
  var tokens = line.match(/\d?>>?&\d|&>>?|(?:[^\s"';|&]+|"(?:[^"\\]|\\.)*"?|'[^']*'?)+|&&|\|\||[;|&]/g) || [], kept = []
  for (var i = 0; i < tokens.length; i++) {
    var token = tokens[i]
    if (/^(?:;|\||&&)$/.test(token) && /^(?:tail|head)$/.test(tokens[i + 1] || "")) break
    if (/^(?:\d|&)?>>?$/.test(token)) { i++; continue }
    if (/^(?:\d?>>?&\d|(?:\d|&)?>>?[^&"'][^"']*)$/.test(token)) continue
    kept.push(token)
  }
  return kept.join(" ") || line
}

function sourceTool(entry) {
  return ["read", "read_file", "edit", "write", "create", "str_replace", "grep", "ripgrep", "search_files"].indexOf(entry.tool) >= 0
    || ((entry.tool === "bash" || entry.tool === "shell") && /^\s*(?:rg|grep|cat|sed|head|awk|git\s+(?:diff|show))\b/.test(entry.command || ""))
}

function plainToolText(text) {
  return String(text || "").replace(/\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\))/g, "")
    .replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "")
}

function errorText(entry, details) {
  var text = plainToolText(entry.result), lines = text.split("\n").filter(function (line) { return line.trim().length })
  var first = text.match(/(\{[\s\S]*\})/), message = "", status = "", title = ""
  if (first) {
    try {
      var data = JSON.parse(first[1])
      message = typeof data.message === "string" ? data.message : ""
      title = typeof data.error === "string" ? data.error.replace(/_/g, " ") : ""
      if (title) title = title.charAt(0).toUpperCase() + title.slice(1)
      if (data.status) status = "HTTP " + data.status
    } catch (error) {}
  }
  if (!message) {
    var diagnostic = lines.filter(function (line) {
      return /^\s*(?:(?:\w+\.)*\w*Error:|(?:WARN|ERROR)\b.*?Error:|fatal:|gh:|bash:|Permission denied|Tool call .*not executed|edits\[\d+\]|Found \d+ occurrences|could not|cannot|timed out|not found)/i.test(line)
    })
    if (diagnostic.length) message = diagnostic[diagnostic.length - 1].replace(/^.*?Error:\s*/i, "")
  }
  if (!message && !first && !sourceTool(entry) && entry.tool !== "bash" && entry.tool !== "shell") message = lines[0] || ""
  if (!message) message = "Command failed"
  var code = text.match(/Command exited with code\s+(-?\d+)/)
  var exitCode = details && details.exitCode !== undefined ? details.exitCode : code ? Number(code[1]) : undefined
  return (title ? title + "\n" : "") + [message, status, exitCode !== undefined ? "Exit code " + exitCode : ""].filter(function (value) { return value.length }).join(" · ")
}

function errorDetails(entry) {
  var match = plainToolText(entry.result).match(/(\{[\s\S]*\})/)
  if (!match) return ""
  try { return JSON.stringify(JSON.parse(match[1]), null, 2) } catch (error) { return "" }
}

function shortName(n) {
  return String(n).replace(/^lovable\.daphen-/, "").replace(/^daphen-/, "")
}

function stateLabel(st) {
  if (st === "streaming") return "working"
  if (st === "asleep")    return "asleep"
  if (st === "error")     return "error"
  if (st === "offline")   return "offline"
  return "idle"
}

function toolIcon(tool) {
  if (tool === "info") return "circle-info"
  if (tool === "mcp" || tool === "agent_read") return "puzzle-piece"
  if (tool === "read" || tool === "read_file") return "file-content"
  if (tool === "grep" || tool === "ripgrep" || tool === "search_files"
      || tool === "glob" || tool === "find") return "magnifier"
  if (tool === "bash" || tool === "shell") return "keyboard"
  if (tool === "ask") return "msg-bubble-user"
  return "gear-2"
}

// Long strings are compared by length and samples instead of full JSON.stringify.
function fingerprint(v) {
  if (v === null || v === undefined) return "~"
  if (typeof v === "string") {
    var n = v.length
    return n <= 96 ? JSON.stringify(v) : "s" + n + ":" + JSON.stringify(v.slice(0, 24) + v.charAt(n >> 2) + v.charAt(n >> 1) + v.charAt(3 * n >> 2) + v.slice(-24))
  }
  if (typeof v !== "object") return String(v)
  var out = Array.isArray(v) ? "[" : "{"
  if (Array.isArray(v)) for (var i = 0; i < v.length; i++) out += fingerprint(v[i]) + ","
  else for (var k in v) out += k + ":" + fingerprint(v[k]) + ","
  return out + "]"
}

function userMessageStats(text) {
  var source = String(text || "")
  return { lines: source.length ? source.split("\n").length : 0, chars: source.length }
}

function compactUserMessage(text) {
  var stats = userMessageStats(text)
  return stats.lines >= 8 || stats.chars >= 800
}
