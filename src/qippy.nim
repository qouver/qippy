import qippy/adler32, qippy/common, qippy/crc, qippy/deflate,
    qippy/gzip, qippy/inflate, qippy/internal

when (NimMajor, NimMinor, NimPatch) >= (1, 6, 0):
  import std/sysrand
else:
  import std/random, std/times

export common

proc compressRaw(
  src: pointer,
  len: int,
  level = DefaultCompression,
  dataFormat = dfGzip
): string {.raises: [QippyError].} =
  ## Compresses src and returns the compressed data.
  let src = cast[ptr UncheckedArray[uint8]](src)

  case dataFormat:
  of dfGzip:
    result.setLen(10)
    result[0] = 31.char
    result[1] = 139.char
    result[2] = 8.char
    result[3] = (1.uint8 shl 3).char # Set the fname flag

    block: # https://github.com/guzba/zippy/issues/61
      let htbLen =
        when (NimMajor, NimMinor, NimPatch) >= (1, 6, 0):
          var urand: array[1, uint8]
          if not urandom(urand):
            raise newException(QippyError, "Failed to generate random number")
          (urand[0] mod 26).int
        else:
          let now = getTime()
          var rand = initRand(now.toUnix * 1_000_000_000 + now.nanosecond)
          (rand.next() mod 26).int # mod the uint first to ensure a positive int
      # Add up to 26 characters as the gzip header file name
      for i in 0 ..< htbLen:
        result.add (97 + i).char
      result.add '\0'

    deflate(result, src, len, level)

    let
      checksum = crc32(src, len)
      isize = len

    result.add(((checksum shr 0) and 255).char)
    result.add(((checksum shr 8) and 255).char)
    result.add(((checksum shr 16) and 255).char)
    result.add(((checksum shr 24) and 255).char)

    result.add(((isize shr 0) and 255).char)
    result.add(((isize shr 8) and 255).char)
    result.add(((isize shr 16) and 255).char)
    result.add(((isize shr 24) and 255).char)

  of dfZlib:
    const
      cm = 8.uint8
      cinfo = 7.uint8
      cmf = (cinfo shl 4) or cm
      fcheck = (31.uint32 - (cmf.uint32 * 256) mod 31).uint8

    result.setLen(2)
    result[0] = cmf.char
    result[1] = fcheck.char

    deflate(result, src, len, level)

    let checksum = adler32(src, len)

    result.add(((checksum shr 24) and 255).char)
    result.add(((checksum shr 16) and 255).char)
    result.add(((checksum shr 8) and 255).char)
    result.add(((checksum shr 0) and 255).char)

  of dfDeflate:
    deflate(result, src, len, level)

  else:
    raise newException(QippyError, "Invalid data format " & $dfDetect)

proc compress*(
  src: string,
  level = DefaultCompression,
  dataFormat = dfGzip
): string {.raises: [QippyError].} =
  ## Compresses `src` and returns it as gzip, zlib or raw deflate (`dataFormat`).
  ## `level` is `DefaultCompression`, or 0 (`NoCompression`) through 9 (`BestCompression`).
  compressRaw(src.cstring, src.len, level, dataFormat)

proc compress*(
  src: seq[uint8],
  level = DefaultCompression,
  dataFormat = dfGzip
): seq[uint8] {.raises: [QippyError].} =
  ## Same as the string overload, for byte sequences.
  cast[seq[uint8]](compressRaw(cast[string](src).cstring, src.len, level, dataFormat))

proc uncompressRaw(
  src: pointer,
  len: int,
  dataFormat: CompressedDataFormat,
  maxSize: int
): string {.raises: [QippyError].} =
  ## Uncompresses src and returns the uncompressed data.
  let src = cast[ptr UncheckedArray[uint8]](src)

  case dataFormat:
  of dfDetect:
    if (
      len > 18 and
      src[0].uint8 == 31 and src[1].uint8 == 139 and src[2].uint8 == 8 and
      (src[3].uint8 and 0b11100000) == 0
    ):
      return uncompressRaw(src, len, dfGzip, maxSize)

    if (
      len > 6 and
      (src[0].uint8 and 0b00001111) == 8 and
      (src[0].uint8 shr 4) <= 7 and
      ((src[0].uint16 * 256) + src[1].uint8) mod 31 == 0
    ):
      return uncompressRaw(src, len, dfZlib, maxSize)

    raise newException(QippyError, "Unable to detect compressed data format")

  of dfGzip:
    uncompressGzip(result, src, len, maxSize = maxSize)

  of dfZlib:
    if len < 6:
      failUncompress()

    let
      cmf = src[0].uint8
      flg = src[1].uint8
      cm = cmf and 0b00001111
      cinfo = cmf shr 4

    if cm != 8: # DEFLATE
      raise newException(QippyError, "Unsupported compression method")

    if cinfo > 7.uint8:
      raise newException(QippyError, "Invalid compression info")

    if ((cmf.uint16 * 256) + flg.uint16) mod 31 != 0:
      raise newException(QippyError, "Invalid header")

    if (flg and 0b00100000) != 0: # FDICT
      raise newException(QippyError, "Preset dictionary is not yet supported")

    inflate(result, src, len, 2, maxSize)

    let checksum = (
      src[len - 4].uint32 shl 24 or
      src[len - 3].uint32 shl 16 or
      src[len - 2].uint32 shl 8 or
      src[len - 1].uint32
    )

    if checksum != adler32(result):
      raise newException(QippyError, "Checksum verification failed")

  of dfDeflate:
    inflate(result, src, len, 0, maxSize)

proc uncompress*(
  src: string,
  dataFormat = dfDetect,
  maxSize = DefaultMaxDecompressedSize
): string {.raises: [QippyError].} =
  ## Decompresses `src`. `dataFormat` defaults to detecting gzip or zlib.
  ## Raises `QippyError` on malformed input, or when the output would exceed
  ## `maxSize` bytes (default `DefaultMaxDecompressedSize`, 1 GiB).
  uncompressRaw(src.cstring, src.len, dataFormat, maxSize)

proc uncompress*(
  src: seq[uint8],
  dataFormat = dfDetect,
  maxSize = DefaultMaxDecompressedSize
): seq[uint8] {.raises: [QippyError].} =
  ## Same as the string overload, for byte sequences.
  cast[seq[uint8]](uncompressRaw(cast[string](src).cstring, src.len, dataFormat, maxSize))
