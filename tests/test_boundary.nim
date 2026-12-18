## Boundary tests for the DEFLATE decoder limits. Every stream in this test is
## built by hand at the bit level, independently of qippy's compressor and of C
## zlib. Fixed-Huffman blocks use the codes from RFC 1951 section 3.2.6. Stored
## blocks use BTYPE 00. Header fields and extra bits are written least
## significant bit first. Huffman codes are written most significant bit first,
## as in tests/test_inflate_codes.nim.

import qippy

const
  lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
  lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
    16385, 24577]
  distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

type
  BitWriter = object
    bytes: string
    bitPos: int

proc putBits(w: var BitWriter, value, count: int) =
  for i in 0 ..< count:
    if w.bitPos == 0:
      w.bytes.add '\0'
    if ((value shr i) and 1) == 1:
      w.bytes[^1] = char(ord(w.bytes[^1]) or (1 shl w.bitPos))
    w.bitPos = (w.bitPos + 1) and 7

proc putCode(w: var BitWriter, code, count: int) =
  for i in countdown(count - 1, 0):
    w.putBits((code shr i) and 1, 1)

proc putFixedSymbol(w: var BitWriter, sym: int) =
  if sym < 144: w.putCode(0x30 + sym, 8)
  elif sym < 256: w.putCode(0x190 + sym - 144, 9)
  elif sym < 280: w.putCode(sym - 256, 7)
  else: w.putCode(0xC0 + sym - 280, 8)

proc startFixed(w: var BitWriter) =
  w.putBits(1, 1) # BFINAL
  w.putBits(1, 2) # BTYPE 01: fixed Huffman

proc putMatch(w: var BitWriter, length, distance: int) =
  var lengthIndex = -1
  if length == 258:
    lengthIndex = 28 # canonical symbol 285, no extra bits
  else:
    for i in 0 ..< lengthBase.len:
      if length >= lengthBase[i] and
          length <= lengthBase[i] + (1 shl lengthExtra[i]) - 1:
        lengthIndex = i
        break
  doAssert lengthIndex >= 0, "unencodable match length " & $length
  w.putFixedSymbol(257 + lengthIndex)
  w.putBits(length - lengthBase[lengthIndex], lengthExtra[lengthIndex])

  var distIndex = -1
  for i in 0 ..< distBase.len:
    if distance >= distBase[i] and
        distance <= distBase[i] + (1 shl distExtra[i]) - 1:
      distIndex = i
      break
  doAssert distIndex >= 0, "unencodable distance " & $distance
  w.putCode(distIndex, 5)
  w.putBits(distance - distBase[distIndex], distExtra[distIndex])

proc putStored(w: var BitWriter, data: string, nlen: int) =
  w.putBits(1, 1) # BFINAL
  w.putBits(0, 2) # BTYPE 00: stored
  if w.bitPos != 0:
    w.putBits(0, 8 - w.bitPos)
  w.putBits(data.len, 16)
  w.putBits(nlen, 16)
  w.bytes.add data

proc putEndOfBlock(w: var BitWriter) =
  w.putFixedSymbol(256)

proc expectRefused(stream: string, maxSize: int, label: string) =
  var refused = false
  try:
    discard uncompress(stream, dataFormat = dfDeflate, maxSize = maxSize)
  except QippyError:
    refused = true
  doAssert refused, label & " was accepted"

proc case1MaxSizeExact() =
  var w = BitWriter()
  w.startFixed()
  for c in "hello":
    w.putFixedSymbol(ord(c))
  w.putEndOfBlock()
  let stream = w.bytes

  doAssert uncompress(stream, dataFormat = dfDeflate,
    maxSize = 5) == "hello"
  expectRefused(stream, 4, "maxSize = size - 1")
  echo "  case 1: maxSize exact accepted, maxSize-1 refused"

proc case2MatchEndsAtMaxSize() =
  var w = BitWriter()
  w.startFixed()
  for c in "abc":
    w.putFixedSymbol(ord(c))
  w.putMatch(5, 3)
  w.putEndOfBlock()
  let
    stream = w.bytes
    expected = "abcabcab" # 3 literals + 5-byte match at distance 3

  doAssert uncompress(stream, dataFormat = dfDeflate,
    maxSize = expected.len) == expected
  expectRefused(stream, expected.len - 1, "match past maxSize")
  echo "  case 2: match ending at maxSize accepted, one byte less refused"

proc case3DistanceBoundaries() =
  # distance == lop: valid.
  block:
    var w = BitWriter()
    w.startFixed()
    for c in "xyz":
      w.putFixedSymbol(ord(c))
    w.putMatch(5, 3)
    w.putEndOfBlock()
    let
      stream = w.bytes
      expected = "xyzxyzxy" # 5-byte match from the start of the 3-byte history
    doAssert uncompress(stream, dataFormat = dfDeflate) == expected

  # distance == lop + 1: must fail.
  block:
    var w = BitWriter()
    w.startFixed()
    for c in "abc":
      w.putFixedSymbol(ord(c))
    w.putMatch(3, 4)
    w.putEndOfBlock()
    expectRefused(w.bytes, DefaultMaxDecompressedSize, "distance = lop + 1")

  # A literal distance of 0 cannot be encoded by DEFLATE. Every distance code
  # decodes to at least 1 (RFC 1951 section 3.2.5). This test covers the
  # adjacent guards. A match before any output has distance code 0 and
  # distance 1 > lop 0. The unused fixed 5-bit distance codes 30 and 31
  # must also fail.
  block:
    var w = BitWriter()
    w.startFixed()
    w.putMatch(3, 1)
    w.putEndOfBlock()
    expectRefused(w.bytes, DefaultMaxDecompressedSize, "match before any output")

  for code in 30 .. 31:
    var w = BitWriter()
    w.startFixed()
    w.putFixedSymbol(ord('a'))
    w.putFixedSymbol(257) # length 3
    w.putCode(code, 5) # invalid distance code
    w.putEndOfBlock()
    expectRefused(w.bytes, DefaultMaxDecompressedSize,
      "invalid distance code " & $code)

  echo "  case 3: distance==lop accepted, lop+1/no-history/invalid codes refused"

proc case4StoredBlockNLEN() =
  let payload = "abcd"
  block:
    var w = BitWriter()
    w.putStored(payload, 65535 - payload.len)
    doAssert uncompress(w.bytes, dataFormat = dfDeflate) == payload

  for badNlen in [0, 65535 - payload.len + 1]:
    var w = BitWriter()
    w.putStored(payload, badNlen)
    expectRefused(w.bytes, DefaultMaxDecompressedSize,
      "stored block with NLEN=" & $badNlen)

  echo "  case 4: stored block LEN/NLEN fixed; mismatched NLEN refused"

proc case5MaxLengthMatchIntoSlack() =
  # 8 literal bytes plus a 258-byte match ending at maxSize. The match copy
  # writes past maxSize into the 16-byte slack region. The returned string
  # must still be exact.
  const history = "abcdefgh"
  const total = history.len + 258
  var expected = newStringOfCap(total)
  for i in 0 ..< total:
    expected.add history[i mod history.len]

  var w = BitWriter()
  w.startFixed()
  for c in history:
    w.putFixedSymbol(ord(c))
  w.putMatch(258, history.len)
  w.putEndOfBlock()
  let stream = w.bytes

  let got = uncompress(stream, dataFormat = dfDeflate, maxSize = total)
  doAssert got.len == total, "length " & $got.len & " want " & $total
  doAssert got == expected, "decoded bytes differ in slack boundary case"
  expectRefused(stream, total - 1, "258-byte match past maxSize")
  echo "  case 5: 258-byte match writing into slack decoded exactly"

proc nextRandom(state: var uint64): uint64 =
  state = state xor (state shr 12)
  state = state xor (state shl 25)
  state = state xor (state shr 27)
  result = state * 2685821657736338717'u64

proc zerosStream(total: int): string =
  doAssert total >= 4
  var w = BitWriter()
  w.startFixed()
  w.putFixedSymbol(0)
  var produced = 1
  while total - produced >= 3:
    let length = min(258, total - produced)
    w.putMatch(length, 1)
    produced += length
  while produced < total:
    w.putFixedSymbol(0)
    inc produced
  w.putEndOfBlock()
  result = w.bytes

proc binaryLikeStream(size: int): tuple[stream, expected: string] =
  var
    w = BitWriter()
    expected = newStringOfCap(size)
    state = 0x123456789abcdef'u64
  w.startFixed()
  while expected.len < size:
    let r = nextRandom(state)
    let room = size - expected.len
    if expected.len >= 64 and (r and 1'u64) == 0'u64 and room >= 3:
      let
        length = min(4 + int((r shr 1) and 63'u64), room)
        distance = 1 + int((r shr 8) mod uint64(min(expected.len, 32768)))
      w.putMatch(length, distance)
      for _ in 0 ..< length:
        expected.add expected[expected.len - distance]
    else:
      let c = char(int((r shr 16) and 255'u64))
      w.putFixedSymbol(ord(c))
      expected.add c
  w.putEndOfBlock()
  result = (w.bytes, expected)

proc checkAllPrefixesFail(stream: string, label: string) =
  var silent = 0
  for cut in 0 ..< stream.len:
    var raised = false
    try:
      discard uncompress(stream[0 ..< cut], dataFormat = dfDeflate)
    except QippyError:
      raised = true
    if not raised:
      inc silent
      if silent <= 3:
        echo "  ", label, " prefix of ", cut, " bytes decoded silently"
  doAssert silent == 0,
    $silent & " truncated " & label & " streams decoded without error"
  echo "  case 6: ", label, ": all ", stream.len, " prefixes rejected"

proc case6TruncatedStreams() =
  let zeros = zerosStream(65536)
  doAssert uncompress(zeros, dataFormat = dfDeflate) == newString(65536)
  checkAllPrefixesFail(zeros, "zeros")

  let (binary, expected) = binaryLikeStream(1024)
  doAssert expected.len == 1024
  doAssert uncompress(binary, dataFormat = dfDeflate) == expected
  checkAllPrefixesFail(binary, "binary-like")

proc main() =
  case1MaxSizeExact()
  case2MatchEndsAtMaxSize()
  case3DistanceBoundaries()
  case4StoredBlockNLEN()
  case5MaxLengthMatchIntoSlack()
  case6TruncatedStreams()
  echo "test_boundary: OK"

main()
