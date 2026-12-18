## Decompression benchmark: qippy against C zlib on the same bytes.
##
## Synthetic inputs come from a fixed seed, so every machine and every commit
## decodes identical data. Real-world inputs are read from `tests/data/`.
## Each input is compressed once with C zlib at level 6 and both decoders must
## return the original bytes before anything is timed.
##
## Usage (run from the repository root):
##   nim c -r -d:release tests/bench_decompress.nim [engine] [reps] [dataset]
##
## - engine: `qippy`, `zlib`, or `both` (default `both`)
## - reps: timed runs per input; the fastest is reported (default 5)
## - dataset: one of `text`, `binary`, `random`, `zeros`, `alice29.txt`,
##   `urls.10K`, `paper-100k.pdf`, `geo.protodata`, `tor-list.gold`
##   (default: all)
##
## MB in the output is 10^6 bytes. Peak memory is measured by running one
## engine on one dataset under `/usr/bin/time -l` (or `-v` on Linux) with
## `reps` set to 1; the harness's own input buffers are the same for every
## commit, so the difference between two commits is the decoder's.

import std/[monotimes, os, strformat, strutils, times]
import qippy

{.passL: "-lz".}
proc compress2(dest: ptr uint8, destLen: ptr culong, source: ptr uint8,
    sourceLen: culong, level: cint): cint {.importc, cdecl.}
proc zUncompress(dest: ptr uint8, destLen: ptr culong, source: ptr uint8,
    sourceLen: culong): cint {.importc: "uncompress", cdecl.}
proc compressBound(sourceLen: culong): culong {.importc, cdecl.}

const
  DataSize = 20 * 1024 * 1024
  Seed = 20260101'u64

type
  Rng = object
    state: uint64

proc initRng(seed: uint64): Rng =
  Rng(state: seed)

proc next(r: var Rng): uint64 =
  # xorshift64*, fixed constants so the byte stream never changes
  r.state = r.state xor (r.state shr 12)
  r.state = r.state xor (r.state shl 25)
  r.state = r.state xor (r.state shr 27)
  result = r.state * 2685821657736338717'u64

proc textData(size: int): string =
  var rng = initRng(Seed)
  var vocab: seq[string]
  for _ in 0 ..< 512:
    var w = ""
    let n = 2 + int(rng.next() mod 8)
    for _ in 0 ..< n:
      w.add char(ord('a') + int(rng.next() mod 26))
    vocab.add w
  result = newStringOfCap(size + 16)
  var words = 0
  while result.len < size:
    # squaring a uniform index skews picks toward a few common words
    let u = int(rng.next() mod 512'u64)
    result.add vocab[(u * u) div 512]
    inc words
    if words mod 12 == 0:
      result.add ".\n"
    else:
      result.add ' '

proc binaryData(size: int): string =
  var rng = initRng(Seed + 1)
  result = newString(size)
  var i = 0
  while i < size:
    let r = rng.next()
    if i > 64 and (r and 1'u64) == 0'u64:
      # a back-reference: copy 4..67 bytes from up to 32 KiB back
      let len = min(4 + int((r shr 1) and 63'u64), size - i)
      let dist = 1 + int((r shr 8) mod uint64(min(i, 32768)))
      for k in 0 ..< len:
        result[i + k] = result[i + k - dist]
      i += len
    else:
      result[i] = char(int((r shr 8) and 31'u64))
      inc i

proc randomData(size: int): string =
  var rng = initRng(Seed + 2)
  result = newString(size)
  for i in 0 ..< size:
    result[i] = char(int(rng.next() shr 56))

proc zerosData(size: int): string =
  result = newString(size)

proc deflateZlib(data: string): string =
  var outLen = compressBound(culong(data.len))
  result = newString(int(outLen))
  let rc = compress2(cast[ptr uint8](result.cstring), addr outLen,
      cast[ptr uint8](data.cstring), culong(data.len), 6)
  doAssert rc == 0, "compress2 failed: " & $rc
  result.setLen(int(outLen))

proc zlibUncompress(src: string, size: int): string =
  var outLen = culong(size)
  result = newString(size)
  let rc = zUncompress(cast[ptr uint8](result.cstring), addr outLen,
      cast[ptr uint8](src.cstring), culong(src.len))
  doAssert rc == 0, "uncompress failed: " & $rc
  doAssert int(outLen) == size

proc generate(name: string): string =
  case name
  of "text": textData(DataSize)
  of "binary": binaryData(DataSize)
  of "random": randomData(DataSize)
  of "zeros": zerosData(DataSize)
  of "alice29.txt", "urls.10K", "paper-100k.pdf", "geo.protodata",
      "tor-list.gold":
    readFile("tests/data/" & name)
  else: raise newException(ValueError, "unknown dataset: " & name)

proc fastest(run: proc (): int, reps: int, size: int): float =
  ## Warm-up once, then time `reps` runs and return the best MB/s.
  discard run()
  var best = high(float)
  for _ in 0 ..< reps:
    let t0 = getMonoTime()
    discard run()
    let secs = float((getMonoTime() - t0).inNanoseconds) / 1e9
    best = min(best, secs)
  result = float(size) / best / 1e6

when isMainModule:
  let engine = if paramCount() >= 1: paramStr(1) else: "both"
  let reps = if paramCount() >= 2: parseInt(paramStr(2)) else: 5
  let only = if paramCount() >= 3: paramStr(3) else: ""
  doAssert engine in ["qippy", "zlib", "both"], "engine must be qippy, zlib or both"
  let names = if only.len > 0:
    @[only]
  else:
    @["text", "binary", "random", "zeros", "alice29.txt", "urls.10K",
      "paper-100k.pdf", "geo.protodata", "tor-list.gold"]

  echo &"dataset         bytes     compressed  qippy MB/s  zlib MB/s  ratio"
  for name in names:
    let original = generate(name)
    let packed = deflateZlib(original)

    var qOut = ""
    var zOut = ""
    if engine in ["qippy", "both"]:
      qOut = uncompress(packed, dfZlib)
      doAssert qOut == original, "qippy output differs on " & name
    if engine in ["zlib", "both"]:
      zOut = zlibUncompress(packed, original.len)
      doAssert zOut == original, "zlib output differs on " & name

    var qMbs = "-"
    var zMbs = "-"
    if engine in ["qippy", "both"]:
      let mbs = fastest(proc (): int =
        uncompress(packed, dfZlib).len, reps, original.len)
      qMbs = &"{mbs:.1f}"
    if engine in ["zlib", "both"]:
      let mbs = fastest(proc (): int =
        zlibUncompress(packed, original.len).len, reps, original.len)
      zMbs = &"{mbs:.1f}"

    let ratio = float(original.len) / float(packed.len)
    echo &"{name:<14} {original.len:>10}  {packed.len:>10}  {qMbs:>10}  {zMbs:>9}  {ratio:>5.2f}"
