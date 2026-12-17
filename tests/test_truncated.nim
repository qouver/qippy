## Every proper prefix of a valid stream must fail with QippyError, in each
## format. A prefix that decodes without error would mean the decoder read past
## the end of its input or accepted a truncated stream.

import qippy
import std/strutils

proc sample(): string =
  for i in 0 ..< 4000:
    result.add "the quick brown fox " & $(i * 7 mod 97) & " jumps\n"

let original = sample()

for format in [dfGzip, dfZlib, dfDeflate]:
  let full = compress(original, dataFormat = format)
  doAssert uncompress(full, dataFormat = format) == original
  var silent = 0
  for cut in 0 ..< full.len:
    var raised = false
    try:
      discard uncompress(full[0 ..< cut], dataFormat = format)
    except QippyError:
      raised = true
    if not raised:
      inc silent
      if silent <= 3:
        echo "  prefix of ", cut, " bytes decoded silently (", $format, ")"
  doAssert silent == 0, $silent & " truncated " & $format & " streams decoded without error"
  echo "  ", $format, ": all ", full.len, " prefixes rejected"

echo "test_truncated: OK"
