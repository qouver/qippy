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

proc initHuffman(
  codeLengths: openArray[uint8],
  tab: ptr array[1 shl fastBits, uint32] = nil,
  total: ptr array[1 shl fastBits, uint8] = nil,
  isDistance: static bool = false
): Huffman =
  ## See https://raw.githubusercontent.com/madler/zlib/master/doc/algorithm.txt
  ##
  ## When tab and total are not nil, build the combined lookup tables indexed
  ## by the next fastBits input bits. One lookup decodes a literal, end of
  ## block or length; a second decodes a distance. Literal/length entry: bits
  ## 0..4 total bits, 5..8 code length bits, 9..12 extra bits count, 16..24
  ## literal or base, 30 end of block, 31 length. Distance entry: bits 0..4
  ## total bits, 5..8 code length bits, 9..12 extra bits count, 16..30 base.
  ## total mirrors the total bit count as bytes for the fast loop. A zero entry
  ## means the code is longer than fastBits: take the slow path.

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
        if tab == nil:
          while k < (1 shl fastBits):
            result.fast[k] = fast
            k += (1.uint16 shl len)
        else:
          var
            entry: uint32
            bits: uint8
          when isDistance:
            if i < baseDistances.len:
              let
                extra = uint32(baseDistanceExtraBits[i])
                totalBits = uint32(len) + extra
              entry = (uint32(baseDistances[i]) shl 16) or
                (extra shl 9) or (uint32(len) shl 5) or totalBits
              bits = uint8(totalBits)
          else:
            if i < 256:
              entry = (uint32(i) shl 16) or (uint32(len) shl 5) or uint32(len)
              bits = len
            elif i == 256:
              entry = (1'u32 shl 30) or (uint32(len) shl 5) or uint32(len)
              bits = len
            elif i - 257 < baseLengths.len:
              let
                lengthIdx = i - 257
                extra = uint32(baseLengthsExtraBits[lengthIdx])
                totalBits = uint32(len) + extra
              entry = (1'u32 shl 31) or
                (uint32(baseLengths[lengthIdx]) shl 16) or
                (extra shl 9) or (uint32(len) shl 5) or totalBits
              bits = uint8(totalBits)
          while k < (1 shl fastBits):
            result.fast[k] = fast
            tab[k] = entry
            total[k] = bits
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

proc growUninit(dst: var string, newLen, usedLen: int) =
  ## Grows the output buffer without zeroing the new tail. The caller wrote
  ## only the first usedLen bytes, and the decoder reads only written bytes.
  let old = move dst
  dst = newStringUninit(newLen)
  if usedLen > 0:
    copyMem(addr dst[0], addr old[0], usedLen)

type BlockTables = object
  ## Per-block decode tables. They live in the caller's frame so the symbol
  ## loop holds no large stack arrays: gcc's AddressSanitizer re-unpoisons
  ## every large in-scope local at each goto label, and the generated C has a
  ## label per branch of the loop.
  literalsHuffman, distancesHuffman: Huffman
  litTab, distTab: array[1 shl fastBits, uint32]
  # Total bit counts as bytes. The fast loop loads these beside the entries so
  # the bit buffer shift does not wait for a field extraction.
  litTotal, distTotal: array[1 shl fastBits, uint8]

proc decodeSymbols(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  maxSize: int,
  t: var BlockTables
) {.noinline, raises: [QippyError], gcsafe.}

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
  template litTotal: untyped = t.litTotal
  template distTotal: untyped = t.distTotal
  if fixedCodes:
    literalsHuffman =
      initHuffman(fixedLitLenCodeLengths, addr litTab, addr litTotal)
    distancesHuffman =
      initHuffman(fixedDistanceCodeLengths, addr distTab, addr distTotal, true)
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

    literalsHuffman =
      initHuffman(unpacked.toOpenArray(0, hlit - 1), addr litTab, addr litTotal)
    distancesHuffman = initHuffman(
      unpacked.toOpenArray(hlit, hlit + hdist - 1),
      addr distTab,
      addr distTotal,
      true
    )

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
  template litTotal: untyped = t.litTotal
  template distTotal: untyped = t.distTotal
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
      growUninit(dst, min(max(lop * 2, 2), maxSize + 16), lop)
      outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
      outLen = dst.len
    outp[lop] = v
    inc lop

  # Fast loop: one guard per iteration proves enough input and output space.
  # The guard keeps pos + 8 <= srcLen for read64 and keeps lop below outLen and
  # maxSize with room for the largest match plus the 13-byte copy slack. Each
  # symbol consumes at most 48 bits, so nb stays >= 0 and no end-of-buffer
  # check is needed.
  let fastLopLimit = min(outLen - maxMatchLen - 13, maxSize - maxMatchLen)
  # A negative count means an earlier read passed the input end. Leave that to
  # the checked tail below.
  if nb >= 0:
    while pos + 8 <= srcLen and lop <= fastLopLimit:
      # Load the literal/length entry before the refill so the table load
      # does not wait for the refill shift and OR. fastMask is 511 and
      # litTab, litTotal have 512 entries.
      let eIdx = bb and fastMask
      var
        eTotal = int(litTotal[eIdx])
        e = litTab[eIdx]
      if nb < 48:
        let oldNb = nb
        # The guard gives pos + 8 <= srcLen, so read64 stays in srcp.
        # pos >= 0 because b.pos starts at a valid offset and only grows.
        bb = bb or (read64(srcp, pos) shl nb)
        pos += (63 - nb) shr 3
        nb = nb or 56
        # Refill writes bits from position oldNb up. When oldNb < 9 it
        # changes the low fastBits bits, so reload the entry.
        if oldNb < 9:
          # fastMask is 511 and litTab, litTotal have 512 entries.
          let eIdx = bb and fastMask
          eTotal = int(litTotal[eIdx])
          e = litTab[eIdx]
      # nb >= 48 here. A slow length code plus extra bits uses at most 20
      # bits, and a slow distance code plus extra bits uses at most 28 bits.
      # 20 + 28 = 48, so nb stays >= 0 and no end-of-buffer check is needed.

      var copyLength, distance: int
      if cast[int32](e) < 0:
        # Length entry. total is code length plus extra bits.
        let
          total = eTotal
          codeLen = int((e shr 5) and 15)
          extra = int((e shr 9) and 15)
          saved = bb shr codeLen
        bb = bb shr total
        nb -= total
        copyLength = int((e shr 16) and 0x1ff) +
          int(saved and ((1'u64 shl extra) - 1))
      elif e == 0:
        # Slow path: code longer than fastBits or invalid length symbol.
        let symbol = decode(literalsHuffman)
        if symbol <= 255:
          # The guard gives lop + maxMatchLen + 13 <= outLen, so outp[lop]
          # is in bounds.
          outp[lop] = uint8(symbol)
          inc lop
          continue
        if symbol == 256:
          sync()
          op = lop
          return
        let lengthIdx = int(symbol) - 257
        if lengthIdx >= baseLengths.len:
          failUncompress()
        # lengthIdx is 0..28. baseLengths and baseLengthsExtraBits have 29
        # entries.
        copyLength = int(baseLengths[lengthIdx]) +
          takeBits(int(baseLengthsExtraBits[lengthIdx]))
      elif (e and 0x40000000'u32) != 0:
        let total = eTotal
        bb = bb shr total
        nb -= total
        sync()
        op = lop
        return
      else:
        let total = eTotal
        bb = bb shr total
        nb -= total
        # The guard gives lop + maxMatchLen + 13 <= outLen, so outp[lop] is
        # in bounds.
        outp[lop] = uint8((e shr 16) and 0xff)
        inc lop
        continue

      # fastMask is 511 and distTab, distTotal have 512 entries.
      let
        dIdx = bb and fastMask
        dTotal = int(distTotal[dIdx])
        de = distTab[dIdx]
      if de != 0:
        let
          total = dTotal
          codeLen = int((de shr 5) and 15)
          extra = int((de shr 9) and 15)
          saved = bb shr codeLen
        bb = bb shr total
        nb -= total
        distance = int((de shr 16) and 0x7fff) +
          int(saved and ((1'u64 shl extra) - 1))
      else:
        # Slow path: code longer than fastBits or invalid distance symbol.
        let distanceIdx = decode(distancesHuffman)
        if distanceIdx >= baseDistances.len.uint16:
          failUncompress()
        # distanceIdx is 0..29. baseDistances and baseDistanceExtraBits
        # have 30 entries.
        distance = int(baseDistances[distanceIdx]) +
          takeBits(int(baseDistanceExtraBits[distanceIdx]))
      if distance > lop:
        failUncompress()

      # The guard gives lop + copyLength + 13 <= outLen and lop + copyLength
      # <= maxSize because copyLength <= maxMatchLen. distance <= lop is
      # checked above, and baseDistances gives distance >= 1.
      if copyLength <= 16 and distance >= 8:
        copy64(outp, outp, lop, lop - distance)
        copy64(outp, outp, lop + 8, lop - distance + 8)
      elif distance == 1 and copyLength > 16:
        # distance == 1 and distance <= lop give lop >= 1. The last write
        # overshoots at most 7 bytes, inside the 13-byte slack.
        let pat = uint64(outp[lop - 1]) * 0x0101010101010101'u64
        var i = 0
        while i < copyLength:
          write64(outp, lop + i, pat)
          i += 8
      else:
        # The generic copy stays inside lop + copyLength + 13 <= outLen.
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

  # Every consumption of bits is followed by a check for nb < 0, so a refill
  # never runs with a negative count. Negative means the input ended early.
  while true:
    if nb < 48:
      refill()

    var copyLength, distance: int
    let e = litTab[bb and fastMask]
    if e != 0 and (e and 0xc0000000'u32) == 0:
      let total = int(e and 31)
      bb = bb shr total
      nb -= total
      if nb < 0: failEndOfBuffer()
      putLiteral(uint8((e shr 16) and 0xff))
      continue
    elif e != 0 and (e and 0xc0000000'u32) == 0x40000000'u32:
      let total = int(e and 31)
      bb = bb shr total
      nb -= total
      if nb < 0: failEndOfBuffer()
      break
    elif e != 0:
      let
        total = int(e and 31)
        codeLen = int((e shr 5) and 15)
        extra = int((e shr 9) and 15)
        saved = bb shr codeLen
      bb = bb shr total
      nb -= total
      if nb < 0: failEndOfBuffer()
      copyLength = int((e shr 16) and 0x1ff) +
        int(saved and ((1'u64 shl extra) - 1))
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
        total = int(de and 31)
        codeLen = int((de shr 5) and 15)
        extra = int((de shr 9) and 15)
        saved = bb shr codeLen
      bb = bb shr total
      nb -= total
      distance = int((de shr 16) and 0x7fff) +
        int(saved and ((1'u64 shl extra) - 1))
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
      growUninit(dst, min((lop + copyLength) * 2 + 10, maxSize + 16), lop) # At least 16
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
    elif distance >= 2 and distance <= 7:
      # The last write overshoots at most 7 bytes, inside the 13-byte slack.
      var pat: uint64
      if distance == 2:
        pat = uint64(read16(outp, lop - 2)) * 0x0001000100010001'u64
      elif distance == 4:
        let p = uint64(read32(outp, lop - 4))
        pat = p or (p shl 32)
      else:
        var base: uint64
        for j in 0 ..< distance:
          base = base or (uint64(outp[lop - distance + j]) shl (j * 8))
        pat = base
        var filled = distance
        while filled < 8:
          pat = pat or (base shl (filled * 8))
          filled += distance
      let step = (8 div distance) * distance
      var i = 0
      while i < copyLength:
        write64(outp, lop + i, pat)
        i += step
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
