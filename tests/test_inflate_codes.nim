## Every length symbol 257..285 and every distance code 0..29 of the fixed
## Huffman tables, each at its smallest and largest extra-bit value, must copy
## what RFC 1951 says. The decoder's combined tables carry these base values and
## extra-bit counts, so a wrong entry shows up here. The stream is built by the
## test itself, independently of the decoder.

import qippy

const
  lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
  lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
    16385, 24577]
  distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

type
  BitWriter = object
    bytes: string
    bitPos: int

proc putBits(w: var BitWriter, value, count: int) =
  # Extra bits and header fields go least significant bit first.
  for i in 0 ..< count:
    if w.bitPos == 0:
      w.bytes.add '\0'
    if ((value shr i) and 1) == 1:
      w.bytes[^1] = char(ord(w.bytes[^1]) or (1 shl w.bitPos))
    w.bitPos = (w.bitPos + 1) and 7

proc putCode(w: var BitWriter, code, count: int) =
  # Huffman codes go most significant bit first.
  for i in countdown(count - 1, 0):
    w.putBits((code shr i) and 1, 1)

proc putFixedSymbol(w: var BitWriter, sym: int) =
  # RFC 1951 3.2.6: fixed literal/length code lengths and codes.
  if sym < 144: w.putCode(0x30 + sym, 8)
  elif sym < 256: w.putCode(0x190 + sym - 144, 9)
  elif sym < 280: w.putCode(sym - 256, 7)
  else: w.putCode(0xC0 + sym - 280, 8)

proc main() =
  var w = BitWriter()
  var expect = ""
  # Header of one final block with fixed Huffman codes.
  w.putBits(1, 1)
  w.putBits(1, 2)

  # Literal history, so that distances up to 32768 are valid.
  var seed = 12345'u32
  template nextByte(): char =
    seed = seed * 1103515245'u32 + 12345'u32
    char((seed shr 16) and 0xff)

  for _ in 0 ..< 40000:
    let c = nextByte()
    w.putFixedSymbol(ord(c))
    expect.add c

  for lc in 0 ..< lengthBase.len:
    for dc in 0 ..< distBase.len:
      for maxExtra in [false, true]:
        let
          extraLen = if maxExtra: (1 shl lengthExtra[lc]) - 1 else: 0
          extraDist = if maxExtra: (1 shl distExtra[dc]) - 1 else: 0
          length = lengthBase[lc] + extraLen
          distance = distBase[dc] + extraDist
        w.putFixedSymbol(257 + lc)
        w.putBits(extraLen, lengthExtra[lc])
        w.putCode(dc, 5)
        w.putBits(extraDist, distExtra[dc])
        for _ in 0 ..< length:
          expect.add expect[expect.len - distance]
        # A literal between matches keeps the literal and match paths interleaved.
        let c = nextByte()
        w.putFixedSymbol(ord(c))
        expect.add c

  w.putFixedSymbol(256)

  let got = uncompress(w.bytes, dfDeflate)
  doAssert got.len == expect.len, "length " & $got.len & " want " & $expect.len
  doAssert got == expect, "decoded bytes differ from the RFC 1951 expansion"
  echo "test_inflate_codes: OK (", got.len, " bytes)"

main()
