## Distance-1 back-references are stored as 8-byte words of the splatted byte.
## Runs cover lengths around the word size and the 258-byte match maximum,
## compressed by qippy and decompressed back to the original bytes.

import std/strutils
import qippy

for byte in [0x00'u8, 0xA5'u8, 0xFF'u8]:
  for len in 1 .. 300:
    let original = repeat(char(byte), len)
    let compressed = compress(original, dataFormat = dfZlib)
    doAssert uncompress(compressed, dataFormat = dfZlib) == original,
      "distance-1 run failed: byte " & $byte & " length " & $len

echo "test_distance_one: OK"
