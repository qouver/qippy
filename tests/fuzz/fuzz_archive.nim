## Mutation fuzzer for qippy's archive extractors. Each iteration mutates a
## valid tar or zip, extracts it into a fresh destination directory, and then
## checks that nothing new appeared outside that directory (a path escape).
## Compiled with AddressSanitizer.

import qippy/tarballs
import qippy/ziparchives
import qippy/common
import std/[random, os, sets, strutils]

let iterations = parseInt(getEnv("QIPPY_FUZZ_ITERATIONS", "3000"))

proc mutate(rng: var Rand, src: string): string =
  result = src
  if result.len == 0:
    return
  case rng.rand(3)
  of 0:
    for _ in 0 .. rng.rand(5):
      let i = rng.rand(result.len - 1)
      result[i] = char(uint8(result[i]) xor uint8(1 shl rng.rand(7)))
  of 1:
    # rewrite a short window with path-like bytes to probe name handling
    let probes = ["../", "/../", "..", "/..", "./../", "..\\", "/etc", "\x00"]
    let p = probes[rng.rand(probes.high)]
    let start = rng.rand(max(result.len - p.len, 0))
    for k in 0 ..< p.len:
      if start + k < result.len:
        result[start + k] = p[k]
  of 2:
    result.setLen(rng.rand(result.len - 1))
  else:
    let i = rng.rand(result.len - 1)
    result[i] = char(rng.rand(255))

proc entriesOf(dir: string): HashSet[string] =
  for kind, path in walkDir(dir, relative = false):
    result.incl path

proc main() =
  let work = paramStr(1)
  let tarSeed = readFile(paramStr(2))
  let zipSeed = readFile(paramStr(3))
  var rng = initRand(20260101)
  var handled, escaped, unexpected: int
  for i in 0 ..< iterations:
    let useZip = rng.rand(1) == 1
    let seed = if useZip: zipSeed else: tarSeed
    let input = mutate(rng, seed)
    let archive = work / ("input" & (if useZip: ".zip" else: ".tar"))
    writeFile(archive, input)
    let dest = work / ("out" & $i)
    createDir(dest)
    let before = entriesOf(work)
    try:
      if useZip:
        ziparchives.extractAll(archive, dest)
      else:
        tarballs.extractAll(archive, dest)
      handled.inc
    except QippyError, IOError, OSError:
      handled.inc
    except CatchableError as e:
      unexpected.inc
      if unexpected <= 5:
        echo "non-library exception ", e.name, ": ", e.msg.splitLines()[0]
    # Anything new directly in the work dir (outside out<i>) is an escape.
    for path in entriesOf(work):
      if path notin before and path != dest:
        escaped.inc
        if escaped <= 5:
          echo "ESCAPE after iteration ", i, ": ", path
        removeFile(path) # keep the next iteration clean
    removeDir(dest)
  echo "iterations=", iterations, " handled=", handled, " escapes=", escaped,
    " unexpected=", unexpected

main()
