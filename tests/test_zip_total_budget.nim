## maxSize in extractAll is a total budget for the whole call: entries that each
## fit the limit must still raise QippyError when their sum exceeds it, and the
## entry that crosses the budget is not written. extractFile keeps its per-entry
## limit.

import std/[os, strutils, tables]
import qippy
import qippy/ziparchives

template expectQippyError(name: string, body: untyped) =
  var raised = false
  try:
    body
  except QippyError:
    raised = true
  doAssert raised, name & ": expected QippyError"

let workDir = getTempDir() / "qippy_zip_total_budget"
removeDir(workDir)
createDir(workDir)

const entrySize = 10_000
let entries = [
  ("a.txt", repeat('a', entrySize)),
  ("b.txt", repeat('b', entrySize)),
  ("c.txt", repeat('c', entrySize))
]

proc makeArchive(): string =
  var table = initOrderedTable[string, string]()
  for entry in entries:
    table[entry[0]] = entry[1]
  createZipArchive(table)

let archivePath = workDir / "three_entries.zip"
writeFile(archivePath, makeArchive())

block total_budget_exceeded:
  let dest = workDir / "out_over"
  expectQippyError("extractAll total budget"):
    extractAll(archivePath, dest, maxSize = entrySize * 2)
  doAssert not dirExists(dest), "extractAll left the destination behind"
  doAssert not fileExists(dest / "a.txt"),
    "entry that crossed the budget was written"

block total_budget_exact:
  let dest = workDir / "out_exact"
  extractAll(archivePath, dest, maxSize = entrySize * 3)
  for entry in entries:
    doAssert readFile(dest / entry[0]) == entry[1]

block extractFile_per_entry_unchanged:
  let reader = openZipArchive(archivePath)
  try:
    expectQippyError("extractFile per-entry limit"):
      discard reader.extractFile("a.txt", maxSize = entrySize - 1)
    doAssert reader.extractFile("a.txt", maxSize = entrySize) == entries[0][1]
  finally:
    reader.close()

block negative_budget:
  let dest = workDir / "out_negative"
  expectQippyError("extractAll negative maxSize"):
    extractAll(archivePath, dest, maxSize = -1)
  doAssert not dirExists(dest), "extractAll left the destination behind"

removeDir(workDir)
echo "test_zip_total_budget: OK"
