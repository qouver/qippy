## Decompression benchmark: qippy against C zlib on the same bytes.
##
## Synthetic inputs come from a fixed seed, so every machine and every commit
## decodes identical data. Real-world inputs are read from `tests/data/`.
## Each input is compressed once with C zlib at level 6 and both decoders must
## return the original bytes before anything is timed.
##
## Usage (run from the repository root):
##   nim c -r -d:release tests/bench_decompress.nim [engine] [reps] [dataset]
##   nim c -r -d:release tests/bench_decompress.nim ab <baseline> <candidate> [rounds] [dataset]
##
## - engine: `qippy`, `zlib`, or `both` (default `both`)
## - reps: timed runs per input; the fastest is reported (default 5)
## - dataset: one of `text`, `binary`, `random`, `zeros`, `period3`, `period5`,
##   `alice29.txt`, `urls.10K`, `paper-100k.pdf`, `geo.protodata`, `tor-list.gold`
##   (default: all)
##
## In `ab` mode, `<baseline>` and `<candidate>` each name a compiled benchmark
## binary or a repository root (the harness is compiled in release mode from
## that root into a temporary directory). Both run interleaved per dataset over
## the rounds (default 3), with the pair order flipping each pair (baseline
## then candidate, candidate then baseline, ...) to cancel drift. Each process
## repeats timed runs to cover at least 0.75 s (minimum 5 reps); its fastest
## rate is used. Inputs whose single decode takes under 100 us use 1.5 s and 8
## pairs per round to average scheduler noise. Medians use all paired samples.
## Each dataset records the machine load average before and after its rounds,
## and the output records the Nim and zlib versions.
##
## MB in the output is 10^6 bytes. Peak memory is measured by running one
## engine on one dataset under `/usr/bin/time -l` (or `-v` on Linux) with
## `reps` set to 1; the harness's own input buffers are the same for every
## commit, so the difference between two commits is the decoder's.

import std/[algorithm, math, monotimes, os, osproc, strformat, strutils, times]
import qippy

{.passL: "-lz".}
proc compress2(dest: ptr uint8, destLen: ptr culong, source: ptr uint8,
    sourceLen: culong, level: cint): cint {.importc, cdecl.}
proc zUncompress(dest: ptr uint8, destLen: ptr culong, source: ptr uint8,
    sourceLen: culong): cint {.importc: "uncompress", cdecl.}
proc compressBound(sourceLen: culong): culong {.importc, cdecl.}
proc zlibVersion(): cstring {.importc, cdecl.}

const
  DataSize = 20 * 1024 * 1024
  Seed = 20260101'u64
  AbCalibrationReps = 10
  AbCalibrationSeconds = 0.25
  AbMinReps = 5
  AbMaxReps = 200000
  AbTargetSeconds = 0.75
  AbShortTargetSeconds = 1.5
  AbShortRunSeconds = 0.0001
  AbPairsPerRound = 2
  AbShortPairsPerRound = 8
  AbDatasets = ["text", "binary", "random", "zeros", "period3", "period5",
    "alice29.txt", "urls.10K", "paper-100k.pdf", "geo.protodata",
    "tor-list.gold"]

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

proc periodicData(size, period: int): string =
  var rng = initRng(Seed + uint64(period))
  var pattern = newString(period)
  for i in 0 ..< period:
    pattern[i] = char(int(rng.next() shr 56))
  result = newString(size)
  for i in 0 ..< size:
    result[i] = pattern[i mod period]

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
  of "period3": periodicData(DataSize, 3)
  of "period5": periodicData(DataSize, 5)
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

type
  ResolvedBench = object
    path: string
    workingDir: string

  AbSample = object
    name: string
    bytes: int
    compressed: int
    baseline: seq[float]
    candidate: seq[float]

  BenchRow = object
    name: string
    bytes: int
    compressed: int
    qippyMbs: float

proc median(values: openArray[float]): float =
  var sorted = newSeqOfCap[float](values.len)
  for value in values:
    sorted.add value
  sorted.sort()
  let mid = sorted.len div 2
  if sorted.len mod 2 == 1:
    result = sorted[mid]
  else:
    result = (sorted[mid - 1] + sorted[mid]) / 2.0

proc loadAverage(): string =
  for command in ["sysctl -n vm.loadavg", "uptime"]:
    try:
      let (output, code) = execCmdEx(command)
      if code == 0 and output.strip().len > 0:
        return output.strip()
    except CatchableError:
      discard
  result = "unknown"

proc resolveBench(spec, label: string): ResolvedBench =
  if fileExists(spec):
    return ResolvedBench(path: absolutePath(spec),
      workingDir: getCurrentDir())
  if not dirExists(spec):
    raise newException(ValueError,
      "not a compiled binary or source root: " & spec)
  let root = absolutePath(spec)
  let source = root / "tests" / "bench_decompress.nim"
  if not fileExists(source):
    raise newException(ValueError, "source root has no " & source)
  let tmp = getTempDir() / "qippy-bench-ab"
  createDir(tmp)
  let bin = tmp / ("bench_" & label)
  let nimcache = tmp / ("nimcache_" & label)
  let command = "nim c -d:release --hints:off -o:" & quoteShell(bin) &
    " --nimcache:" & quoteShell(nimcache) & " " & quoteShell(source)
  echo &"building {label} from source root: {spec}"
  let (output, code) = execCmdEx(command, workingDir = root)
  if code != 0:
    raise newException(IOError, "build failed with exit code " & $code &
      ":\n" & output)
  result = ResolvedBench(path: bin, workingDir: root)

proc runBench(bench: ResolvedBench, dataset: string, reps: int): string =
  var command = &"{quoteShell(bench.path)} qippy {reps}"
  if dataset.len > 0:
    command.add " " & quoteShell(dataset)
  let (output, code) = execCmdEx(command, workingDir = bench.workingDir)
  if code != 0:
    raise newException(IOError,
      "benchmark failed with exit code " & $code & ":\n" & output)
  result = output

proc parseRows(output: string): seq[BenchRow] =
  for line in output.splitLines():
    let trimmed = line.strip()
    if trimmed.len == 0 or trimmed.startsWith("#") or
        trimmed.startsWith("dataset"):
      continue
    let cols = trimmed.splitWhitespace()
    if cols.len != 6 or cols[3] == "-":
      raise newException(ValueError, "unexpected bench row: " & line)
    result.add BenchRow(name: cols[0], bytes: parseInt(cols[1]),
      compressed: parseInt(cols[2]), qippyMbs: parseFloat(cols[3]))

proc acceptRow(sample: var AbSample, role: string, row: BenchRow): void =
  if row.name != sample.name:
    raise newException(ValueError,
      &"{role} returned dataset {row.name}, expected {sample.name}")
  if sample.bytes == 0:
    sample.bytes = row.bytes
    sample.compressed = row.compressed
  elif sample.bytes != row.bytes or sample.compressed != row.compressed:
    raise newException(ValueError,
      "dataset bytes or compressed size changed: " & row.name)

proc singleRow(output: string, sample: var AbSample,
    role: string): BenchRow =
  let rows = parseRows(output)
  if rows.len != 1:
    raise newException(ValueError,
      &"{role} returned {rows.len} rows for {sample.name}")
  result = rows[0]
  acceptRow(sample, role, result)

proc repsForDuration(bytes: int, mbs: float, seconds: float): int =
  if bytes <= 0 or mbs <= 0:
    return AbMinReps
  let perRunSeconds = float(bytes) / (mbs * 1e6)
  let wanted = int(ceil(seconds / perRunSeconds))
  result = max(AbMinReps, min(wanted, AbMaxReps))

proc calibrate(bench: ResolvedBench, sample: var AbSample,
    role: string): float =
  var row = singleRow(runBench(bench, sample.name, AbCalibrationReps),
    sample, role)
  let calibrationReps = repsForDuration(row.bytes, row.qippyMbs,
    AbCalibrationSeconds)
  if calibrationReps > AbCalibrationReps:
    row = singleRow(runBench(bench, sample.name, calibrationReps),
      sample, role)
  result = row.qippyMbs

proc usageError(): void =
  stderr.writeLine("usage: bench_decompress [engine] [reps] [dataset]")
  stderr.writeLine("       bench_decompress ab <baseline> <candidate> [rounds] [dataset]")
  quit(1)

proc runAb() =
  if paramCount() < 3 or paramCount() > 5:
    usageError()
  let baselineSpec = paramStr(2)
  let candidateSpec = paramStr(3)
  let rounds = if paramCount() >= 4: parseInt(paramStr(4)) else: 3
  if rounds < 1:
    raise newException(ValueError, "rounds must be at least 1")
  let only = if paramCount() >= 5: paramStr(5) else: ""
  if only.len > 0 and only notin AbDatasets:
    raise newException(ValueError, "unknown dataset: " & only)
  let names = if only.len > 0: @[only] else: @AbDatasets

  let baseline = resolveBench(baselineSpec, "baseline")
  let candidate = resolveBench(candidateSpec, "candidate")

  var samples: seq[AbSample]
  for name in names:
    samples.add AbSample(name: name)

  let zlibVer = $zlibVersion()
  echo &"A/B benchmark: baseline={baselineSpec}"
  echo &"candidate={candidateSpec}"
  echo &"baseline binary: {baseline.path}"
  echo &"candidate binary: {candidate.path}"
  echo &"rounds={rounds}, target {AbTargetSeconds} s of timed runs per process (minimum {AbMinReps} reps)"
  echo &"order alternates per pair: baseline-candidate, candidate-baseline, ..."
  echo &"fast decodes (<{int(AbShortRunSeconds * 1e6)} us): target {AbShortTargetSeconds} s, {AbShortPairsPerRound} pairs per round; other inputs: {AbPairsPerRound} pairs per round"
  echo &"# Nim {NimVersion}, zlib {zlibVer}"

  let benches = [baseline, candidate]
  let roles = ["baseline", "candidate"]
  for sample in samples.mitems:
    var mbsByRole: array[2, float]
    for i in 0 .. 1:
      mbsByRole[i] = calibrate(benches[i], sample, roles[i])
    let fastestMbs = max(mbsByRole[0], mbsByRole[1])
    let shortDecode = sample.bytes > 0 and fastestMbs > 0 and
      float(sample.bytes) / (fastestMbs * 1e6) < AbShortRunSeconds
    let sampleTarget = if shortDecode: AbShortTargetSeconds
      else: AbTargetSeconds
    var repsByRole: array[2, int]
    for i in 0 .. 1:
      repsByRole[i] = repsForDuration(sample.bytes, mbsByRole[i],
        sampleTarget)
    let pairsPerRound = if shortDecode: AbShortPairsPerRound
      else: AbPairsPerRound
    let loadBefore = loadAverage()
    for round in 1 .. rounds:
      for pair in 0 ..< pairsPerRound:
        for step in 0 .. 1:
          let i = if pair mod 2 == 0: step else: 1 - step
          let output = runBench(benches[i], sample.name, repsByRole[i])
          let row = singleRow(output, sample, roles[i])
          if i == 0:
            sample.baseline.add row.qippyMbs
          else:
            sample.candidate.add row.qippyMbs
    echo &"dataset {sample.name}: reps {repsByRole[0]}/{repsByRole[1]} (baseline/candidate), pairs/round {pairsPerRound}, load average {loadBefore} -> {loadAverage()}"

  echo &"load average after runs: {loadAverage()}"
  echo ""
  echo "dataset        baseline MB/s  candidate MB/s  median ratio"
  for sample in samples:
    if sample.baseline.len != sample.candidate.len or
        sample.baseline.len == 0:
      raise newException(ValueError,
        "incomplete pairs for dataset: " & sample.name)
    var ratios: seq[float]
    for i in 0 ..< sample.baseline.len:
      ratios.add sample.candidate[i] / sample.baseline[i]
    echo &"{sample.name:<14} {median(sample.baseline):>13.1f}  {median(sample.candidate):>14.1f}  {median(ratios):>12.4f}"

when isMainModule:
  if paramCount() >= 1 and paramStr(1) == "ab":
    runAb()
  else:
    let engine = if paramCount() >= 1: paramStr(1) else: "both"
    let reps = if paramCount() >= 2: parseInt(paramStr(2)) else: 5
    let only = if paramCount() >= 3: paramStr(3) else: ""
    doAssert engine in ["qippy", "zlib", "both"], "engine must be qippy, zlib or both"
    let names = if only.len > 0:
      @[only]
    else:
      @AbDatasets

    echo &"# Nim {NimVersion}, zlib {zlibVersion()}"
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
