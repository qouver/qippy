## Regression test for I-12: a negative maxSize must raise QippyError before
## inflate sizes and points the output buffer.

import qippy

let
  deflated = compress("hello world", dataFormat = dfDeflate)
  zlibbed = compress("hello world", dataFormat = dfZlib)
  emptyDeflated = compress("", dataFormat = dfDeflate)
  emptyZlibbed = compress("", dataFormat = dfZlib)

template expectQippyError(name: string, body: untyped) =
  var raised = false
  try:
    body
  except QippyError:
    raised = true
  doAssert raised, name & ": expected QippyError"

for maxSize in [-1, -16, low(int)]:
  for (label, payload) in [("nonempty", deflated), ("empty", emptyDeflated)]:
    expectQippyError("deflate " & label & " negative maxSize " & $maxSize):
      discard uncompress(payload, dataFormat = dfDeflate, maxSize = maxSize)
  for (label, payload) in [("nonempty", zlibbed), ("empty", emptyZlibbed)]:
    expectQippyError("zlib " & label & " negative maxSize " & $maxSize):
      discard uncompress(payload, dataFormat = dfZlib, maxSize = maxSize)
    expectQippyError("detect " & label & " negative maxSize " & $maxSize):
      discard uncompress(payload, dataFormat = dfDetect, maxSize = maxSize)

# A zero limit is valid: an empty stream fits, a non-empty stream is rejected.
doAssert uncompress(emptyDeflated, dataFormat = dfDeflate, maxSize = 0) == ""
expectQippyError("zero maxSize with non-empty output"):
  discard uncompress(deflated, dataFormat = dfDeflate, maxSize = 0)

echo "test_inflate_guards: OK"
