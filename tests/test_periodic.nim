## Back-references at distances 2 to 7 copy a repeated periodic pattern.

import qippy

for period in 2 .. 7:
  var pattern = newStringOfCap(period)
  for i in 0 ..< period:
    pattern.add char(ord('a') + i * 3)
  for len in 1 .. 260:
    var original = newStringOfCap(len)
    for i in 0 ..< len:
      original.add pattern[i mod period]
    let compressed = compress(original, dataFormat = dfZlib)
    doAssert uncompress(compressed, dataFormat = dfZlib) == original,
      "periodic copy failed: period " & $period & " length " & $len

echo "test_periodic: OK"
