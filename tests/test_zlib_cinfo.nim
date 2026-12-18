## A zlib header with CINFO greater than 7 is invalid (RFC 1950: window size is
## at most 32 KiB). Both the explicit zlib path and format detection must reject
## it with QippyError.

import qippy

proc zlibHeader(cinfo: uint8): string =
  let cmf = (cinfo shl 4) or 8'u8 # CM=8 (deflate)
  # Choose FCHECK so that the header checksum passes and only CINFO is invalid.
  let rem = (cmf.uint16 * 256'u16) mod 31'u16
  let flg = if rem == 0'u16: 0'u8 else: uint8(31'u16 - rem)
  result = newString(8)
  result[0] = char(cmf)
  result[1] = char(flg)

for cinfo in 8'u8 .. 15'u8:
  let data = zlibHeader(cinfo)
  var refused = false
  try:
    discard uncompress(data, dataFormat = dfZlib)
  except QippyError as e:
    refused = true
    doAssert e.msg == "Invalid compression info", "cinfo=" & $cinfo & ": " & e.msg
  doAssert refused, "zlib header accepted with CINFO=" & $cinfo

  var detectRefused = false
  try:
    discard uncompress(data, dataFormat = dfDetect)
  except QippyError:
    detectRefused = true
  doAssert detectRefused, "zlib header with CINFO=" & $cinfo & " was not rejected by detection"

echo "  CINFO 8..15 refused"
echo "test_zlib_cinfo: OK"
