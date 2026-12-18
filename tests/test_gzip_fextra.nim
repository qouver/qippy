## A gzip stream whose header sets the FEXTRA flag must fail with QippyError.
## qippy does not parse extra fields, so accepting the flag could read the body
## from the wrong offset (CVE-2022-37434 class, CVE-2026-24793 duplicate).

import qippy

proc gzipFextraHeader(): string =
  # ID1, ID2, CM=8 (deflate), FLG=FEXTRA (bit 2).
  result = "\x1f\x8b\x08\x04"
  result.add newString(16) # body length is irrelevant; the header must refuse

for format in [dfGzip, dfDetect]:
  var refused = false
  try:
    discard uncompress(gzipFextraHeader(), dataFormat = format)
  except QippyError as e:
    refused = true
    doAssert e.msg == "Currently unsupported flags are set", e.msg
  doAssert refused, "gzip header with FEXTRA was accepted for " & $format
  echo "  ", $format, ": FEXTRA refused"

echo "test_gzip_fextra: OK"
