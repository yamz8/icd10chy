var SEARCH_BASE = "https://clinicaltables.nlm.nih.gov/api/icd10cm/v3/search"
var REFERENCE_BASE = "https://www.icd10data.com/search?s="
var BROWSER_URL = "https://www.cms.gov/medicare/coding-billing/icd-10-codes"

// Which field the API matches the query against. "code" is a prefix match on
// the code itself, "name" matches the description. The table indexes both, so
// "code,name" is the widest net and the default when the intent is unclear.
var SEARCH_FIELDS = {
  auto: "",
  term: "name",
  code: "code"
}

// ICD-10-CM chapters, as [firstLetter, lowBound, highBound, title]. Bounds are
// the two characters after the letter, compared as strings so the alphanumeric
// endpoints of chapters 15 (O00-O9A) and 22 (U00-U85) sort correctly.
var CHAPTERS = [
  ["A", "00", "99", "Infectious and parasitic diseases"],
  ["B", "00", "99", "Infectious and parasitic diseases"],
  ["C", "00", "99", "Neoplasms"],
  ["D", "00", "49", "Neoplasms"],
  ["D", "50", "89", "Blood and blood-forming organs"],
  ["E", "00", "89", "Endocrine, nutritional and metabolic"],
  ["F", "01", "99", "Mental and behavioural disorders"],
  ["G", "00", "99", "Nervous system"],
  ["H", "00", "59", "Eye and adnexa"],
  ["H", "60", "95", "Ear and mastoid process"],
  ["I", "00", "99", "Circulatory system"],
  ["J", "00", "99", "Respiratory system"],
  ["K", "00", "95", "Digestive system"],
  ["L", "00", "99", "Skin and subcutaneous tissue"],
  ["M", "00", "99", "Musculoskeletal and connective tissue"],
  ["N", "00", "99", "Genitourinary system"],
  ["O", "00", "9A", "Pregnancy, childbirth and the puerperium"],
  ["P", "00", "96", "Perinatal conditions"],
  ["Q", "00", "99", "Congenital malformations"],
  ["R", "00", "99", "Symptoms, signs and abnormal findings"],
  ["S", "00", "99", "Injury, poisoning and external causes"],
  ["T", "00", "88", "Injury, poisoning and external causes"],
  ["U", "00", "85", "Codes for special purposes"],
  ["V", "00", "99", "External causes of morbidity"],
  ["W", "00", "99", "External causes of morbidity"],
  ["X", "00", "99", "External causes of morbidity"],
  ["Y", "00", "99", "External causes of morbidity"],
  ["Z", "00", "99", "Health status and contact with health services"]
]

function clampResultLimit(value) {
  var parsed = Number(value)
  if (!isFinite(parsed)) return 8
  return Math.max(5, Math.min(12, Math.round(parsed)))
}

function modeKey(value) {
  var normalized = String(value || "").toLowerCase()
  return SEARCH_FIELDS.hasOwnProperty(normalized) ? normalized : "auto"
}

// A query is a code lookup when it opens the way a code does: one letter then
// a digit. That is enough to separate "E11" and "J45.20" from "diabetes"
// without rejecting a partial code the user is still typing.
function looksLikeCode(query) {
  return /^[A-Za-z][0-9]/.test(String(query || "").trim())
}

// In auto mode the field follows the shape of the query. An explicit mode
// always wins, so a user hunting for the word "Z" in a description can force
// a name search.
function searchFieldFor(query, mode) {
  var key = modeKey(mode)
  if (key !== "auto") return SEARCH_FIELDS[key]
  return looksLikeCode(query) ? "code" : "name"
}

function encodeParameters(parameters) {
  return parameters.map(function(parameter) {
    return encodeURIComponent(parameter[0]) + "=" + encodeURIComponent(parameter[1])
  }).join("&")
}

function buildSearchUrl(query, mode, resultLimit) {
  var normalized = String(query || "").trim()
  if (normalized === "") return ""

  return SEARCH_BASE + "?" + encodeParameters([
    ["terms", normalized],
    ["sf", searchFieldFor(normalized, mode)],
    ["df", "code,name"],
    ["maxList", String(clampResultLimit(resultLimit))]
  ])
}

// The chapter is derived from the code itself rather than requested from the
// API, which exposes no chapter field. Comparing the two characters after the
// letter as strings keeps "9A" above "89" in chapter 15.
function chapterFor(code) {
  var matched = String(code || "").trim().toUpperCase().match(/^([A-Z])([0-9][0-9A-Z])/)
  if (!matched) return ""

  for (var index = 0; index < CHAPTERS.length; index++) {
    var chapter = CHAPTERS[index]
    if (chapter[0] === matched[1] && matched[2] >= chapter[1] && matched[2] <= chapter[2])
      return chapter[3]
  }
  return ""
}

// The three characters before the decimal point are the category the code
// belongs to - E11.311 sits under E11, "Type 2 diabetes mellitus".
function categoryFor(code) {
  var normalized = String(code || "").trim().toUpperCase()
  var matched = normalized.match(/^[A-Z][0-9][0-9A-Z]/)
  return matched ? matched[0] : ""
}

function cleanName(value) {
  var text = String(value || "").replace(/\s+/g, " ").trim()
  return text === "" ? "No description" : text
}

function referenceUrl(code) {
  var normalized = String(code || "").trim()
  return normalized === "" ? "" : REFERENCE_BASE + encodeURIComponent(normalized)
}

function parseCode(row) {
  var code = String((row && row[0]) || "").trim().toUpperCase()
  return {
    code: code,
    name: cleanName(row && row[1]),
    chapter: chapterFor(code),
    category: categoryFor(code),
    url: referenceUrl(code)
  }
}

// The clinical tables API answers with a positional array:
// [totalCount, [codes], null, [[code, name], ...]]. Only the fourth element
// carries the display fields, and it is the one that can be missing when the
// service is throttled, so every stage is guarded.
function parseSearchResponse(raw) {
  var payload = JSON.parse(String(raw || ""))
  if (!Array.isArray(payload)) throw new Error("unexpected response shape")

  var rows = Array.isArray(payload[3]) ? payload[3] : []
  return {
    totalCount: Number(payload[0]) || 0,
    codes: rows.filter(function(row) {
      return Array.isArray(row) && String(row[0] || "").trim() !== ""
    }).map(parseCode)
  }
}

function formatCount(value) {
  var digits = String(Math.max(0, Math.round(Number(value) || 0)))
  return digits.replace(/\B(?=(\d{3})+(?!\d))/g, ",")
}
