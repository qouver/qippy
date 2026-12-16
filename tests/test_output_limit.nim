## Decompression honours maxSize in every format: a stream that expands past
## the limit raises QippyError before the output buffer grows past it, and the
## same stream decodes when the limit allows it.

import qippy

let zeros = newString(4_000_000)

for format in [dfGzip, dfZlib, dfDeflate]:
  let compressed = compress(zeros, dataFormat = format)

  var refused = false
  try:
    discard uncompress(compressed, dataFormat = format, maxSize = 1_000_000)
  except QippyError:
    refused = true
  doAssert refused, "limit not enforced for " & $format

  let full = uncompress(compressed, dataFormat = format, maxSize = 4_000_000)
  doAssert full.len == zeros.len, "round trip failed for " & $format
  echo "  ", $format, ": refused at 1 MB, decoded at 4 MB"

echo "test_output_limit: OK"
