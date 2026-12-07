.pragma library

var codeKeywords = {
  js: "async await break case catch class const continue default delete do else export extends false finally for function if import in instanceof let new null of property readonly return signal static super switch this throw true try typeof undefined var void while yield",
  nix: "assert else false if import in inherit let null rec then true with",
  lua: "and break do else elseif end false for function goto if in local nil not or repeat return then true until while",
  py: "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield",
  sh: "case do done elif else esac export fi for function if in local return then while",
  c: "auto bool break case char class const continue default defer do else enum fn for func go if impl int let long match mod mut namespace override package pub return self static struct switch trait true type typedef use var virtual void where while"
}

var _tokenCache = {}

function _tokenRegex(language) {
  var cached = _tokenCache[language]
  if (cached) {
    cached.lastIndex = 0
    return cached
  }
  var comment = language === "lua" ? "--.*" : ["nix", "sh", "py"].indexOf(language) >= 0 ? "#.*" : "//.*"
  var rx = new RegExp("(" + comment + ")|(\"(?:[^\"\\\\]|\\\\.)*\"?|'(?:[^'\\\\]|\\\\.)*'?|`[^`]*`?)|\\b(\\d[\\w.]*)|\\b(true|false|null|nil|None|True|False|undefined|nullptr)\\b"
    + "|\\b(function|def|func|fn)(\\s+)([A-Za-z_$][\\w$]*)"
    + (language === "js" ? "|\\b(string|int|bool|real|var|color|list|double|url)\\b(?=\\s+\\w+\\s*:)" : "|(\\b\\B)")
    + "|\\b(" + codeKeywords[language].split(" ").join("|") + ")\\b"
    + (language === "js" ? "|(\\.\\s*)?\\b([A-Z][A-Za-z0-9_]*[a-z]\\w*)\\b(?!\\s*\\()" : "|(\\b\\B)(\\b\\B)")
    + (language === "sh" ? "" : "|([=+\\-*/%<>!&|^~?]+)"), "g")
  _tokenCache[language] = rx
  return rx
}

function codeLanguage(path) {
  var ext = String(path || "").split(".").pop().toLowerCase()
  if (["js", "mjs", "cjs", "ts", "tsx", "jsx", "qml", "json"].indexOf(ext) >= 0) return "js"
  if (["sh", "bash", "zsh", "fish"].indexOf(ext) >= 0) return "sh"
  if (["c", "h", "cc", "cpp", "hpp", "rs", "go", "java", "kt", "swift", "cs"].indexOf(ext) >= 0) return "c"
  return ["nix", "lua", "py"].indexOf(ext) >= 0 ? ext : ""
}

// pi diff lines: a +/-/space marker, a padded line number, then the content; "     ..." marks a gap.
function diffRows(text) {
  return String(text || "").split("\n").filter(function (line) { return line.length }).map(function (line) {
    var match = line.match(/^([+\- ])\s*(\d*)\s?(.*)$/)
    return match ? { sign: match[1], number: match[2], text: match[3] } : { sign: " ", number: "", text: line }
  })
}

function styledText(text) {
  return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\t/g, "   ").replace(/ /g, "&nbsp;")
}

// One line of code as StyledText in the theme's syntax colors. Deliberately lexical, not a parser.
function highlightCode(text, language, theme) {
  text = String(text || "")
  if (!language || !codeKeywords[language]) return styledText(text)
  var token = _tokenRegex(language)
  var out = "", last = 0, match
  while ((match = token.exec(text)) !== null) {
    if (!match[0].length) { token.lastIndex++; continue }
    var piece
    if (match[10] !== undefined && match[10] !== "") piece = styledText(match[0])
    else if (match[5]) piece = "<font color=\"" + theme.syntaxKeyword + "\">" + match[5] + "</font>" + styledText(match[6])
      + "<font color=\"" + theme.syntaxFunction + "\">" + styledText(match[7]) + "</font>"
    else piece = "<font color=\"" + (match[1] ? theme.syntaxComment : match[2] ? theme.syntaxString : match[3] ? theme.syntaxNumber
      : match[4] ? theme.syntaxBoolean : match[8] || match[11] ? theme.syntaxType : match[12] ? theme.syntaxOperator : theme.syntaxKeyword) + "\">" + styledText(match[0]) + "</font>"
    out += styledText(text.slice(last, match.index)) + (match[1] ? "<i>" + piece + "</i>" : piece)
    last = token.lastIndex
  }
  return out + styledText(text.slice(last))
}
