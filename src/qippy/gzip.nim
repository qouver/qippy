## Internal module of qippy. Not part of the supported API.
import common, crc, inflate, internal

proc uncompressGzip*(
  dst: var string,
  src: ptr UncheckedArray[uint8],
  len: int,
  trustSize = false,
  maxSize = DefaultMaxDecompressedSize
) {.raises: [QippyError].} =
  # Assumes the gzip src data only contains one file.
  if len < 18:
    failUncompress()

  let
    id1 = src[0].uint8
    id2 = src[1].uint8
    cm = src[2].uint8
    flg = src[3].uint8
    # mtime = src[4 .. 7]
    # xfl = src[8]
    # os = src[9]

  if id1 != 31 or id2 != 139:
    raise newException(QippyError, "Failed gzip identification values check")

  if cm != 8: # DEFLATE
    raise newException(QippyError, "Unsupported compression method")

  if (flg and 0b11100000) > 0.uint8:
    raise newException(QippyError, "Reserved flag bits set")

  let
    # ftext = (flg and (1.uint8 shl 0)) != 0
    fhcrc = (flg and (1.uint8 shl 1)) != 0.uint8
    fextra = (flg and (1.uint8 shl 2)) != 0.uint8
    fname = (flg and (1.uint8 shl 3)) != 0.uint8
    fcomment = (flg and (1.uint8 shl 4)) != 0.uint8

  var pos = 10

  if fextra:
    raise newException(QippyError, "Currently unsupported flags are set")

  proc nextZeroByte(src: ptr UncheckedArray[uint8], len, start: int): int =
    for i in start ..< len:
      if src[i] == 0:
        return i
    failUncompress()

  if fname:
    pos = nextZeroByte(src, len, pos) + 1

  if fcomment:
    pos = nextZeroByte(src, len, pos) + 1

  if fhcrc:
    if pos + 2 >= len:
      failUncompress()
    # RFC 1952: two least significant bytes of the CRC32 of all header bytes
    # before the CRC16 field, stored little-endian.
    let
      stored = uint16(src[pos]) or (uint16(src[pos + 1]) shl 8)
      computed = uint16(crc32(src, pos) and 0xffff'u32)
    if stored != computed:
      raise newException(QippyError, "Header CRC16 verification failed")
    pos += 2

  if pos + 8 >= len:
    failUncompress()

  let
    checksum = read32(src, len - 8)
    isize = read32(src, len - 4)

  when sizeof(int) == 4:
    if isize > int.high.uint32:
      raise newException(QippyError, "Uncompressed size exceeds max string len")

  if isize.int > maxSize:
    raise newException(QippyError, "Decompressed data exceeds the size limit")

  if trustSize:
    when sizeof(int) == 4:
      dst.setLen(isize)
    else:
      dst.setLen(isize + 16) # Leave some room to write past the end

  inflate(dst, src, len, pos, maxSize)

  if checksum != crc32(dst):
    raise newException(QippyError, "Checksum verification failed")

  when sizeof(int) == 4:
    if isize != dst.len.uint32:
      raise newException(QippyError, "Size verification failed")
  else:
    if isize != (dst.len mod (1 shl 32)).uint32:
      raise newException(QippyError, "Size verification failed")
