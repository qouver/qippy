## A tar whose symlink entry is created first, then a regular file entry is
## written through that symlink, must be refused by the extraction guard.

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

proc writeThroughArchive(): string =
  let payload = "escaped"
  result = header("sub", '5', 0)
  result.add header("link", '2', 0, linkname = "sub/..")
  result.add header("link/evil.txt", '0', payload.len)
  result.add padTo512(payload)
  result.add newString(1024) # end-of-archive blocks

when defined(windows):
  echo "test_tar_write_through_symlink: skipped (creating symlinks needs privileges on Windows)"
else:
  let root = getTempDir() / "qippy_tar_symlink_write_test"
  removeDir(root)
  createDir(root)
  let archive = root / "write.tar"
  writeFile(archive, writeThroughArchive())
  let dest = root / "out"

  var refused = false
  try:
    extractAll(archive, dest)
  except QippyError:
    refused = true

  doAssert refused, "writing a file through a symlink must be refused"
  doAssert not fileExists(root / "evil.txt"), "a file was written outside the destination"
  doAssert not dirExists(dest), "failed extraction did not remove the destination"
  echo "  write through symlink refused"
  removeDir(root)
  echo "test_tar_write_through_symlink: OK"
