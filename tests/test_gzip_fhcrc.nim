## Gzip FHCRC (RFC 1952 section 2.3.1): the two bytes before the deflate body
## are the low 16 bits of the CRC32 of every header byte before them, stored
## little-endian. qippy must validate the field and reject a mismatch.
##
## Streams are built here from a raw deflate body produced by qippy `compress`
## with `dfDeflate`. The gzip header and trailer are assembled in this test so
## the FHCRC field can be set, corrupted, or left incomplete. The local crc32
## follows RFC 1952 rather than importing qippy's implementation.

import qippy

proc crc32(data: string): uint32 =
  var crc = 0xffffffff'u32
  for c in data:
    crc = crc xor uint32(uint8(c))
    for _ in 0 ..< 8:
      if (crc and 1'u32) != 0:
        crc = (crc shr 1) xor 0xedb88320'u32
      else:
        crc = crc shr 1
  result = not crc

proc le16(v: uint16): string =
  result.add char(v and 0xff'u16)
  result.add char(v shr 8)

proc le32(v: uint32): string =
  for i in 0 ..< 4:
    result.add char((v shr (i * 8)) and 0xff'u32)

proc gzipFhcrcStream(payload: string): string =
  # ID1, ID2, CM=8 (deflate), FLG=FHCRC (bit 1), MTIME=0, XFL=0, OS=0.
  var header = "\x1f\x8b\x08\x02" & newString(6)
  header.add le16(uint16(crc32(header) and 0xffff'u32))
  result = header
  result.add compress(payload, dataFormat = dfDeflate)
  result.add le32(crc32(payload))
  result.add le32(uint32(payload.len))

const payload = "FHCRC header validation test payload.\n"

block validFhcrc:
  let stream = gzipFhcrcStream(payload)
  doAssert uncompress(stream, dfGzip) == payload
  doAssert uncompress(stream) == payload # dfDetect
  echo "  valid FHCRC decodes: OK"

block corruptedFhcrc:
  var stream = gzipFhcrcStream(payload)
  let crcPos = 10 # fixed 10-byte header, CRC16 starts at offset 10
  stream[crcPos] = char(uint8(stream[crcPos]) xor 1'u8)
  var refused = false
  try:
    discard uncompress(stream, dfGzip)
  except QippyError as e:
    refused = true
    doAssert e.msg == "Header CRC16 verification failed", e.msg
  doAssert refused, "gzip stream with corrupted FHCRC was accepted"
  echo "  corrupted FHCRC raises QippyError: OK"

block truncatedFhcrc:
  # FLG=FHCRC|FNAME (bit 1 | bit 3). FNAME ends at byte 18, so the two CRC16
  # bytes are missing. The length is 18 to pass the initial minimum-length
  # check and reach the FHCRC branch.
  let stream = "\x1f\x8b\x08\x0a" & newString(6) & "abcdefg\0"
  doAssert stream.len == 18
  var refused = false
  try:
    discard uncompress(stream, dfGzip)
  except QippyError:
    refused = true
  doAssert refused, "gzip stream with truncated FHCRC header was accepted"
  echo "  truncated FHCRC header raises QippyError: OK"

echo "test_gzip_fhcrc: OK"
