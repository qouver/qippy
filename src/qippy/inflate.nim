## Internal module of qippy. Not part of the supported API.
import bitstreams, common, internal

when defined(clang):
  func bitreverse16(v: uint16): uint16 {.importc: "__builtin_bitreverse16", nodecl.}
  proc reverseBits(v: uint16): uint16 {.inline.} =
    bitreverse16(v)
else:
  import std/bitops

const
  fastBits = 9
  fastMask = (1 shl fastBits) - 1

type Huffman = object
  firstCode, firstSymbol: array[16, uint16]
  maxCodes: array[17, uint32]
  # lengths: array[288, uint8]
  values: array[288, uint16]
  fast: array[1 shl fastBits, uint16]

when defined(release):
  {.push checks: off.}

proc initHuffman(codeLengths: openArray[uint8]): Huffman =
  ## See https://raw.githubusercontent.com/madler/zlib/master/doc/algorithm.txt

  var histogram: array[17, uint16]
  for i in 0 ..< codeLengths.len:
    inc histogram[codeLengths[i]]
  histogram[0] = 0

  for i in 1 ..< 16:
    if histogram[i] > (1.uint16 shl i):
      failUncompress()

  var
    code: uint32
    k: uint16
    nextCode: array[16, uint32]
  for i in 1 ..< 16:
    nextCode[i] = code
    result.firstCode[i] = code.uint16
    result.firstSymbol[i] = k
    code = code + histogram[i]
    if histogram[i] > 0.uint16 and code - 1 >= (1.uint32 shl i):
      failUncompress()
    result.maxCodes[i] = (code shl (16 - i))
    code = code shl 1
    k += histogram[i]

  result.maxCodes[16] = 1 shl 16

  for i, len in codeLengths:
    if len > 0.uint8:
      let symbolId =
        nextCode[len] - result.firstCode[len] + result.firstSymbol[len]
      # result.lengths[symbolId] = len
      result.values[symbolId] = i.uint16
      if len <= fastBits:
        let fast = (len.uint16 shl fastBits) or i.uint16
        var k = reverseBits(nextCode[len].uint16) shr (16.uint16 - len)
        while k < (1 shl fastBits):
          result.fast[k] = fast
          k += (1.uint16 shl len)
      inc nextCode[len]

proc decodeSymbolSlow(b: var BitStreamReader, h: Huffman): uint16 =
  let
    k = reverseBits(b.bitBuffer.uint16)
    maxCodeLength = h.maxCodes.len.uint16
  var codeLength = fastBits.uint16 + 1
  while codeLength < maxCodeLength:
    if k.uint32 < h.maxCodes[codeLength]:
      break
    inc codeLength

  if codeLength >= 16.uint16:
    # Bad code length. Instead of raising an exception here though,
    # let the checks handling this return value call failUncompress().
    # For some reason failUncompress() here has significant performance impact
    # on M1 arm64.
    return uint16.high

  let symbolId =
    (k shr (16.uint16 - codeLength)) -
    h.firstCode[codeLength] +
    h.firstSymbol[codeLength]

  result = h.values[symbolId]
  b.bitBuffer = b.bitBuffer shr codeLength
  b.bitsBuffered -= codeLength.int

proc decodeSymbol(b: var BitStreamReader, h: Huffman): uint16 {.inline.} =
  ## This function is the most important for inflate performance.
  let fast = h.fast[b.bitBuffer and fastMask]
  if fast > 0.uint16:
    let codeLength = fast shr fastBits
    result = fast and fastMask
    b.bitBuffer = b.bitBuffer shr codeLength
    b.bitsBuffered -= codeLength.int
  else: # Slow path
    result = b.decodeSymbolSlow(h)

proc failOutputLimit(maxSize: int) {.noreturn, raises: [QippyError].} =
  raise newException(QippyError,
    "Decompressed data exceeds the size limit of " & $maxSize & " bytes")

type BlockTables = object
  ## Per-block decode tables. They live in the caller's frame so the symbol
  ## loop holds no large stack arrays: gcc's AddressSanitizer re-unpoisons
  ## every large in-scope local at each goto label, and the generated C has a
  ## label per branch of the loop.
  literalsHuffman, distancesHuffman: Huffman
  litTab, distTab: array[1 shl fastBits, uint32]

proc decodeSymbols(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  maxSize: int,
  t: var BlockTables
) {.noinline, raises: [QippyError].}

proc inflateBlock(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  fixedCodes: bool,
  maxSize: int
) =
  var t: BlockTables
  template literalsHuffman: untyped = t.literalsHuffman
  template distancesHuffman: untyped = t.distancesHuffman
  template litTab: untyped = t.litTab
  template distTab: untyped = t.distTab
  if fixedCodes:
    literalsHuffman = initHuffman(fixedLitLenCodeLengths)
    distancesHuffman = initHuffman(fixedDistanceCodeLengths)
  else:
    let
      hlit = b.readBits(5).int + 257
      hdist = b.readBits(5).int + 1
      hclen = b.readBits(4).int + 4

    if hlit > maxLitLenCodes:
      failUncompress()

    if hdist > maxDistanceCodes:
      failUncompress()

    var clcls: array[19, uint8]
    for i in 0 ..< hclen:
      clcls[clclOrder[i]] = b.readBits(3).uint8

    let clclsHuffman = initHuffman(clcls)

    # From RFC 1951, all code lengths form a single sequence of HLIT + HDIST
    # This means the max unpacked length is 31 + 31 + 257 + 1 = 320

    var
      unpacked: array[320, uint8]
      i: int
    while i != hlit + hdist:
      if b.bitsBuffered < 15:
        b.fillBitBuffer()
      let symbol = decodeSymbol(b, clclsHuffman)
      if b.bitsBuffered < 0:
        failEndOfBuffer()
      if symbol <= 15:
        unpacked[i] = symbol.uint8
        inc i
      elif symbol == 16:
        if i == 0:
          failUncompress()
        let
          prev = unpacked[i - 1]
          repeatCount = b.readBits(2).int + 3
        if i + repeatCount > unpacked.len:
          failUncompress()
        for _ in 0 ..< repeatCount:
          unpacked[i] = prev
          inc i
      elif symbol == 17:
        let repeatZeroCount = b.readBits(3).int + 3
        i += repeatZeroCount
      elif symbol == 18:
        let repeatZeroCount = b.readBits(7).int + 11
        i += repeatZeroCount
      else:
        raise newException(QippyError, "Invalid symbol")

      if i > hlit + hdist:
        failUncompress()

    literalsHuffman = initHuffman(unpacked.toOpenArray(0, hlit - 1))
    distancesHuffman = initHuffman(unpacked.toOpenArray(hlit, hlit + hdist - 1))

  # Combined lookup tables, indexed by the next fastBits input bits. One lookup
  # decodes a literal, end of block or length; a second decodes a distance.
  # Literal/length entry: bits 0..4 code length, 5..9 extra bits,
  # 10..11 kind (1 literal, 2 length, 3 end of block), 16..31 literal or base.
  # Distance entry: bits 0..4 code length, 5..9 extra bits, 16..31 base.
  # A zero entry means the code is longer than fastBits: take the slow path.
  for k in 0 ..< (1 shl fastBits):
    let e = literalsHuffman.fast[k]
    if e != 0:
      let
        sym = int(e and fastMask)
        codeLen = uint32(e shr fastBits)
      if sym < 256:
        litTab[k] = (uint32(sym) shl 16) or (1'u32 shl 10) or codeLen
      elif sym == 256:
        litTab[k] = (3'u32 shl 10) or codeLen
      elif sym - 257 < baseLengths.len:
        let lengthIdx = sym - 257
        litTab[k] = (uint32(baseLengths[lengthIdx]) shl 16) or (2'u32 shl 10) or
          (uint32(baseLengthsExtraBits[lengthIdx]) shl 5) or codeLen
    let d = distancesHuffman.fast[k]
    if d != 0:
      let sym = int(d and fastMask)
      if sym < baseDistances.len:
        distTab[k] = (uint32(baseDistances[sym]) shl 16) or
          (uint32(baseDistanceExtraBits[sym]) shl 5) or uint32(d shr fastBits)

  decodeSymbols(dst, b, op, maxSize, t)

proc decodeSymbols(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  maxSize: int,
  t: var BlockTables
) {.noinline, raises: [QippyError].} =
  template literalsHuffman: untyped = t.literalsHuffman
  template distancesHuffman: untyped = t.distancesHuffman
  template litTab: untyped = t.litTab
  template distTab: untyped = t.distTab
  # The loop keeps the bit state in locals. sync writes it back to b for the
  # checked reader paths; load reads it again afterwards.
  var
    bb = b.bitBuffer
    nb = b.bitsBuffered
    pos = b.pos
    lop = op
    outLen = dst.len
    outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
  let
    srcp = b.src
    srcLen = b.len

  template sync() =
    b.bitBuffer = bb
    b.bitsBuffered = nb
    b.pos = pos

  template load() =
    bb = b.bitBuffer
    nb = b.bitsBuffered
    pos = b.pos

  # Tops nb up to 56 or more bits. The fast path reads 8 bytes and counts only
  # the whole bytes it keeps; near the end of input the checked reader is used.
  template refill() =
    if pos + 8 <= srcLen:
      bb = bb or (read64(srcp, pos) shl nb)
      pos += (63 - nb) shr 3
      nb = nb or 56
    else:
      sync()
      b.fillBitBuffer()
      load()

  template decode(h: Huffman): uint16 =
    var sym: uint16
    let fast = h.fast[bb and fastMask]
    if fast != 0:
      let codeLen = int(fast shr fastBits)
      bb = bb shr codeLen
      nb -= codeLen
      sym = fast and fastMask
    else:
      sync()
      sym = decodeSymbolSlow(b, h)
      load()
    sym

  template takeBits(n: int): int =
    let v = int(bb and ((1'u64 shl n) - 1))
    bb = bb shr n
    nb -= n
    v

  template putLiteral(v: uint8) =
    if lop >= maxSize: failOutputLimit(maxSize)
    if lop >= outLen:
      dst.setLen(min(max(lop * 2, 2), maxSize + 16))
      outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
      outLen = dst.len
    outp[lop] = v
    inc lop

  # Every consumption of bits is followed by a check for nb < 0, so a refill
  # never runs with a negative count. Negative means the input ended early.
  while true:
    if nb < 48:
      refill()

    var copyLength, distance: int
    let e = litTab[bb and fastMask]
    if e != 0 and ((e shr 10) and 3) == 1:
      let codeLen = int(e and 31)
      bb = bb shr codeLen
      nb -= codeLen
      if nb < 0: failEndOfBuffer()
      putLiteral(uint8(e shr 16))
      continue
    elif e != 0 and ((e shr 10) and 3) == 3:
      let codeLen = int(e and 31)
      bb = bb shr codeLen
      nb -= codeLen
      if nb < 0: failEndOfBuffer()
      break
    elif e != 0:
      let
        codeLen = int(e and 31)
        extra = int((e shr 5) and 31)
        saved = bb shr codeLen
      bb = bb shr (codeLen + extra)
      nb -= codeLen + extra
      if nb < 0: failEndOfBuffer()
      copyLength = int(e shr 16) + int(saved and ((1'u64 shl extra) - 1))
    else:
      let symbol = decode(literalsHuffman)
      if nb < 0: failEndOfBuffer()
      if symbol <= 255:
        putLiteral(uint8(symbol))
        continue
      if symbol == 256:
        break
      let lengthIdx = int(symbol) - 257
      if lengthIdx >= baseLengths.len:
        failUncompress()
      if nb < 33:
        refill()
      copyLength = int(baseLengths[lengthIdx]) +
        takeBits(int(baseLengthsExtraBits[lengthIdx]))
      if nb < 0: failEndOfBuffer()

    if nb < 28:
      refill()
    let de = distTab[bb and fastMask]
    if de != 0:
      let
        codeLen = int(de and 31)
        extra = int((de shr 5) and 31)
        saved = bb shr codeLen
      bb = bb shr (codeLen + extra)
      nb -= codeLen + extra
      distance = int(de shr 16) + int(saved and ((1'u64 shl extra) - 1))
    else:
      let distanceIdx = decode(distancesHuffman)
      if nb < 0: failEndOfBuffer()
      if distanceIdx >= baseDistances.len.uint16:
        failUncompress()
      distance = int(baseDistances[distanceIdx]) +
        takeBits(int(baseDistanceExtraBits[distanceIdx]))
    if nb < 0: failEndOfBuffer()
    if distance > lop:
      failUncompress()

    if lop + copyLength > maxSize: failOutputLimit(maxSize)
    # Min match is 3 so leave room to overwrite by 13
    if lop + copyLength + 13 > outLen:
      dst.setLen(min((lop + copyLength) * 2 + 10, maxSize + 16)) # At least 16
      outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
      outLen = dst.len

    if copyLength <= 16 and distance >= 8:
      copy64(outp, outp, lop, lop - distance)
      copy64(outp, outp, lop + 8, lop - distance + 8)
    # Short runs stay on the generic path: the splat measured about 4% slower on geo.protodata.
    elif distance == 1 and copyLength > 16:
      # The last write overshoots at most 7 bytes, inside the 13-byte slack.
      let pat = uint64(outp[lop - 1]) * 0x0101010101010101'u64
      var i = 0
      while i < copyLength:
        write64(outp, lop + i, pat)
        i += 8
    else:
      var
        copyFrom = lop - distance
        copyTo = lop
        remaining = copyLength
      while copyTo - copyFrom < 8:
        copy64(outp, outp, copyTo, copyFrom)
        remaining -= copyTo - copyFrom
        copyTo += copyTo - copyFrom
      while remaining > 0:
        copy64(outp, outp, copyTo, copyFrom)
        copyFrom += 8
        copyTo += 8
        remaining -= 8
    lop += copyLength

  sync()
  op = lop


proc inflateNoCompression(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  maxSize: int
) =
  b.skipRemainingBitsInCurrentByte()
  let
    len = b.readBits(16).int
    nlen = b.readBits(16).int
  if len + nlen != 65535:
    failUncompress()
  if len > 0:
    if op + len > maxSize: failOutputLimit(maxSize)
    dst.setLen(op + len) # Make room for the bytes to be copied to
    b.readBytes(dst[op].addr, len)
  op += len

proc inflate*(
  dst: var string,
  src: ptr UncheckedArray[uint8],
  len, pos: int,
  maxSize = DefaultMaxDecompressedSize
) {.raises: [QippyError].} =
  if maxSize < 0:
    raise newException(QippyError, "Invalid size limit " & $maxSize)

  var
    b = BitStreamReader(src: src, len: len, pos: pos)
    op: int
    finalBlock: bool
  # Reserve output up front: deflate rarely expands input by more than a few
  # times, and doubling a zeroed buffer was most of the decode time. The
  # reserve is not zeroed, so pages the decoder never writes stay out of
  # resident memory. The decoder only reads bytes it has already written, so
  # the uninitialized tail never reaches the output. dst.setLen(op) at the end
  # sets the real size.
  dst = newStringUninit(min(max(len * 4, 64), min(maxSize, 256 shl 20) + 16))
  while not finalBlock:
    let
      bfinal = b.readBits(1)
      btype = b.readBits(2)

    if bfinal != 0.uint16:
      finalBlock = true

    case btype:
    of 0: # No compression
      inflateNoCompression(dst, b, op, maxSize)
    of 1: # Compressed with fixed Huffman codes
      inflateBlock(dst, b, op, true, maxSize)
    of 2: # Compressed with dynamic Huffman codes
      inflateBlock(dst, b, op, false, maxSize)
    else:
      raise newException(QippyError, "Invalid block header")

  dst.setLen(op)

when defined(release):
  {.pop.}
