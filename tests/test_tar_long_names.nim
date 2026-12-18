## GNU `L` long-name entries store the name in the data area, NUL-terminated.
## The parser must cut the name at the first NUL like the fixed-size header
## fields. Otherwise a name like "..\0junk" bypasses the exact `path == ".."`
## check and targets the parent of the destination.

import qippy/tarballs
import std/[os, strutils]

proc octField(value: int, width: int): string =
  toOct(value, width - 1) & "\0"

proc header(name: string, typeflag: char, size: int, mtime = 0): string =
  var h = newString(512)
  proc put(offset: int, s: string) =
    for i, c in s:
      h[offset + i] = c
  put(0, name)
  put(100, "0000644\0")
  put(108, "0000000\0")
  put(116, "0000000\0")
  put(124, octField(size, 12))
  put(136, octField(mtime, 12))
  put(148, "        ")
  h[156] = typeflag
  put(257, "ustar\0")
  put(263, "00")
  var sum = 0
  for c in h:
    sum += ord(c)
  put(148, toOct(sum, 6) & "\0 ")
  h

proc padTo512(data: string): string =
  result = data
  let rest = result.len mod 512
  if rest != 0:
    result.add newString(512 - rest)

proc longNameArchive(longData: string, payload: string): string =
  result = header("././@LongLink", 'L', longData.len)
  result.add padTo512(longData)
  result.add header("placeholder", '0', payload.len)
  result.add padTo512(payload)
  result.add newString(1024)

let root = getTempDir() / "qippy_tar_long_name_test"
removeDir(root)
createDir(root)

block validLongName:
  for terminated in [true, false]:
    let
      longName = "deep/" & repeat('n', 110) & (if terminated: "a.txt" else: "b.txt")
      data = longName & (if terminated: "\0" else: "")
      archive = root / ("valid" & $terminated & ".tar")
      dest = root / ("out" & $terminated)
    writeFile(archive, longNameArchive(data, "hello"))
    extractAll(archive, dest)
    doAssert readFile(dest / longName) == "hello"
  echo "  GNU long name extracts at the full path: OK"

block nulInLongName:
  let
    longData = "..\0junk"
    archive = root / "nul.tar"
    head = root / "head"
    dest = head / "out"
  createDir(head)
  var a = header("././@LongLink", 'L', longData.len)
  a.add padTo512(longData)
  a.add header("placeholder", '5', 0, mtime = 4102444800) # year 2100
  a.add newString(1024)
  writeFile(archive, a)

  let before = getLastModificationTime(head)
  var refused = false
  try:
    extractAll(archive, dest)
  except QippyError:
    refused = true
  doAssert refused, "GNU long name with an embedded NUL must be refused"
  doAssert not dirExists(dest), "failed extraction left the destination directory"
  doAssert getLastModificationTime(head) == before,
    "extraction changed the parent directory modification time"
  echo "  GNU long name with embedded NUL is refused: OK"

removeDir(root)
echo "test_tar_long_names: OK"
