## Mutation fuzzer for qippy's decompression entry points. Compiled with
## AddressSanitizer, so an out-of-bounds read or write aborts with a report.
## Expected failures (QippyError) are counted; anything else is a finding.

import qippy
import std/[random, os, strutils]

let iterations = parseInt(getEnv("QIPPY_FUZZ_ITERATIONS", "60000"))

proc mutate(rng: var Rand, src: string): string =
  result = src
  if result.len == 0:
    return
  case rng.rand(5)
  of 0:
    # flip random bits in random bytes
    for _ in 0 .. rng.rand(7):
      let i = rng.rand(result.len - 1)
      result[i] = char(uint8(result[i]) xor uint8(1 shl rng.rand(7)))
  of 1:
    # overwrite a window with random bytes
    let start = rng.rand(result.len - 1)
    for i in start ..< min(result.len, start + 1 + rng.rand(16)):
      result[i] = char(rng.rand(255))
  of 2:
    # truncate
    result.setLen(rng.rand(result.len - 1))
  of 3:
    # extend with junk
    for _ in 0 .. rng.rand(64):
      result.add char(rng.rand(255))
  of 4:
    # set a length-like field to an extreme value
    let i = rng.rand(result.len - 1)
    result[i] = char(0xFF)
    if i + 1 < result.len: result[i + 1] = char(0xFF)
  else:
    # duplicate a chunk
    let start = rng.rand(result.len - 1)
    let n = min(result.len - start, 1 + rng.rand(32))
    result.insert(result[start ..< start + n], rng.rand(result.len))

proc main() =
  let seedDir = paramStr(1)
  var seeds: seq[(string, CompressedDataFormat)]
  for kind, path in walkDir(seedDir):
    if kind != pcFile: continue
    let data = readFile(path)
    # Seed every format from every sample so each parser gets mutated input.
    seeds.add (compress(data, dataFormat = dfGzip), dfGzip)
    seeds.add (compress(data, dataFormat = dfZlib), dfZlib)
    seeds.add (compress(data, dataFormat = dfDeflate), dfDeflate)
  var rng = initRand(20260101)
  var expected, unexpected, total: int
  for i in 0 ..< iterations:
    let (seed, fmt) = seeds[rng.rand(seeds.high)]
    let input = mutate(rng, seed)
    total.inc
    try:
      discard uncompress(input, fmt)
      expected.inc
    except QippyError:
      expected.inc
    except CatchableError as e:
      unexpected.inc
      if unexpected <= 5:
        echo "non-QippyError ", e.name, ": ", e.msg.splitLines()[0]
  echo "iterations=", total, " handled=", expected, " other-exceptions=", unexpected

main()
