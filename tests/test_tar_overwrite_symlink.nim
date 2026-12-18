## A tar entry that writes a regular file at path P first, then a symlink entry
## at the same path P, must not replace the file with a symlink. If the symlink
## were installed, a later entry could write through it outside the destination
## (CWE-59).
##
## Current behavior: extractAll raises OSError because the symlink target exists.
## The destination is removed and nothing is written outside it.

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

proc collisionArchive(): string =
  let payload = "escaped"
  result = header("sub", '5', 0)
  result.add header("a", '2', 0, linkname = "sub/..")
  result.add header("p.txt", '0', 3)
  result.add padTo512("abc")
  # Would resolve to the parent of the destination through `a -> sub/..`.
  result.add header("p.txt", '2', 0, linkname = "a/..")
  result.add header("p.txt/evil.txt", '0', payload.len)
  result.add padTo512(payload)
  result.add newString(1024) # end-of-archive blocks

when defined(windows):
  echo "test_tar_overwrite_symlink: skipped (creating symlinks needs privileges on Windows)"
else:
  let root = getTempDir() / "qippy_tar_overwrite_test"
  removeDir(root)
  createDir(root)
  let archive = root / "collision.tar"
  writeFile(archive, collisionArchive())
  let dest = root / "out"
  let evil = root / "evil.txt"

  var osError = false
  var other = ""
  try:
    extractAll(archive, dest)
  except OSError:
    osError = true
  except CatchableError as e:
    other = $e.name & ": " & e.msg

  doAssert osError,
    "expected OSError when a symlink entry collides with an extracted file; got " &
      (if other.len == 0: "no error" else: other)
  doAssert not fileExists(evil), "a file was written outside the destination: " & evil
  doAssert not symlinkExists(dest / "p.txt"), "symlink replaced the regular file"
  doAssert not dirExists(dest), "failed extraction did not remove the destination"
  echo "  symlink overwrite refused with OSError, nothing written outside the destination"
  removeDir(root)
  echo "test_tar_overwrite_symlink: OK"
