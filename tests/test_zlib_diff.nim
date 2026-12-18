## Differential test: qippy against C zlib on generated and mutated streams.
##
## Each iteration generates deterministic pseudo-random data, compresses it
## with C zlib in one of the zlib, gzip or raw deflate formats, then checks
## the pristine stream and three mutations: flip one bit, truncate at a random
## length, overwrite one byte. For every input, if zlib accepts then qippy must
## accept with identical output, and if zlib rejects then qippy must raise
## QippyError. The seed is fixed so a failure reproduces from the iteration
## number.
##
## Usage (run from the repository root):
##   nim c -r -d:release tests/test_zlib_diff.nim
##   QIPPY_DIFF_ITERATIONS=2000 nim c -r -d:release tests/test_zlib_diff.nim
##
## Known differences, listed explicitly rather than skipped:
## - gzip FEXTRA: C zlib accepts the extra field; qippy rejects with
##   "Currently unsupported flags are set" (safe by design, plan section 6.5).
## - gzip FHCRC: qippy skips the header CRC16 without validation (known gap,
##   plan section 6.5, task T-301); zlib validates it and rejects a wrong CRC16.
## - Trailing bytes after a zlib or gzip stream: C zlib accepts the stream and
##   reports the unused input; qippy reads the trailer from the end of the
##   buffer and rejects. Raw deflate has no trailer, so both accept trailing
##   bytes and the outputs must match.
## - zlib FDICT: qippy rejects with "Preset dictionary is not yet supported";
##   C zlib returns Z_NEED_DICT, which counts as rejection because no
##   dictionary is supplied. Both reject, so no exception is needed.

import std/[os, strformat, strutils]
import qippy

{.passL: "-lz".}

const
  Seed = 20260101'u64
  DefaultIterations = 200
  MaxOutput = 16 * 1024 * 1024

type
  Rng = object
    state: uint64

  ZStream = object
    next_in: ptr uint8
    avail_in: cuint
    total_in: culong
    next_out: ptr uint8
    avail_out: cuint
    total_out: culong
    msg: cstring
    state: pointer
    zalloc: pointer
    zfree: pointer
    opaque: pointer
    data_type: cint
    adler: culong
    reserved: culong

  ZDecodeResult = object
    accepted: bool
    code: cint
    outputLen: int
    leftover: int

const
  Z_OK = 0.cint
  Z_STREAM_END = 1.cint
  Z_FINISH = 4.cint
  Z_DEFLATED = 8.cint
  Z_DEFAULT_STRATEGY = 0.cint

proc zlibVersion(): cstring {.importc, cdecl.}
proc deflateInit2(strm: ptr ZStream, level, compressionMethod, windowBits,
    memLevel, strategy: cint, version: cstring, streamSize: cint): cint
    {.importc: "deflateInit2_", cdecl.}
proc deflate(strm: ptr ZStream, flush: cint): cint {.importc, cdecl.}
proc deflateEnd(strm: ptr ZStream): cint {.importc, cdecl.}
proc deflateBound(strm: ptr ZStream, sourceLen: culong): culong
    {.importc, cdecl.}
proc inflateInit2(strm: ptr ZStream, windowBits: cint, version: cstring,
    streamSize: cint): cint {.importc: "inflateInit2_", cdecl.}
proc inflate(strm: ptr ZStream, flush: cint): cint {.importc, cdecl.}
proc inflateEnd(strm: ptr ZStream): cint {.importc, cdecl.}
proc zlibCrc32(crc: culong, buf: pointer, len: cuint): culong
    {.importc: "crc32", cdecl.}

proc initRng(seed: uint64): Rng =
  Rng(state: seed)

proc next(r: var Rng): uint64 =
  # xorshift64*, fixed constants so the stream never changes
  r.state = r.state xor (r.state shr 12)
  r.state = r.state xor (r.state shl 25)
  r.state = r.state xor (r.state shr 27)
  result = r.state * 2685821657736338717'u64

proc windowBits(fmt: CompressedDataFormat): cint =
  case fmt
  of dfZlib: 15
  of dfGzip: 31
  of dfDeflate: -15
  else: raise newException(ValueError, "format not supported: " & $fmt)

proc zlibCompress(data: string, fmt: CompressedDataFormat, level: cint): string =
  var zs = ZStream()
  let rc = deflateInit2(addr zs, level, Z_DEFLATED, windowBits(fmt), 8,
      Z_DEFAULT_STRATEGY, zlibVersion(), cint(sizeof(ZStream)))
  doAssert rc == Z_OK, "deflateInit2 failed: " & $rc
  defer:
    doAssert deflateEnd(addr zs) == Z_OK

  let bound = max(int(deflateBound(addr zs, culong(data.len))), 1)
  result = newString(bound)
  zs.next_in = cast[ptr uint8](data.cstring)
  zs.avail_in = cuint(data.len)
  zs.next_out = cast[ptr uint8](result.cstring)
  zs.avail_out = cuint(result.len)
  let rc2 = deflate(addr zs, Z_FINISH)
  doAssert rc2 == Z_STREAM_END, "deflate failed: " & $rc2
  result.setLen(int(zs.total_out))

proc zlibDecompress(src: string, fmt: CompressedDataFormat,
    outBuf: var string): ZDecodeResult =
  var zs = ZStream()
  let rc0 = inflateInit2(addr zs, windowBits(fmt), zlibVersion(),
      cint(sizeof(ZStream)))
  doAssert rc0 == Z_OK, "inflateInit2 failed: " & $rc0

  zs.next_in = cast[ptr uint8](src.cstring)
  zs.avail_in = cuint(src.len)
  zs.next_out = cast[ptr uint8](outBuf.cstring)
  zs.avail_out = cuint(MaxOutput)
  let rc = inflate(addr zs, Z_FINISH)
  result.code = rc
  result.accepted = rc == Z_STREAM_END
  result.outputLen = int(zs.total_out)
  result.leftover = int(zs.avail_in)
  doAssert inflateEnd(addr zs) == Z_OK

proc randomData(rng: var Rng): string =
  let
    size = int(rng.next() mod 8193'u64)
    kind = int(rng.next() mod 4'u64)
  result = newString(size)
  case kind
  of 0:
    # uniform random bytes: incompressible, so streams stay short
    for i in 0 ..< size:
      result[i] = char(rng.next() shr 56)
  of 1:
    # zero runs: highly compressible
    for i in 0 ..< size:
      result[i] = '\0'
  of 2:
    # small alphabet: text-like streams
    for i in 0 ..< size:
      result[i] = char(ord('a') + int(rng.next() mod 4'u64))
  else:
    # random bytes broken up by repeated runs
    var i = 0
    while i < size:
      if (rng.next() and 1'u64) == 0'u64:
        let
          runLen = min(int(rng.next() mod 32'u64) + 1, size - i)
          value = char(rng.next() shr 56)
        for k in 0 ..< runLen:
          result[i + k] = value
        i += runLen
      else:
        result[i] = char(rng.next() shr 56)
        inc i

proc mutateFlipBit(rng: var Rng, src: string): (string, string) =
  let
    pos = int(rng.next() mod uint64(src.len))
    bit = int(rng.next() mod 8'u64)
  result[0] = src
  result[0][pos] = char(uint8(result[0][pos]) xor (1'u8 shl bit))
  result[1] = &"flip bit {bit} at byte {pos}"

proc mutateTruncate(rng: var Rng, src: string): (string, string) =
  let cut = int(rng.next() mod uint64(src.len))
  result[0] = src[0 ..< cut]
  result[1] = &"truncate to {cut} bytes"

proc mutateOverwrite(rng: var Rng, src: string): (string, string) =
  let
    pos = int(rng.next() mod uint64(src.len))
    old = uint8(src[pos])
  var value = uint8(rng.next() and 0xff'u64)
  if value == old:
    value = value xor 1'u8
  result[0] = src
  result[0][pos] = char(value)
  result[1] = &"overwrite 0x{old:02x} with 0x{value:02x} at byte {pos}"

proc isGzip(src: string): bool =
  src.len >= 10 and uint8(src[0]) == 31'u8 and uint8(src[1]) == 139'u8 and
    uint8(src[2]) == 8'u8

proc gzipFlag(src: string, mask: uint8): bool =
  isGzip(src) and (uint8(src[3]) and mask) != 0'u8

proc gzipHcrcPos(src: string): int =
  ## Returns the offset of the FHCRC field, or -1 when absent or malformed.
  if not gzipFlag(src, 0b0000_0010'u8):
    return -1
  let flg = uint8(src[3])
  var pos = 10
  if (flg and 0b0000_0100'u8) != 0: # FEXTRA
    if pos + 2 > src.len:
      return -1
    let xlen = int(uint8(src[pos])) or (int(uint8(src[pos + 1])) shl 8)
    pos += 2 + xlen
  if (flg and 0b0000_1000'u8) != 0: # FNAME
    while pos < src.len and src[pos] != '\0':
      inc pos
    if pos >= src.len:
      return -1
    inc pos
  if (flg and 0b0001_0000'u8) != 0: # FCOMMENT
    while pos < src.len and src[pos] != '\0':
      inc pos
    if pos >= src.len:
      return -1
    inc pos
  if pos + 2 > src.len:
    return -1
  pos

proc gzipHcrcExpected(src: string, pos: int): uint16 =
  uint16(zlibCrc32(culong(0), src.cstring, cuint(pos)) and culong(0xffff))

proc gzipHcrcMismatch(src: string, pos: var int): bool =
  pos = gzipHcrcPos(src)
  if pos < 0:
    return false
  let stored = uint16(uint8(src[pos])) or (uint16(uint8(src[pos + 1])) shl 8)
  gzipHcrcExpected(src, pos) != stored

proc outputDiff(q: string, zBuf: string, zLen: int): string =
  if q.len != zLen:
    return &"qippy len {q.len} vs zlib len {zLen}"
  for i in 0 ..< zLen:
    if q[i] != zBuf[i]:
      return &"first difference at byte {i}: qippy 0x{uint8(q[i]):02x} zlib 0x{uint8(zBuf[i]):02x}"
  return ""

proc checkInput(iteration: int, label, src: string,
    fmt: CompressedDataFormat, zBuf: var string) =
  let zr = zlibDecompress(src, fmt, zBuf)
  var
    qippyAccepted = true
    qippyOutput = ""
    qippyError = ""
  try:
    qippyOutput = uncompress(src, fmt, MaxOutput)
  except QippyError as e:
    qippyAccepted = false
    qippyError = e.msg
  except CatchableError as e:
    doAssert false, &"iteration {iteration} {label} {fmt}: qippy raised non-QippyError {e.name}: {e.msg}"

  if zr.accepted and qippyAccepted:
    let diff = outputDiff(qippyOutput, zBuf, zr.outputLen)
    doAssert diff.len == 0, &"iteration {iteration} ({label}) {fmt}: both accept but output differs: {diff}"

  elif zr.accepted and not qippyAccepted:
    # Listed exceptions where zlib accepts and qippy rejects.
    let knownGzipExtra = fmt == dfGzip and gzipFlag(src, 0b0000_0100'u8)
    if knownGzipExtra:
      doAssert qippyError.contains("unsupported flags"),
        &"iteration {iteration} ({label}) {fmt}: gzip FEXTRA case rejected for an unexpected reason: {qippyError}"
    elif zr.leftover > 0 and fmt in [dfZlib, dfGzip]:
      # Trailing bytes: qippy reads the trailer from the end of the buffer.
      # Confirm the consumed stream itself decodes correctly so a real decode
      # mismatch cannot hide behind this exception.
      let consumed = src[0 ..< src.len - zr.leftover]
      var trimmed = ""
      var trimmedOk = true
      var trimmedError = ""
      try:
        trimmed = uncompress(consumed, fmt, MaxOutput)
      except QippyError as e:
        trimmedOk = false
        trimmedError = e.msg
      doAssert trimmedOk,
        &"iteration {iteration} ({label}) {fmt}: zlib accepted with {zr.leftover} trailing bytes, but qippy also rejected the {consumed.len}-byte stream: {trimmedError}"
      let diff = outputDiff(trimmed, zBuf, zr.outputLen)
      doAssert diff.len == 0,
        &"iteration {iteration} ({label}) {fmt}: trailing-bytes stream output differs: {diff}"
    else:
      doAssert false, &"iteration {iteration} ({label}) {fmt}: zlib accepted ({zr.outputLen} bytes, {zr.leftover} left) but qippy rejected: {qippyError}"

  elif not zr.accepted and qippyAccepted:
    # Listed exception where qippy accepts and zlib rejects.
    var hcrcPos = -1
    if fmt == dfGzip and gzipHcrcMismatch(src, hcrcPos):
      # qippy skips FHCRC validation. Repair the header CRC16 and confirm both
      # decoders then accept with identical output, so this exception covers
      # only the skipped header check.
      var fixed = src
      let crc = gzipHcrcExpected(src, hcrcPos)
      fixed[hcrcPos] = char(crc and 0xff'u16)
      fixed[hcrcPos + 1] = char(crc shr 8)
      let fixedZ = zlibDecompress(fixed, dfGzip, zBuf)
      doAssert fixedZ.accepted,
        &"iteration {iteration} ({label}) {fmt}: FHCRC exception, but zlib still rejects the repaired header (code {fixedZ.code})"
      var fixedQ = ""
      var fixedQOk = true
      var fixedQError = ""
      try:
        fixedQ = uncompress(fixed, dfGzip, MaxOutput)
      except QippyError as e:
        fixedQOk = false
        fixedQError = e.msg
      doAssert fixedQOk,
        &"iteration {iteration} ({label}) {fmt}: FHCRC exception, but qippy rejects the repaired header: {fixedQError}"
      let diff = outputDiff(fixedQ, zBuf, fixedZ.outputLen)
      doAssert diff.len == 0,
        &"iteration {iteration} ({label}) {fmt}: FHCRC exception output differs: {diff}"
    else:
      doAssert false, &"iteration {iteration} ({label}) {fmt}: zlib rejected (code {zr.code}) but qippy accepted {qippyOutput.len} bytes"

proc main() =
  let iterations = parseInt(getEnv("QIPPY_DIFF_ITERATIONS", $DefaultIterations))
  doAssert iterations >= 0, "QIPPY_DIFF_ITERATIONS must not be negative"

  var
    rng = initRng(Seed)
    zBuf = newString(MaxOutput)
    total = 0
    formats = [dfZlib, dfGzip, dfDeflate]
  for i in 0 ..< iterations:
    let
      data = randomData(rng)
      fmt = formats[i mod formats.len]
      level = cint(rng.next() mod 10'u64)
      packed = zlibCompress(data, fmt, level)
    var cases: seq[(string, string)]
    cases.add ("pristine", packed)
    cases.add mutateFlipBit(rng, packed)
    cases.add mutateTruncate(rng, packed)
    cases.add mutateOverwrite(rng, packed)
    for (label, input) in cases:
      checkInput(i, label, input, fmt, zBuf)
      inc total

  echo &"test_zlib_diff: OK ({total} inputs, {iterations} iterations, seed {Seed})"

main()
