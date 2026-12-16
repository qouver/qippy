## A tar whose symlinks chain upward (a -> sub/.., b -> a/..) must not let a
## later entry write outside the destination. Each entry name passes the string
## checks on its own, so the extractor has to refuse writes through a symlink.

import qippy/tarballs
import std/[os, strutils]

proc octField(value: int, width: int): string =
  toOct(value, width - 1) & "\0"

proc header(name: string, typeflag: char, size: int, linkname = ""): string =
  var h = newString(512)
  proc put(offset: int, s: string) =
    for i, c in s:
      h[offset + i] = c
  put(0, name)
  put(100, "0000644\0")
  put(108, "0000000\0")
  put(116, "0000000\0")
  put(124, octField(size, 12))
  put(136, octField(0, 12))
  put(148, "        ")
  h[156] = typeflag
  put(157, linkname)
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

proc chainArchive(): string =
  let payload = "escaped"
  result = header("sub", '5', 0)
  result.add header("a", '2', 0, linkname = "sub/..")
  result.add header("b", '2', 0, linkname = "a/..")
  result.add header("b/evil.txt", '0', payload.len)
  result.add padTo512(payload)
  result.add newString(1024) # end-of-archive blocks


when defined(windows):
  echo "test_tar_symlink_escape: skipped (creating symlinks needs privileges on Windows)"
else:
  let root = getTempDir() / "qippy_tar_escape_test"
  removeDir(root)
  createDir(root)
  let archive = root / "chain.tar"
  writeFile(archive, chainArchive())
  let dest = root / "out"
  let evil = root / "evil.txt"

  var refused = false
  try:
    extractAll(archive, dest)
  except QippyError:
    refused = true

  doAssert refused, "extraction through a chained symlink must be refused"
  doAssert not fileExists(evil), "a file was written outside the destination: " & evil
  echo "  symlink chain refused, nothing written outside the destination"
  removeDir(root)
  echo "test_tar_symlink_escape: OK"
