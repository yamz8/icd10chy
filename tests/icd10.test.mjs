import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import test from "node:test"
import vm from "node:vm"

const source = readFileSync(new URL("../ICD10.js", import.meta.url), "utf8")
const context = vm.createContext({
  Array,
  Error,
  JSON,
  Math,
  Number,
  String,
  encodeURIComponent,
  isFinite
})
vm.runInContext(source, context)

// Shape of a live clinical-tables answer: total, code list, null, display rows.
const searchFixture = JSON.stringify([
  87,
  ["E11.00", "E11.21", "E11.311"],
  null,
  [
    ["E11.00", "Type 2 diabetes mellitus with hyperosmolarity without nonketotic hyperglycemic-hyperosmolar coma (NKHHC)"],
    ["E11.21", "Type 2 diabetes mellitus with  diabetic nephropathy"],
    ["E11.311", "Type 2 diabetes mellitus with unspecified diabetic retinopathy with macular edema"]
  ]
])

test("buildSearchUrl asks the name field for a worded query", () => {
  const url = context.buildSearchUrl("diabetes insipidus", "auto", 8)
  assert.match(url, /^https:\/\/clinicaltables\.nlm\.nih\.gov\/api\/icd10cm\/v3\/search\?/)
  assert.match(url, /terms=diabetes%20insipidus/)
  assert.match(url, /sf=name/)
  assert.match(url, /df=code%2Cname/)
  assert.match(url, /maxList=8/)
})

test("buildSearchUrl switches to the code field when the query opens like a code", () => {
  assert.match(context.buildSearchUrl("J45.20", "auto", 8), /sf=code/)
  assert.match(context.buildSearchUrl("e11", "auto", 8), /sf=code/)
})

test("an explicit mode overrides the shape of the query", () => {
  assert.match(context.buildSearchUrl("E11", "term", 8), /sf=name/)
  assert.match(context.buildSearchUrl("diabetes", "code", 8), /sf=code/)
})

test("an unknown mode falls back to auto rather than sending an empty field", () => {
  assert.match(context.buildSearchUrl("E11", "nonsense", 8), /sf=code/)
  assert.match(context.buildSearchUrl("diabetes", "nonsense", 8), /sf=name/)
})

test("buildSearchUrl refuses a blank query", () => {
  assert.equal(context.buildSearchUrl("   ", "auto", 8), "")
  assert.equal(context.buildSearchUrl(null, "auto", 8), "")
})

test("clampResultLimit holds the panel between five and twelve rows", () => {
  assert.equal(context.clampResultLimit(1), 5)
  assert.equal(context.clampResultLimit(99), 12)
  assert.equal(context.clampResultLimit("7"), 7)
  assert.equal(context.clampResultLimit("not a number"), 8)
})

test("parseSearchResponse reads the total and the display rows", () => {
  const parsed = context.parseSearchResponse(searchFixture)
  assert.equal(parsed.totalCount, 87)
  assert.equal(parsed.codes.length, 3)
  assert.equal(parsed.codes[0].code, "E11.00")
  assert.equal(parsed.codes[0].category, "E11")
  assert.equal(parsed.codes[0].chapter, "Endocrine, nutritional and metabolic")
  assert.equal(parsed.codes[0].url, "https://www.icd10data.com/search?s=E11.00")
})

test("parseSearchResponse collapses the double spaces the table ships", () => {
  const parsed = context.parseSearchResponse(searchFixture)
  assert.equal(parsed.codes[1].name, "Type 2 diabetes mellitus with diabetic nephropathy")
})

// A throttled service answers 200 with an empty positional array rather than
// an error, so an empty result must parse cleanly instead of throwing.
test("parseSearchResponse treats an empty answer as zero matches", () => {
  const parsed = context.parseSearchResponse("[0,[],null,[]]")
  assert.equal(parsed.totalCount, 0)
  assert.equal(parsed.codes.length, 0)
})

test("parseSearchResponse survives a missing display block", () => {
  const parsed = context.parseSearchResponse("[12,[\"E11.9\"],null]")
  assert.equal(parsed.totalCount, 12)
  assert.equal(parsed.codes.length, 0)
})

test("parseSearchResponse rejects a response that is not the positional array", () => {
  assert.throws(() => context.parseSearchResponse('{"error":"nope"}'))
  assert.throws(() => context.parseSearchResponse("not json"))
})

test("parseSearchResponse drops rows with no code", () => {
  const parsed = context.parseSearchResponse('[2,[],null,[["","Orphan"],["R51.9","Headache, unspecified"]]]')
  assert.equal(parsed.codes.length, 1)
  assert.equal(parsed.codes[0].code, "R51.9")
})

test("chapterFor covers the letters that split into two chapters", () => {
  assert.equal(context.chapterFor("D12.6"), "Neoplasms")
  assert.equal(context.chapterFor("D50.9"), "Blood and blood-forming organs")
  assert.equal(context.chapterFor("H40.11"), "Eye and adnexa")
  assert.equal(context.chapterFor("H66.90"), "Ear and mastoid process")
})

// Chapter 15 ends at O9A and chapter 22 at U85, so the bounds are compared as
// strings; a numeric comparison would drop O9A out of its own chapter.
test("chapterFor keeps the alphanumeric chapter bounds inside range", () => {
  assert.equal(context.chapterFor("O9A.211"), "Pregnancy, childbirth and the puerperium")
  assert.equal(context.chapterFor("U07.1"), "Codes for special purposes")
})

test("chapterFor returns nothing for a code it cannot place", () => {
  assert.equal(context.chapterFor(""), "")
  assert.equal(context.chapterFor("diabetes"), "")
})

test("categoryFor keeps the three characters before the decimal point", () => {
  assert.equal(context.categoryFor("E11.311"), "E11")
  assert.equal(context.categoryFor("o9a.211"), "O9A")
  assert.equal(context.categoryFor("Z00"), "Z00")
  assert.equal(context.categoryFor("nope"), "")
})

test("looksLikeCode separates a partial code from a description", () => {
  assert.equal(context.looksLikeCode("E1"), true)
  assert.equal(context.looksLikeCode(" j45.20 "), true)
  assert.equal(context.looksLikeCode("diabetes"), false)
  assert.equal(context.looksLikeCode(""), false)
})

test("formatCount groups thousands", () => {
  assert.equal(context.formatCount(87), "87")
  assert.equal(context.formatCount(14293), "14,293")
  assert.equal(context.formatCount("not a number"), "0")
})
