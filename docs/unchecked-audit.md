# Unchecked-access audit (T-304)

Repository: qippy. Branch: `release/0.2.2` worktree (HEAD `7023412`).
Date: 2026-12-19.
Scope: all files under `src/qippy/`, plus an appendix note for `src/qippy.nim`.
This document only records the audit. It changes no source file.

## 1. Method and status definitions

### 1.1 What was searched

- Every `{.push checks: off.}` / `{.pop.}` pragma region in `src/qippy/`.
- Every use of `ptr UncheckedArray`, `unsafeAddr`, `cast[ptr ...]`, `cast[pointer]`,
  `copyMem`, `zeroMem`, `read16`, `read32`, `read64`, `write64`, `copy64`,
  `.addr` on a string/seq/array element, SIMD loads (`mm_load*`, `vld1*`),
  `writeBuffer`, and every data-dependent array/seq/string index inside a
  `checks: off` region.
- Non-pointer casts such as `cast[array[N, uint8]](scalar)` and
  `cast[seq[uint8]](string)` are listed in section 4 and excluded from the
  bounds count.

### 1.2 Status definitions

- **PROVEN**: the code contains a guard, a fixed array bound, or a caller
  function that establishes the index and length are within the object.
  The establishing function or guard is named.
- **UNPROVEN**: the code has no check that proves the access is in bounds.
  The entry states what would prove it (a guard, a check, or a test).

### 1.3 Conventions and assumptions

- `{.push checks: off.}` is guarded by `when defined(release)` in every module.
  In debug builds Nim checks remain active in those functions. The audit
  describes the release-build behaviour, where the checks are off.
- Outside the seven `when defined(release): {.push checks: off.}` regions,
  Nim runtime checks (bounds, range, overflow) are active in normal and
  `-d:release` builds. Verified on Nim 2.4.4: `s[10]` raises `IndexDefect`,
  `int(0xffffffffffffffff'u64)` raises `RangeDefect`, and `int.high + 1`
  raises `OverflowDefect` in `-d:release`. Entries that rely on that behaviour
  say so explicitly.
- Helpers that take `(ptr, len)` (for example `read16`, `read32`, `read64`,
  `inflate`, `deflate`, `adler32`, `crc32`, `determineMatchLength`) are audited
  against the contract "the caller supplies a valid buffer of `len` bytes".
  The call sites are audited separately. If a call site violates the contract,
  the call site is marked UNPROVEN; the missing guard is fixed at that call
  site.
- A "location" is one audit entry. Adjacent lines that share one guard and one
  invariant are one entry; every line covered by the entry is quoted below.
- Total locations in `src/qippy/`: **130** — **123 PROVEN**, **7 UNPROVEN**.
- Appendix `src/qippy.nim` (outside `src/qippy/`): **3** locations, **3 PROVEN**.

### 1.4 `{.push checks: off.}` / `{.pop.}` regions

All seven regions are `when defined(release): {.push checks: off.}` ... `{.pop.}`.

| # | File | Push | Pop | Functions covered |
|---|---|---|---|---|
| 1 | `src/qippy/bitstreams.nim` | 17-18 | 114-115 | `fillBitBuffer`, `readBits`, `readBytes`, `skipRemainingBitsInCurrentByte`, `incPos`, `addBits`, `addBytes` |
| 2 | `src/qippy/crc.nim` | 26-27 | 79-80 | `crc32(pointer, len, uint32)`, `crc32(pointer, len)` |
| 3 | `src/qippy/deflate.nim` | 8-9 | 471-472 | `huffmanCodes`, `encodeAllLiterals`, `addNoCompressionBlock`, `deflate` |
| 4 | `src/qippy/inflate.nim` | 22-23 | 625-626 | `initHuffman`, `decodeSymbolSlow`, `decodeSymbol`, `inflateBlock`, `decodeSymbols`, `inflateNoCompression`, `inflate` |
| 5 | `src/qippy/internal.nim` | 201-202 | 342-343 | `read16`, `read32`, `read64`, `write64`, `copy64`, string `read16`/`read32`, `distanceCodeIndex`, `determineMatchLength`, `writeFile`, `cpuid` |
| 6 | `src/qippy/lz77.nim` | 8-9 | 133-134 | `encodeLz77` |
| 7 | `src/qippy/snappy.nim` | 10-11 | 166-167 | `encodeFragment`, `encodeSnappy` |

Other `{.push.}`/`{.pop.}` pragmas found:

- `adler32_simd.nim:19/38`, `40/44`, `124/156` and
  `crc32_simd.nim:13/26`, `28/32`, `34/38` are `{.push header: ...}` regions,
  not `checks: off` regions. They do not disable bounds checks.
- `deflate.nim:61-62` (`heap.pop()`) and `ziparchives.nim:524,539`
  (`keys.pop()`, `entries.pop(...)`) are method calls, not pragmas.

## 2. Audited locations (`src/qippy/`)

### 2.1 `src/qippy/bitstreams.nim`

#### BS-01 — `bitstreams.nim:31-32`
```nim
  if bytesAvailable < 8:
    copyMem(src.addr, b.src[b.len - bytesAvailable].addr, bytesAvailable)
```
- **What / index**: Copies `bytesAvailable` bytes from `b.src` at index
  `b.len - bytesAvailable` (equal to `b.pos`) into local `src`.
- **Invariant**: `bytesAvailable = b.len - b.pos`. `fillBitBuffer` advances
  `b.pos` by `min(bytesNeeded, bytesAvailable)`, so `0 <= b.pos <= b.len`.
  Every `inflate` caller starts with `0 <= pos <= len` (`qippy.nim:156,169`,
  `gzip.nim:83`, `ziparchives.nim:93`). When `bytesAvailable == 0` the copy
  length is 0 and no byte is read; the pointer formed is one-past-the-end.
  Recommendation: skip the `copyMem` when `bytesAdded == 0`.
- **Status**: PROVEN

#### BS-02 — `bitstreams.nim:33-34`
```nim
  else:
    copyMem(src.addr, b.src[pos].addr, 8)
```
- **What / index**: Reads 8 bytes from `b.src` at `pos = b.pos`.
- **Invariant**: This branch runs only when `bytesAvailable >= 8`, i.e.
  `b.len - b.pos >= 8`, so `pos + 8 <= b.len`. `b.pos >= 0`.
- **Status**: PROVEN

#### BS-03 — `bitstreams.nim:53-65`
```nim
proc readBytes*(b: var BitStreamReader, dst: pointer, len: int) {.raises: [QippyError].} =
  if b.bitsBuffered mod 8 != 0:
    raise newException(QippyError, "Must be at a byte boundary")

  let offset = b.bitsBuffered div 8
  if b.pos - offset + len > b.len:
    failEndOfBuffer()

  copyMem(dst, b.src[b.pos - offset].addr, len)

  b.pos = b.pos - offset + len
  b.bitsBuffered = 0
  b.bitBuffer = 0
```
- **What / index**: Copies `len` bytes from `b.src` at `b.pos - offset` into
  `dst`. `dst` is `dst[op].addr` from `inflateNoCompression` (`inflate.nim:582`).
- **Invariant**: Guard line 58 checks `b.pos - offset + len <= b.len`. Lower
  bound: bit accounting gives `bitsBuffered = 8 * (pos - initialPos) -
  consumedBits`; `offset = bitsBuffered div 8`; when `bitsBuffered >= 0`,
  `offset <= pos - initialPos`, so `pos - offset >= initialPos >= 0`; when
  `bitsBuffered < 0`, `offset <= 0`, so `pos - offset >= pos >= 0`. `len` is
  `0..65535` from `inflateNoCompression`; destination is valid because
  `inflateNoCompression` calls `dst.setLen(op + len)` before the call
  (`inflate.nim:580-582`).
- **Status**: PROVEN

#### BS-04 — `bitstreams.nim:85-92`
```nim
  if b.pos + 8 > dst.len:
    # Make sure we have room to write64
    dst.setLen(max(dst.len * 2, b.pos + 8))

  let
    dst = cast[ptr UncheckedArray[uint8]](dst[0].addr)
    value = value.uint64 and ((1.uint64 shl bitLen) - 1)
  write64(dst, b.pos, read32(dst, b.pos).uint64 or (value shl b.bitPos))
```
- **What / index**: `dst` cast from `dst[0].addr`; `read32(dst, b.pos)` reads
  4 bytes at `b.pos`; `write64(dst, b.pos, ...)` writes 8 bytes at `b.pos`.
- **Invariant**: After line 85-87, `dst.len >= b.pos + 8`; therefore
  `dst[0]` is valid (`dst.len >= 8`), and both 4-byte read and 8-byte write
  stay within `dst`. `b.pos >= 0` because `BitStreamWriter` starts at
  `dst.len` or 0 and `incPos` only adds non-negative values.
- **Status**: PROVEN

#### BS-05 — `bitstreams.nim:100-108`
```nim
  if b.bitPos != 0:
    raise newException(QippyError, "Must be at a byte boundary")

  if b.pos + len > dst.len:
    dst.setLen(b.pos + len)

  copyMem(dst[b.pos].addr, src[srcPos].addr, len)
  b.incPos(len * 8)
```
- **What / index**: Copies `len` bytes from `src[srcPos ..< srcPos + len]` to
  `dst[b.pos ..< b.pos + len]`.
- **Invariant**: Line 104 ensures `dst.len >= b.pos + len`. The only in-repo
  caller is `addNoCompressionBlock` (`deflate.nim:206-207`) inside
  `if uncompressedBlockLen > 0`, so `len > 0`, `dst[b.pos]` is valid, and
  `uncompressedBlockStart + len <= blockStart + blockLen <=` input length
  (`deflate.nim:188-199, 221-226, 235-239`). Note: `addBytes` is exported from
  an internal module; a defensive `if len == 0: return` or a documented
  `len > 0` precondition would make the empty-string case explicit.
- **Status**: PROVEN

### 2.2 `src/qippy/crc.nim`

#### CR-01 — `crc.nim:30-49`
```nim
proc crc32(src: pointer, len: int, crc32: uint32): uint32 =
  let src = cast[ptr UncheckedArray[uint8]](src)

  result = crc32

  var i: int
  for _ in 0 ..< len div 8:
    let
      one = read32(src, i) xor result
      two = read32(src, i + 4)
    result =
      crcTables[7][one and 255] xor
      crcTables[6][(one shr 8) and 255] xor
      crcTables[5][(one shr 16) and 255] xor
      crcTables[4][one shr 24] xor
      crcTables[3][two and 255] xor
      crcTables[2][(two shr 8) and 255] xor
      crcTables[1][(two shr 16) and 255] xor
      crcTables[0][two shr 24]
    i += 8
```
- **What / index**: Pointer casts to `UncheckedArray`; `read32` at `i` and
  `i + 4`; `crcTables[row][col]` with rows 7..0 and columns masked to `0..255`.
- **Invariant**: `i` starts at 0 and increments by 8 per iteration. The loop
  runs `len div 8` times, so the last iteration reads indices up to
  `8 * (len div 8) - 1 <= len - 1`; the caller contract is a buffer of `len`
  bytes (`crc32(src: string)` passes `src.cstring, src.len`). Every column
  expression is masked by `and 255` or `shr 24` on a `uint32`, so it is
  `0..255`, and `crcTables` is `array[8, array[256, uint32]]`
  (`crc.nim:7-24`).
- **Status**: PROVEN

#### CR-02 — `crc.nim:51-52`
```nim
  for j in i ..< len:
    result = crcTables[0][(result xor src[j]) and 255] xor (result shr 8)
```
- **What / index**: Reads `src[j]` for `j in i ..< len`; indexes
  `crcTables[0]` with `(result xor src[j]) and 255`.
- **Invariant**: After the first loop `i = 8 * (len div 8) <= len`; for
  `j < len`, `src[j]` is within the caller's `len` bytes. The table column is
  masked to `0..255`.
- **Status**: PROVEN

#### CR-03 — `crc.nim:54-55, 68-74`
```nim
proc crc32*(src: pointer, len: int): uint32 {.raises: [].} =
  let src = cast[ptr UncheckedArray[uint8]](src)
...
      if sse41 and pclmulqdq and len >= 64:
        let simdLen = (len div 16) * 16 # Multiple of 16
        result = not crc32Sse41Pcmul(src[0].addr, simdLen, not result)
        pos += simdLen

    if pos < len:
      result = not crc32(src[pos].addr, len - pos, not result)
```
- **What / index**: Pointer cast; passes `src[0].addr` with length `simdLen`;
  passes `src[pos].addr` with length `len - pos`.
- **Invariant**: The SIMD call is guarded by `len >= 64`; `simdLen =
  (len div 16) * 16` is a positive multiple of 16 and `simdLen <= len`; the
  buffer has `len` bytes by caller contract. The tail call is guarded by
  `pos < len`; `pos = simdLen` or 0 is in `0..len-1`, and `src[pos]` plus
  `len - pos` remaining bytes is valid. The precondition of
  `crc32Sse41Pcmul` (`crc32_simd.nim:41-42`: length at least 64 and multiple
  of 16) is satisfied here.
- **Status**: PROVEN

### 2.3 `src/qippy/crc32_simd.nim`

#### CS-01 — `crc32_simd.nim:41-59`
```nim
  proc crc32Sse41Pcmul*(src: pointer, len: int, crc32: uint32): uint32 {.raises: [].} =
    ## Computes the crc32 of the buffer, where the buffer
    ## length must be at least 64, and a multiple of 16.
...
    let src = cast[ptr UncheckedArray[uint8]](src)
...
    x1 = mm_loadu_si128((src[pos + 0x00].addr))
    x2 = mm_loadu_si128((src[pos + 0x10].addr))
    x3 = mm_loadu_si128((src[pos + 0x20].addr))
    x4 = mm_loadu_si128((src[pos + 0x30].addr))
```
- **What / index**: Pointer cast; first 64 bytes loaded as four 16-byte SIMD
  loads at offsets `0x00, 0x10, 0x20, 0x30` with `pos = 0`.
- **Invariant**: Documented precondition lines 41-42: buffer length is at
  least 64 and a multiple of 16. The only caller (`crc.nim:68-70`) checks
  `len >= 64` and passes `simdLen = (len div 16) * 16`. The 64 bytes are within
  the buffer. Recommendation: keep an `assert len >= 64 and (len and 15) == 0`
  or document the contract as non-exported.
- **Status**: PROVEN

#### CS-02 — `crc32_simd.nim:44, 63`
```nim
      k1k2 = [0x0154442bd4.uint64, 0x01c6e41596.uint64]
...
    x0 = mm_load_si128(k1k2.unsafeAddr)
```
- **What / index**: `mm_load_si128` loads 16 bytes from `k1k2.unsafeAddr`.
- **Invariant**: `k1k2` is a two-element `uint64` array = 16 bytes; the load
  covers exactly the array. Note: `_mm_load_si128` requires 16-byte alignment.
  The Nim array has `uint64` alignment (8 on common targets), not a declared
  16-byte alignment. This is an alignment precondition, not a bounds failure;
  recommendation: use `mm_loadu_si128` or aligned storage.
- **Status**: PROVEN

#### CS-03 — `crc32_simd.nim:68-82`
```nim
    while (len >= 64):
      x5 = mm_clmulepi64_si128(x1, x0, 0x00)
      x6 = mm_clmulepi64_si128(x2, x0, 0x00)
      x7 = mm_clmulepi64_si128(x3, x0, 0x00)
      x8 = mm_clmulepi64_si128(x4, x0, 0x00)

      x1 = mm_clmulepi64_si128(x1, x0, 0x11)
      x2 = mm_clmulepi64_si128(x2, x0, 0x11)
      x3 = mm_clmulepi64_si128(x3, x0, 0x11)
      x4 = mm_clmulepi64_si128(x4, x0, 0x11)

      y5 = mm_loadu_si128(src[pos + 0x00].addr)
      y6 = mm_loadu_si128(src[pos + 0x10].addr)
      y7 = mm_loadu_si128(src[pos + 0x20].addr)
      y8 = mm_loadu_si128(src[pos + 0x30].addr)
```
- **What / index**: Four 16-byte loads at `src[pos + 0..0x30]` per iteration.
- **Invariant**: Before the loop `pos = 64`, `len = simdLen - 64`. Each
  iteration runs only when `len >= 64` and reads `pos..pos+63`; `pos + len =
  simdLen` is invariant, so `pos + 64 <= simdLen <= buffer length`. `pos`
  advances by 64 and `len` decreases by 64.
- **Status**: PROVEN

#### CS-04 — `crc32_simd.nim:45, 97`
```nim
      k3k4 = [0x01751997d0.uint64, 0x00ccaa009e.uint64]
...
    x0 = mm_load_si128(k3k4.unsafeAddr)
```
- **What / index**: 16-byte load from `k3k4.unsafeAddr`.
- **Invariant**: `k3k4` is `array` of two `uint64` = 16 bytes. Alignment note
  as CS-02.
- **Status**: PROVEN

#### CS-05 — `crc32_simd.nim:114-123`
```nim
    while (len >= 16):
      x2 = mm_loadu_si128(src[pos].addr)

      x5 = mm_clmulepi64_si128(x1, x0, 0x00)
      x1 = mm_clmulepi64_si128(x1, x0, 0x11)
      x1 = mm_xor_si128(x1, x2)
      x1 = mm_xor_si128(x1, x5)

      pos += 16
      len -= 16
```
- **What / index**: 16-byte load at `src[pos]`.
- **Invariant**: Guard `len >= 16` with `pos + len = simdLen` invariant keeps
  `pos + 16 <= simdLen <= buffer length`. After the 64-byte loop, `len` is a
  multiple of 16 in `0..48`, so the loop terminates at `len == 0`.
- **Status**: PROVEN

#### CS-06 — `crc32_simd.nim:46, 130`
```nim
      k5k0 = [0x0163cd6124.uint64, 0x0000000000.uint64]
...
    x0 = mm_loadl_epi64(k5k0.unsafeAddr)
```
- **What / index**: `mm_loadl_epi64` loads the low 8 bytes from `k5k0`.
- **Invariant**: `k5k0` is a two-element `uint64` array = 16 bytes; 8 bytes
  from offset 0 are in bounds.
- **Status**: PROVEN

#### CS-07 — `crc32_simd.nim:47, 137`
```nim
      poly = [0x01db710641.uint64, 0x01f7011641.uint64]
...
    x0 = mm_load_si128(poly.unsafeAddr)
```
- **What / index**: 16-byte aligned load from `poly.unsafeAddr`.
- **Invariant**: `poly` is 16 bytes (two `uint64`). Alignment note as CS-02.
- **Status**: PROVEN

#### CS-08 — `crc32_simd.nim:151-161`
```nim
  proc crc32Armv8aCrypto*(src: pointer, len: int): uint32 {.raises: [].} =
    let src = cast[ptr UncheckedArray[uint8]](src)

    var pos = 0

    result = not result

    # Align
    while pos < len and (cast[uint](src[pos].addr) and 7) != 0:
      result = crc32b(result, src[pos])
      inc pos
```
- **What / index**: Pointer cast; loop reads `src[pos]` while `pos < len`.
- **Invariant**: `pos` starts at 0, only increments; the `pos < len` operand
  is evaluated before `src[pos]` (short-circuit `and`). Caller contract is a
  buffer of `len` bytes. For `len <= 0` the loop does not run.
- **Status**: PROVEN

#### CS-09 — `crc32_simd.nim:163-167`
```nim
    while pos + 8 <= len:
      var tmp: uint64
      copyMem(tmp.addr, src[pos].addr, 8)
      result = crc32d(result, tmp)
      pos += 8
```
- **What / index**: Copies 8 bytes from `src[pos]` into `tmp`.
- **Invariant**: Guard `pos + 8 <= len`; `pos >= 0`; buffer has `len` bytes
  by caller contract; `tmp` is `uint64` (8 bytes).
- **Status**: PROVEN

#### CS-10 — `crc32_simd.nim:169-171`
```nim
    while pos < len:
      result = crc32b(result, src[pos])
      inc pos
```
- **What / index**: Reads `src[pos]` for `pos < len`.
- **Invariant**: Loop guard `pos < len`; `pos >= 0`; buffer has `len` bytes
  by caller contract.
- **Status**: PROVEN

### 2.4 `src/qippy/adler32.nim`

#### AD-01 — `adler32.nim:21, 31-33, 45-60`
```nim
    let src = cast[ptr UncheckedArray[uint8]](src)
...
    template do1(i: int) =
      s1 += src[pos + i]
      s2 += s1
...
    while l >= nmax:
      l -= nmax
      for i in 0 ..< nmax div 8:
        do8()
        pos += 8
...
    while l >= 8:
      l -= 8
      do8()
      pos += 8

    for i in 0 ..< l:
      do1(i)
```
- **What / index**: Pointer cast and `src[pos + i]` accesses in `do1`/`do8`.
- **Invariant**: `l` starts at `len`; every outer iteration subtracts `nmax`
  from `l` and advances `pos` by `nmax` (694 × 8); the `l >= 8` loop advances
  `pos` by 8 per 8-byte chunk; the tail loop runs `i in 0 ..< l` with
  `pos + l == len`. Therefore every `pos + i < len`. `len` is `src.len` from
  the string overload and the pointer overload is called with the same length
  (`qippy.nim:73`). If `len < 0`, all loops are empty and no access occurs.
- **Status**: PROVEN

### 2.5 `src/qippy/adler32_simd.nim`

#### AS-01 — `adler32_simd.nim:55, 63-65, 73-100`
```nim
    let src = cast[ptr UncheckedArray[uint8]](src)
...
    var blocks = remaining div blockSize

    remaining -= (blocks * blockSize)
...
      while n > 0:
        let
          bytes1 = mm_loadu_si128(src[pos + 0].addr)
          bytes2 = mm_loadu_si128(src[pos + 16].addr)
...
        dec n
        pos += 32
```
- **What / index**: Pointer cast; two 16-byte loads at `pos` and `pos + 16`
  per 32-byte block; `pos += 32`.
- **Invariant**: `len == 0` returns at line 47-48; negative `len` and
  `len > uint32.high` are rejected at lines 50-53. `blocks = len div 32`,
  `remaining = len mod 32`. The outer `while blocks > 0` takes `n` blocks at
  a time until all `blocks` are consumed; `pos` starts 0 and advances 32 per
  inner iteration, so every iteration has `pos + 32 <= 32 * blocks <= len`.
- **Status**: PROVEN

#### AS-02 — `adler32_simd.nim:114-116`
```nim
    for i in 0 ..< remaining:
      s1 += src[pos + i]
      s2 += s1
```
- **What / index**: Tail byte reads at `src[pos + i]`, `i in 0 ..< remaining`.
- **Invariant**: After all blocks, `pos = 32 * blocks`, `remaining = len -
  32 * blocks`, so `pos + i <= pos + remaining - 1 = len - 1`.
- **Status**: PROVEN

#### AS-03 — `adler32_simd.nim:158-172`
```nim
  template vld1qU32(p: pointer): uint32x4 =
    vld1qU32(cast[ptr uint32](p))
...
  template vld1qLaneU32(
    p: pointer,
    v: uint32x4,
    lane: int
  ): uint32x4 =
    vld1qLaneU32(cast[ptr uint32](p), v, lane)

  template vld1qU8(p: pointer): uint8x16 =
    vld1qU8(cast[ptr uint8](p))

  template vld1U16(p: pointer): uint16x4 =
    vld1U16(cast[ptr uint16](p))
```
- **What / index**: Pointer casts in the arm64 load templates. They do not
  change addresses; bounds are the bounds of each load site (AS-04, AS-06,
  AS-07).
- **Invariant**: Each load site proves its source object size; the cast only
  reinterprets the element type. NEON `vld1` loads permit unaligned addresses.
- **Status**: PROVEN

#### AS-04 — `adler32_simd.nim:183, 191-195, 216-244, 257-266`
```nim
    let src = cast[ptr UncheckedArray[uint8]](src)
...
    const blockSize = 32.uint32

    var blocks = remaining div blockSize

    remaining -= (blocks * blockSize)
...
      while n > 0:
        let
          bytes1 = vld1qU8(src[pos + 0].addr)
          bytes2 = vld1qU8(src[pos + 16].addr)
...
        dec n
        pos += 32
```
- **What / index**: Pointer cast; two 16-byte NEON loads at `pos` and
  `pos + 16` per 32-byte block.
- **Invariant**: Same validation as AS-01 (`len` checked at lines 178-181);
  `blocks` counts 32-byte blocks; `pos` advances 32 per block; every load has
  `pos + 32 <= len`.
- **Status**: PROVEN

#### AS-05 — `adler32_simd.nim:268-270`
```nim
    for i in 0 ..< remaining:
      s1 += src[pos + i]
      s2 += s1
```
- **What / index**: Tail byte reads at `src[pos + i]`.
- **Invariant**: `pos = 32 * blocks`, `remaining = len - pos`, so indices are
  `pos ..< len`.
- **Status**: PROVEN

#### AS-06 — `adler32_simd.nim:197-214`
```nim
    var wtf1, wtf2, wtf3, wtf4, wtf5, wtf6, wtf7, wtf8, wtf9: uint16x4
    block:
      var tmp = [32.uint16, 31, 30, 29]
      wtf1 = vld1U16(tmp.addr)
      tmp = [28.uint16, 27, 26, 25]
      wtf2 = vld1U16(tmp.addr)
      ...
      tmp = [4.uint16, 3, 2, 1]
      wtf8 = vld1U16(tmp.addr)
```
- **What / index**: `vld1_u16` loads 8 bytes (4 × uint16) from `tmp.addr`.
- **Invariant**: `tmp` is a four-element `uint16` array (8 bytes) at each
  load; the load covers exactly the array.
- **Status**: PROVEN

#### AS-07 — `adler32_simd.nim:229-231`
```nim
      block:
        var tmp = s1 * n
        vecS2 = vld1qLaneU32(tmp.addr, vecS2, 0)
```
- **What / index**: `vld1q_lane_u32` loads one `uint32` (4 bytes) from
  `tmp.addr`.
- **Invariant**: `tmp` is a scalar at least 4 bytes wide (`uint32`); lane 0
  reads one 4-byte element. `wtf9` declared at line 197 is unused.
- **Status**: PROVEN

### 2.6 `src/qippy/gzip.nim`

#### GZ-01 — `gzip.nim:12-22`
```nim
  if len < 18:
    failUncompress()

  let
    id1 = src[0].uint8
    id2 = src[1].uint8
    cm = src[2].uint8
    flg = src[3].uint8
```
- **What / index**: Reads `src[0..3]` from the caller's `ptr UncheckedArray`.
- **Invariant**: Line 12 requires `len >= 18`, so indices 0..3 are within the
  caller's `len`-byte buffer (`uncompressRaw` passes the string's data and
  length; `tarballs.nim:63` passes a mapping of `memFile.size` after
  `memFile.size >= 2`... note: the gzip call from tarballs passes
  `memFile.size` and the gzip function itself enforces `len >= 18` at line 12).
- **Status**: PROVEN

#### GZ-02 — `gzip.nim:45-49`
```nim
  proc nextZeroByte(src: ptr UncheckedArray[uint8], len, start: int): int =
    for i in start ..< len:
      if src[i] == 0:
        return i
    failUncompress()
```
- **What / index**: Reads `src[i]` for `i in start ..< len`.
- **Invariant**: Loop bound `i < len`. Callers pass `start = pos` where `pos`
  starts at 10 and is only assigned `nextZeroByte(...) + 1`; a returned index
  is `< len`, so `pos <= len`; if `pos > len` the loop is empty and
  `failUncompress()` runs (no read). `pos + 8 >= len` is checked before the
  trailer and before inflate (`gzip.nim:63-64`).
- **Status**: PROVEN

#### GZ-03 — `gzip.nim:63-68`
```nim
  if pos + 8 >= len:
    failUncompress()

  let
    checksum = read32(src, len - 8)
    isize = read32(src, len - 4)
```
- **What / index**: `read32(src, len - 8)` and `read32(src, len - 4)`.
- **Invariant**: `len >= 18` from line 12; `pos >= 10`; the guard requires
  `pos + 8 < len`, so `len >= 19`; hence `len - 8 >= 11 >= 0` and
  `len - 4 + 4 = len`, so both 4-byte reads are inside the buffer. Caller
  contract: `src` points to `len` valid bytes (`qippy.nim:179`,
  `tarballs.nim:63`).
- **Status**: PROVEN

### 2.7 `src/qippy/tarballs.nim`

#### TB-01 — `tarballs.nim:53-63`
```nim
  var uncompressed: string
  block:
    var memFile = memfiles.open(tarPath)
    try:
      if memFile.size < 2:
        failUncompress()

      let src = cast[ptr UncheckedArray[uint8]](memFile.mem)
      if src[0] == 31 and src[1] == 139:
        # Looks like a compressed tarball (.tar.gz)
        uncompressGzip(uncompressed, src, memFile.size, maxSize = maxSize)
```
- **What / index**: Casts the `memfiles` mapping to `ptr UncheckedArray` and
  reads `src[0]`, `src[1]`. Passes `src`/`memFile.size` to `uncompressGzip`.
- **Invariant**: `memfiles.open` maps `memFile.size` bytes; the mapping stays
  alive inside the `try/finally` until `memFile.close()`. Guard line 57
  enforces `memFile.size >= 2`, so indices 0 and 1 exist. `uncompressGzip`
  validates its own `len >= 18` before reading further.
- **Status**: PROVEN

#### TB-02 — `tarballs.nim:64-67`
```nim
      else:
        # Treat this as an uncompressed tarball (.tar)
        uncompressed.setLen(memFile.size)
        copyMem(uncompressed[0].addr, src, memFile.size)
```
- **What / index**: Copies `memFile.size` bytes from `src` into
  `uncompressed[0]`.
- **Invariant**: Guard line 57 gives `memFile.size >= 2`, so
  `uncompressed[0]` exists after `setLen`; source mapping has
  `memFile.size` bytes.
- **Status**: PROVEN

#### TB-03 — `tarballs.nim:99-117`
```nim
      if pos + size > uncompressed.len:
        failArchiveEOF()
...
          writeFile(
            dest / path,
            uncompressed.toOpenArray(pos, max(pos + size - 1, 0))
          )
```
- **What / index**: `toOpenArray(pos, max(pos + size - 1, 0))` is passed to
  `internal.writeFile`, which writes `content.len` bytes from the openArray
  data pointer (`internal.nim:316`).
- **Invariant**: Line 99 ensures `pos + size <= uncompressed.len`; `size` is a
  non-negative parsed octal integer (`parseTarOctInt`). For `size > 0` the
  slice is `pos ..< pos + size` inside the string. For `size == 0` the range
  is empty (`high < low` gives `len == 0`) when `pos > 0`; at `pos == 0` the
  `max(..., 0)` expression makes the openArray contain byte 0, which is still
  in bounds because the header check at line 78 guarantees
  `uncompressed.len >= 512`. No out-of-bounds access occurs either way.
- **Status**: PROVEN

### 2.8 `src/qippy/internal.nim`

#### IN-01 — `internal.nim:204-205`
```nim
proc read16*(src: ptr UncheckedArray[uint8], ip: int): uint16 {.inline, raises: [].} =
  copyMem(result.addr, src[ip].unsafeAddr, 2)
```
- **What / index**: Unsafe copy of 2 bytes from `src[ip]`.
- **Invariant**: Caller contract `0 <= ip` and `ip + 2 <=` buffer length. All
  in-repo call sites are audited under their guards (entries GZ-03, Z-01,
  Z-06, Z-07, Z-08, Z-09, Z-10, Z-11, Z-12, Z-13, Z-11/Z-12; the UNPROVEN
  call sites Z-01, Z-12, Z-13 are flagged there). Recommendation: add
  `assert ip >= 0 and ip + 2 <= bufLen` only if a length parameter can be
  passed; otherwise keep the call-site guards mandatory.
- **Status**: PROVEN

#### IN-02 — `internal.nim:207-208`
```nim
proc read32*(src: ptr UncheckedArray[uint8], ip: int): uint32 {.inline, raises: [].} =
  copyMem(result.addr, src[ip].unsafeAddr, 4)
```
- **What / index**: Unsafe copy of 4 bytes from `src[ip]`.
- **Invariant**: Caller contract `ip >= 0`, `ip + 4 <=` buffer length; call
  sites audited in CR-01, GZ-03, Z-01, Z-02, Z-03, Z-04, Z-05, Z-06, Z-07,
  Z-08, Z-09, Z-10, Z-12 (UNPROVEN sites Z-01, Z-02, Z-12 flagged).
- **Status**: PROVEN

#### IN-03 — `internal.nim:210-211`
```nim
proc read64*(src: ptr UncheckedArray[uint8], ip: int): uint64 {.inline, raises: [].} =
  copyMem(result.addr, src[ip].unsafeAddr, 8)
```
- **What / index**: Unsafe copy of 8 bytes from `src[ip]`.
- **Invariant**: Caller contract `ip >= 0`, `ip + 8 <=` buffer length; call
  sites: `inflate.nim:287, 337` guarded by `pos + 8 <= srcLen` (I-14, I-23),
  `internal.nim:260` guarded by `s2 <= limit - 8` (IN-09), `snappy.nim:122`
  guarded by `ip < ipLimit` (S-06), `lz77.nim`/`snappy.nim` through
  `determineMatchLength`, `ziparchives.nim:224,356,362,368` (Z-07, Z-08,
  Z-12; Z-12 UNPROVEN).
- **Status**: PROVEN

#### IN-04 — `internal.nim:213-214`
```nim
proc write64*(dst: ptr UncheckedArray[uint8], op: int, v: uint64) {.inline, raises: [].} =
  copyMem(dst[op].unsafeAddr, v.unsafeAddr, 8)
```
- **What / index**: Writes 8 bytes from `v` to `dst[op]`.
- **Invariant**: Caller contract `op >= 0` and `op + 8 <=` destination size.
  In-repo write sites: `bitstreams.nim:92` guarded by `b.pos + 8 <= dst.len`
  (BS-04); `inflate.nim` through `copy64` guarded by slack invariant (I-20,
  I-21, I-27), plus direct splat writes at `inflate.nim:437, 545` guarded by
  I-27 and I-21. `v` is a local `uint64` (8 bytes).
- **Status**: PROVEN

#### IN-05 — `internal.nim:216-217`
```nim
proc copy64*(dst, src: ptr UncheckedArray[uint8], op, ip: int) {.inline, raises: [].} =
  write64(dst, op, read64(src, ip))
```
- **What / index**: Reads 8 bytes at `src[ip]` and writes them at `dst[op]`.
- **Invariant**: Caller contract `ip >= 0`, `ip + 8 <=` source size,
  `op >= 0`, `op + 8 <=` destination size; call sites in `inflate.nim:429, 430,
  446, 450, 537, 538, 553, 557` are covered by I-20, I-21 and I-27.
- **Status**: PROVEN

#### IN-06 — `internal.nim:219-220`
```nim
proc read16*(s: string, pos: int): uint16 {.inline.} =
  copyMem(result.addr, s[pos].unsafeAddr, 2)
```
- **What / index**: Unsafe copy of 2 bytes from `s[pos]`.
- **Invariant**: Caller contract `pos >= 0`, `pos + 2 <= s.len`. Call sites
  in `ziparchives_v1.nim` are guarded by V-01, V-02, V-03.
- **Status**: PROVEN

#### IN-07 — `internal.nim:222-223`
```nim
proc read32*(s: string, pos: int): uint32 {.inline.} =
  copyMem(result.addr, s[pos].unsafeAddr, 4)
```
- **What / index**: Unsafe copy of 4 bytes from `s[pos]`.
- **Invariant**: Caller contract `pos >= 0`, `pos + 4 <= s.len`; call sites
  guarded by V-01, V-02, V-03.
- **Status**: PROVEN

#### IN-08 — `internal.nim:225-250`
```nim
proc distanceCodeIndex*(value: uint16): uint16 {.raises: [].} =
  const distanceCodes = [
    0.uint8, 1, 2, 3, 4, 4, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7,
    ...
    15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15
  ]

  if value < distanceCodes.len:
    distanceCodes[value]
  elif (value shr 7) < distanceCodes.len:
    distanceCodes[value shr 7] + 14
  else:
    distanceCodes[value shr 14] + 28
```
- **What / index**: Three `distanceCodes[...]` reads, sliced by the branch
  conditions.
- **Invariant**: `distanceCodes` has 256 entries (index `0..255`). Branch 1
  index `value < 256`. Branch 2 index `value shr 7 < 256`. Branch 3 index
  `value shr 14 <= 3 < 256`. All three indexes are in bounds for every
  `uint16` `value`. Result is valid for callers when `value <= 32767`
  (distance code `0..29`); for `value >= 32768` branch 3 returns `30` or `31`
  (out of range of `baseDistances`), which the current callers never pass
  because offsets are `<= 32768` and they pass `offset - 1`. Recommendation:
  reject `value > 32767` or return a sentinel/`QippyError` if the helper is
  kept exported.
- **Status**: PROVEN

#### IN-09 — `internal.nim:252-271`
```nim
proc determineMatchLength*(
  src: ptr UncheckedArray[uint8],
  s1, s2, limit: int
): int {.inline, raises: [].} =
  var
    s1 = s1
    s2 = s2
  while s2 <= limit - 8:
    let x = read64(src, s2) xor read64(src, s1 + result)
    if x != 0:
      let matchingBits = countTrailingZeroBits(x)
      result += matchingBits shr 3
      return
    s2 += 8
    result += 8
  while s2 < limit:
    if src[s2] != src[s1 + result]:
      return
    inc s2
    inc result
```
- **What / index**: `read64` at `s2` and `s1 + result`; byte reads `src[s2]`
  and `src[s1 + result]`.
- **Invariant**: Caller contract `0 <= s1 < s2` (lz77 passes
  `s1 = pos - offset` with `offset >= 1`; snappy passes `s1 = candidate + 4`
  and `s2 = ip + 4` with `candidate < ip`), and `limit <=` buffer length.
  For `read64(src, s2)`, loop guard `s2 <= limit - 8` gives
  `s2 + 8 <= limit <=` length. In the same loop `result` increases by 8 each
  time `s2` increases by 8, so `s1 + result = s2 - (s2_initial - s1) < s2`;
  hence `s1 + result + 8 <= s2 <= limit - 8` (the read stays in bounds).
  In the byte loop, `result` and `s2` increase together, so
  `s1 + result < s2 < limit`; both bytes are in bounds and `s1 + result >= 0`.
  Callers: `lz77.nim:103` (L-07) and `snappy.nim:112` (S-05).
- **Status**: PROVEN

#### IN-10 — `internal.nim:309-320`
```nim
proc writeFile*(filename: string, content: openArray[char]) {.raises: [IOError, OSError].} =
  ...
  var f: File = nil
  if open(f, filename, fmWrite):
    try:
      discard f.writeBuffer(cast[pointer](content), content.len)
    finally:
      close(f)
```
- **What / index**: Casts `content` (openArray) to `pointer`, passes
  `content.len` to `writeBuffer`.
- **Invariant**: Nim's `cast[pointer](openArray)` yields the first-element
  pointer (confirmed); the backing storage has exactly `content.len`
  elements, so `writeBuffer` reads in bounds. Callers: `tarballs.nim:115-118`
  (TB-03) and legacy writers.
- **Status**: PROVEN

#### IN-11 — `internal.nim:327-340`
```nim
when defined(amd64):
  # Runtime check if SSE 4.1 and PCLMULQDQ are available
  proc cpuid*(eaxi, ecxi: int32): tuple[eax, ebx, ecx, edx: int32] {.raises: [].} =
    when defined(vcc):
      proc cpuid(cpuInfo: ptr int32, functionId, subFunctionId: int32)
        {.cdecl, importc: "__cpuidex", header: "intrin.h".}
      cpuid(result.eax.addr, eaxi, ecxi)
    else:
      ...
      (eaxr, ebxr, ecxr, edxr)
```
- **What / index**: On the `vcc` branch, passes `result.eax.addr` to
  `__cpuidex`, which writes four `int32` values (16 bytes).
- **Invariant**: `result` is a tuple of four `int32` fields in declaration
  order (`eax, ebx, ecx, edx`), 16 bytes on the C backend with no padding
  between equal-size int32 fields. The write covers the tuple. Note: relies
  on C struct field order/contiguity; a safer form is a local
  `array[4, int32]` and assign the tuple fields back.
- **Status**: PROVEN

### 2.9 `src/qippy/inflate.nim`

#### I-01 — `inflate.nim:25-35`
```nim
proc initHuffman(codeLengths: openArray[uint8]): Huffman =
  ## See https://raw.githubusercontent.com/madler/zlib/master/doc/algorithm.txt

  var histogram: array[17, uint16]
  for i in 0 ..< codeLengths.len:
    inc histogram[codeLengths[i]]
  histogram[0] = 0

  for i in 1 ..< 16:
    if histogram[i] > (1.uint16 shl i):
      failUncompress()
```
- **What / index**: `histogram[codeLengths[i]]`; `histogram[i]` for
  `i in 1 ..< 16`.
- **Invariant**: `histogram` has indices `0..16`. All callers pass values
  `<= 15`: fixed literal/length lengths are 7-9 (`internal.nim:153-164`),
  fixed distance lengths are 5 (`internal.nim:169-173`), `clcls` values come
  from `readBits(3)` (`inflate.nim:159`, 0..7), and `unpacked` values come
  from symbols `0..15` (line 175; symbol 16 copies an earlier unpacked value;
  17/18 only advance `i`). `i` loop is `1..15`.
- **Status**: PROVEN

#### I-02 — `inflate.nim:37-52`
```nim
  var
    code: uint32
    k: uint16
    nextCode: array[16, uint32]
  for i in 1 ..< 16:
    nextCode[i] = code
    result.firstCode[i] = code.uint16
    result.firstSymbol[i] = k
    code = code + histogram[i]
    if histogram[i] > 0.uint16 and code - 1 >= (1.uint32 shl i):
      failUncompress()
    result.maxCodes[i] = (code shl (16 - i))
    code = code shl 1
    k += histogram[i]

  result.maxCodes[16] = 1 shl 16
```
- **What / index**: `nextCode[i]`, `firstCode[i]`, `firstSymbol[i]` for
  `i in 1 ..< 16`; `maxCodes[i]` and `maxCodes[16]`.
- **Invariant**: `nextCode` is `array[16]` (`0..15`), `firstCode` and
  `firstSymbol` are `array[16]`, `maxCodes` is `array[17]` (`0..16`).
  Indices are `1..15` in the loop and 16 for `maxCodes[16]`; index 0 is not
  read (the zeroed array entry is intentional in this table). No runtime
  bounds check is needed.
- **Status**: PROVEN

#### I-03 — `inflate.nim:54-59`
```nim
  for i, len in codeLengths:
    if len > 0.uint8:
      let symbolId =
        nextCode[len] - result.firstCode[len] + result.firstSymbol[len]
      # result.lengths[symbolId] = len
      result.values[symbolId] = i.uint16
```
- **What / index**: `nextCode[len]`, `firstCode[len]`, `firstSymbol[len]`
  (`len` is `uint8` `1..15` by caller bounds in I-01), and
  `result.values[symbolId]` with `values: array[288, uint16]`.
- **Invariant**: `len <= 15` makes the three `array[16]` indexes valid.
  `symbolId` is assigned sequentially by canonical-code order; the canonical
  construction checks `histogram[i] <= 2^i` and `code - 1 < 2^i` at lines
  33-48, and the number of nonzero symbols is at most `codeLengths.len <=
  288` (`codeLengths` callers: fixed 288, dynamic litlen <= 286, distance
  <= 30, clcls 19). Therefore `symbolId < 288`.
- **Status**: PROVEN

#### I-04 — `inflate.nim:60-65`
```nim
      if len <= fastBits:
        let fast = (len.uint16 shl fastBits) or i.uint16
        var k = reverseBits(nextCode[len].uint16) shr (16.uint16 - len)
        while k < (1 shl fastBits):
          result.fast[k] = fast
          k += (1.uint16 shl len)
```
- **What / index**: `nextCode[len]` and `result.fast[k]`.
- **Invariant**: `len` is `1..15`, so `nextCode[len]` is valid (`len <=
  fastBits = 9` inside this branch). `fast` is `array[1 shl fastBits,
  uint16]` = 512 entries, and the loop condition `k < 512` guards every
  write. `16.uint16 - len` is positive (7..15) and `k` additions are at most
  `1 shl 9 = 512`, so the `uint16` `k` does not wrap before the loop ends.
- **Status**: PROVEN

#### I-05 — `inflate.nim:68-78`
```nim
proc decodeSymbolSlow(b: var BitStreamReader, h: Huffman): uint16 =
  let
    k = reverseBits(b.bitBuffer.uint16)
    maxCodeLength = h.maxCodes.len.uint16
  var codeLength = fastBits.uint16 + 1
  while codeLength < maxCodeLength:
    if k.uint32 < h.maxCodes[codeLength]:
      break
    inc codeLength

  if codeLength >= 16.uint16:
    ...
    return uint16.high
```
- **What / index**: `h.maxCodes[codeLength]`.
- **Invariant**: `maxCodes.len = 17` so `maxCodeLength = 17`; loop starts
  `codeLength = 10` and stops at the latest when `codeLength == 16`. At
  `codeLength == 16`, `h.maxCodes[16] = 1 shl 16 = 65536`, which is greater
  than every `uint16` value of `k`, so the loop breaks at 16 and never
  accesses index 17. Code lengths 10..16 are within `array[17]`.
- **Status**: PROVEN

#### I-06 — `inflate.nim:85-92`
```nim
  let symbolId =
    (k shr (16.uint16 - codeLength)) -
    h.firstCode[codeLength] +
    h.firstSymbol[codeLength]

  result = h.values[symbolId]
  b.bitBuffer = b.bitBuffer shr codeLength
  b.bitsBuffered -= codeLength.int
```
- **What / index**: `firstCode[codeLength]`, `firstSymbol[codeLength]`
  (`array[16]`), and `values[symbolId]` (`array[288]`).
- **Invariant**: After I-05's `if codeLength >= 16: return`, execution has
  `10 <= codeLength <= 15`; `firstCode`/`firstSymbol` indices are valid.
  `decodeSymbolSlow` is reached only when the fast entry for the low
  `fastBits` bits is zero. The fast table fills every code of length `<= 9`
  (`initHuffman` lines 60-65), and canonical code intervals tile
  `[maxCodes[len-1], maxCodes[len])`; hence at the chosen length `L` the
  value `k shr (16-L)` lies in `[firstCode[L], firstCode[L] +
  histogram[L])`, so `symbolId` lies in `[firstSymbol[L], firstSymbol[L] +
  histogram[L])`, a valid index below `codeLengths.len <= 288`. For an
  invalid code, `k` fails the break checks through 16 and returns
  `uint16.high` at line 83.
- **Status**: PROVEN

#### I-07 — `inflate.nim:94-103`
```nim
proc decodeSymbol(b: var BitStreamReader, h: Huffman): uint16 {.inline.} =
  let fast = h.fast[b.bitBuffer and fastMask]
  if fast > 0.uint16:
    let codeLength = fast shr fastBits
    result = fast and fastMask
    b.bitBuffer = b.bitBuffer shr codeLength
    b.bitsBuffered -= codeLength.int
  else: # Slow path
    result = b.decodeSymbolSlow(h)
```
- **What / index**: `h.fast[b.bitBuffer and fastMask]`.
- **Invariant**: `fastMask = (1 shl fastBits) - 1 = 511`; `fast` has 512
  entries, so the masked index is `0..511`.
- **Status**: PROVEN

#### I-08 — `inflate.nim:157-159`
```nim
    var clcls: array[19, uint8]
    for i in 0 ..< hclen:
      clcls[clclOrder[i]] = b.readBits(3).uint8
```
- **What / index**: `clclOrder[i]` and `clcls[...]`.
- **Invariant**: `hclen = b.readBits(4).int + 4` lies in `4..19`
  (`inflate.nim:149`); `clclOrder` has 19 entries (`internal.nim:110-112`);
  `clcls` has 19 entries; `clclOrder` values are `0..18` (a permutation of
  `0..18`). Both indexes are `< 19`.
- **Status**: PROVEN

#### I-09 — `inflate.nim:166-199`
```nim
    var
      unpacked: array[320, uint8]
      i: int
    while i != hlit + hdist:
      if b.bitsBuffered < 15:
        b.fillBitBuffer()
      let symbol = decodeSymbol(b, clclsHuffman)
      if b.bitsBuffered < 0:
        failEndOfBuffer()
      if symbol <= 15:
        unpacked[i] = symbol.uint8
        inc i
      elif symbol == 16:
        if i == 0:
          failUncompress()
        let
          prev = unpacked[i - 1]
          repeatCount = b.readBits(2).int + 3
        if i + repeatCount > unpacked.len:
          failUncompress()
        for _ in 0 ..< repeatCount:
          unpacked[i] = prev
          inc i
      elif symbol == 17:
        let repeatZeroCount = b.readBits(3).int + 3
        i += repeatZeroCount
      elif symbol == 18:
        let repeatZeroCount = b.readBits(7).int + 11
        i += repeatZeroCount
      else:
        raise newException(QippyError, "Invalid symbol")

      if i > hlit + hdist:
        failUncompress()
```
- **What / index**: Writes/reads `unpacked[i]` and `unpacked[i - 1]`.
- **Invariant**: `hlit` is `257..286` (checked `<= maxLitLenCodes` at line
  151), `hdist` is `1..30` (checked at line 154), so `hlit + hdist <= 316 <
  320 = unpacked.len`. At loop entry `i <= hlit + hdist` (line 198 fails if
  `i > total`), and `i != total` implies `i < total <= 316 < 320`, so
  `unpacked[i]` is valid. Symbol 16 requires `i != 0` (line 179), so
  `unpacked[i - 1]` is `>= 0`; line 184 checks `i + repeatCount <= 320`
  before the write loop, and each write advances `i`, so writes stay
  `0..319`. Symbols 17/18 only advance `i`; line 198 then rejects
  `i > total` before the next read. `i` is never negative.
- **Status**: PROVEN

#### I-10 — `inflate.nim:201-202`
```nim
    literalsHuffman = initHuffman(unpacked.toOpenArray(0, hlit - 1))
    distancesHuffman = initHuffman(unpacked.toOpenArray(hlit, hlit + hdist - 1))
```
- **What / index**: Two `toOpenArray` slices of `unpacked` (size 320).
- **Invariant**: `hlit` is `257..286`, so `0 <= hlit - 1 <= 285`; `hdist` is
  `1..30`, so `hlit + hdist - 1 <= 315 < 320`. The loop decoded exactly
  `hlit + hdist` values before these slices.
- **Status**: PROVEN

#### I-11 — `inflate.nim:212-243`
```nim
  for k in 0 ..< (1 shl fastBits):
    let e = literalsHuffman.fast[k]
    if e != 0:
      let
        sym = int(e and fastMask)
        codeLen = uint32(e shr fastBits)
      if sym < 256:
        litTab[k] = (uint32(sym) shl 16) or (codeLen shl 5) or codeLen
        litTotal[k] = uint8(codeLen)
      elif sym == 256:
        litTab[k] = (1'u32 shl 30) or (codeLen shl 5) or codeLen
        litTotal[k] = uint8(codeLen)
      elif sym - 257 < baseLengths.len:
        let
          lengthIdx = sym - 257
          extra = uint32(baseLengthsExtraBits[lengthIdx])
          total = codeLen + extra
        litTab[k] = (1'u32 shl 31) or
          (uint32(baseLengths[lengthIdx]) shl 16) or
          (extra shl 9) or (codeLen shl 5) or total
        litTotal[k] = uint8(total)
    let d = distancesHuffman.fast[k]
    if d != 0:
      let sym = int(d and fastMask)
      if sym < baseDistances.len:
        let
          codeLen = uint32(d shr fastBits)
          extra = uint32(baseDistanceExtraBits[sym])
          total = codeLen + extra
        distTab[k] = (uint32(baseDistances[sym]) shl 16) or
          (extra shl 9) or (codeLen shl 5) or total
        distTotal[k] = uint8(total)
```
- **What / index**: `fast[k]`, `litTab[k]`, `litTotal[k]`, `distTab[k]`,
  `distTotal[k]` for `k in 0..511`; `baseLengths[lengthIdx]`,
  `baseLengthsExtraBits[lengthIdx]`, `baseDistances[sym]`,
  `baseDistanceExtraBits[sym]`.
- **Invariant**: `k < 1 shl fastBits = 512`; `fast`, `litTab`, `distTab`,
  `litTotal`, `distTotal` all have 512 entries. `sym` is masked to `0..511`;
  literal/length branches handle `< 257` and `sym - 257 < baseLengths.len`
  (29), so `lengthIdx` is `0..28`; `baseLengths` and `baseLengthsExtraBits`
  each have 29 entries (`internal.nim:27-45`). Distance branch checks
  `sym < 30`; `baseDistances` and `baseDistanceExtraBits` have 30 entries
  (`internal.nim:76-108`). `codeLen` is `1..9` and extra bits are `0..5` for
  lengths and `0..13` for distances, so `total = codeLen + extra` is `1..14`
  or `1..22`, which fits in the 5 entry bits and in `uint8`.
- **Status**: PROVEN

#### I-12 — `inflate.nim:268` (with `604`)
```nim
    outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
```
```nim
  dst = newStringUninit(min(max(len * 4, 64), min(maxSize, 256 shl 20) + 16))
```
- **What / index**: Takes `dst[0].addr` and casts it to a pointer before
  `decodeSymbols` runs.
- **Invariant**: Requires `dst.len >= 1`. The initial length expression at
  line 604 is `min(max(len * 4, 64), min(maxSize, 256 shl 20) + 16)`. This is
  `>= 1` when `maxSize >= 0`, but `uncompress`/`uncompressRaw`/`inflate`
  accept any `int` `maxSize` and never reject negative values. With
  `maxSize <= -16`, the second `min` argument is `<= 0` and `dst` can have
  length `0` (or `newStringUninit` receives a negative length). `dst[0]` then
  faults. **UNPROVEN**: a guard `if maxSize < 0: raise newException(...)` now
  exists at `inflate` line 591 (added after this audit), but `len * 4` still
  needs an overflow guard; add a test that passes a negative `maxSize`.
- **Status**: UNPROVEN

#### I-13 — `inflate.nim:323-330`
```nim
  template putLiteral(v: uint8) =
    if lop >= maxSize: failOutputLimit(maxSize)
    if lop >= outLen:
      growUninit(dst, min(max(lop * 2, 2), maxSize + 16), lop)
      outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
      outLen = dst.len
    outp[lop] = v
    inc lop
```
- **What / index**: Writes `outp[lop]`; re-takes `dst[0].addr` after
  `growUninit`.
- **Invariant**: After line 324, `lop < maxSize`; if `lop >= outLen`,
  line 326 grows `dst` to `min(max(lop * 2, 2), maxSize + 16)`, which is
  `> lop` because both candidates exceed `lop` (`max(lop*2,2) >= lop+1` for
  `lop >= 0`; `maxSize + 16 > lop`). Before this growth `lop == outLen`:
  every write grows before crossing `outLen`, and `lop` advances by one.
  Thus `growUninit` copies `lop` bytes from a buffer of at least `lop` bytes
  (I-28). After the growth `outLen > lop`, `dst[0]` exists, and `outp[lop]`
  is valid. `lop >= 0` because `op` starts 0 and only grows.
- **Status**: PROVEN

#### I-14 — `inflate.nim:285-293`
```nim
  template refill() =
    if pos + 8 <= srcLen:
      bb = bb or (read64(srcp, pos) shl nb)
      pos += (63 - nb) shr 3
      nb = nb or 56
    else:
```
- **What / index**: `read64(srcp, pos)` reads 8 bytes from the input buffer.
- **Invariant**: Guard `pos + 8 <= srcLen`; `pos >= 0` (initial `b.pos` from
  `inflate` callers is 0, 2, or a gzip header offset, and `pos` only
  increases; `refill` is called with `0 <= nb < 48` so `63 - nb` is positive).
  `srcp` has `srcLen` bytes by the `inflate` caller contract (`qippy.nim:156,
  169`, `gzip.nim:83`, `ziparchives.nim:93`). The `else` branch calls
  `b.fillBitBuffer`, audited in BS-01/BS-02.
- **Status**: PROVEN

#### I-15 — `inflate.nim:295-307`
```nim
  template decode(h: Huffman): uint16 =
    var sym: uint16
    let fast = h.fast[bb and fastMask]
    if fast != 0:
      let codeLen = int(fast shr fastBits)
      bb = bb shr codeLen
      nb -= codeLen
      sym = fast and fastMask
    else:
      sync()
      sym = decodeSymbolSlow(b, h)
      load()
    sym
```
- **What / index**: `h.fast[bb and fastMask]`.
- **Invariant**: `fastMask = 511` and `fast` has 512 entries, as I-07.
  `decodeSymbolSlow` is audited in I-05/I-06.
- **Status**: PROVEN

#### I-16 — `inflate.nim:463`
```nim
    let e = litTab[bb and fastMask]
```
- **What / index**: `litTab[bb and fastMask]`.
- **Invariant**: `fastMask = 511`, `litTab` has 512 entries; index `0..511`.
  The fast loop table loads are I-24.
- **Status**: PROVEN

#### I-17 — `inflate.nim:496-503`
```nim
      let lengthIdx = int(symbol) - 257
      if lengthIdx >= baseLengths.len:
        failUncompress()
      if nb < 33:
        refill()
      copyLength = int(baseLengths[lengthIdx]) +
        takeBits(int(baseLengthsExtraBits[lengthIdx]))
      if nb < 0: failEndOfBuffer()
```
- **What / index**: `baseLengths[lengthIdx]` and
  `baseLengthsExtraBits[lengthIdx]`.
- **Invariant**: `symbol > 256` here (`symbol <= 255` handled above,
  `symbol == 256` breaks), so `lengthIdx >= 0`; line 497 rejects
  `lengthIdx >= 29`; both arrays have 29 entries (`internal.nim:27-45`).
  `takeBits` is a shift/mask, not memory.
- **Status**: PROVEN

#### I-18 — `inflate.nim:507-524`
```nim
    let de = distTab[bb and fastMask]
    if de != 0:
      let
        total = int(de and 31)
        codeLen = int((de shr 5) and 15)
        extra = int((de shr 9) and 15)
        saved = bb shr codeLen
      bb = bb shr total
      nb -= total
      distance = int((de shr 16) and 0x7fff) +
        int(saved and ((1'u64 shl extra) - 1))
    else:
      let distanceIdx = decode(distancesHuffman)
      if nb < 0: failEndOfBuffer()
      if distanceIdx >= baseDistances.len.uint16:
        failUncompress()
      distance = int(baseDistances[distanceIdx]) +
        takeBits(int(baseDistanceExtraBits[distanceIdx]))
```
- **What / index**: `distTab[bb and fastMask]`, `baseDistances[distanceIdx]`,
  `baseDistanceExtraBits[distanceIdx]`.
- **Invariant**: `distTab` has 512 entries; index masked by 511. Slow path:
  `distanceIdx` is `uint16`; line 521 rejects `>= 30`; both arrays have 30
  entries (`internal.nim:76-108`). Fast-path `de` was built only for
  `sym < 30` in I-11; its fields are decoded per I-11. The fast loop
  distance loads and slow path are I-24 and I-26.
- **Status**: PROVEN

#### I-19 — `inflate.nim:547-552`
```nim
    if lop + copyLength > maxSize: failOutputLimit(maxSize)
    # Min match is 3 so leave room to overwrite by 13
    if lop + copyLength + 13 > outLen:
      growUninit(dst, min((lop + copyLength) * 2 + 10, maxSize + 16), lop) # At least 16
      outp = cast[ptr UncheckedArray[uint8]](dst[0].addr)
      outLen = dst.len
```
- **What / index**: Grows `dst` and re-takes `dst[0].addr` before the copy.
- **Invariant**: Line 547 ensures `lop + copyLength <= maxSize`. If the
  current `outLen` is too small, the new length is `min(2*L + 10,
  maxSize + 16)` where `L = lop + copyLength`. Since `L >= lop + 3` and
  `copyLength >= 3` (base length 3), `2*L + 10 >= L + 13`, and
  `maxSize + 16 >= L + 16 >= L + 13`; hence the new length is at least
  `L + 13 > lop` and `dst[0]` exists. `lop <= outLen` before the growth: the
  fast-loop guard (I-23) keeps `lop <= outLen - maxMatchLen - 13`, literals
  grow in `putLiteral` before crossing `outLen` (I-13), and each match grows
  before advancing `lop` past `outLen`. Thus `growUninit` copies `lop` bytes
  from a buffer of at least `lop` bytes (I-28). This `L + 13` slack is the
  invariant used by I-20 and I-21.
- **Status**: PROVEN

#### I-20 — `inflate.nim:536-538`
```nim
    if copyLength <= 16 and distance >= 8:
      copy64(outp, outp, lop, lop - distance)
      copy64(outp, outp, lop + 8, lop - distance + 8)
```
- **What / index**: Two 8-byte copies: write at `lop`/`lop + 8`, read at
  `lop - distance`/`lop - distance + 8`.
- **Invariant**: Line 526 enforces `distance <= lop`, and base distances are
  `>= 1`, so `0 <= lop - distance`. With `distance >= 8`, source 1 ends
  at `lop - distance + 7 <= lop - 1`, source 2 ends at `lop - distance +
  15 <= lop + 7`. Writes cover `lop..lop+15`. I-19
  guarantees `outLen >= lop + copyLength + 13`; because `copyLength >= 3`,
  `lop + 16 <= lop + copyLength + 13 <= outLen`, so both 8-byte reads/writes
  are within `outp[0..<outLen]`. Sources below `lop` are already produced;
  source 2 bytes at `lop..lop+7` were just written by the first copy (for
  `distance=8`, the second source starts at `lop`). Copy 1 reads only bytes
  `< lop`. The fast loop copy is I-27.
- **Status**: PROVEN

#### I-21 — `inflate.nim:539-561`
```nim
    # Short runs stay on the generic path: the splat measured about 4% slower on geo.protodata.
    elif distance == 1 and copyLength > 16:
      # The last write overshoots at most 7 bytes, inside the 13-byte slack.
      let pat = uint64(outp[lop - 1]) * 0x0101010101010101'u64
      var i = 0
      while i < copyLength:
        write64(outp, lop + i, pat)
        i += 8
    else:
      var
        copyFrom = lop - distance
        copyTo = lop
        remaining = copyLength
      while copyTo - copyFrom < 8:
        copy64(outp, outp, copyTo, copyFrom)
        remaining -= copyTo - copyFrom
        copyTo += copyTo - copyFrom
      while remaining > 0:
        copy64(outp, outp, copyTo, copyFrom)
        copyFrom += 8
        copyTo += 8
        remaining -= 8
```
- **What / index**: `outp[lop - 1]` read and `write64(outp, lop + i, pat)`
  in the distance-1 splat, and `copy64` at `copyTo`/`copyFrom` in two loops.
- **Invariant**: `distance` satisfies `1 <= distance <= lop` (line 526 and
  base distances `>= 1`), so `copyFrom = lop - distance >= 0`. In the splat
  branch `distance == 1`, so `lop >= 1` and `outp[lop - 1]` belongs to the
  produced output. The splat writes 8 bytes while `i < copyLength`, so the
  last write ends at most at `lop + copyLength + 7` (with `i` a multiple of
  8 below `copyLength`), inside the 13-byte slack of I-19. For the generic
  loops, I-19 gives
  `outLen >= lop + copyLength + 13`. In the doubling loop, let `d =
  distance < 8` (otherwise it is entered only when `copyLength > 16`; the
  same bound still holds). The first loop runs `k = ceil(log2(8/d))`
  iterations; the total copied distance is `S = (2^k - 1) * d`, with
  `S <= 9` (worst cases d=3 gives 3+6=9, d=1 gives 7, others <=9), and the
  last write ends at most at `lop + 10`. The second loop runs
  `ceil((copyLength - S)/8)` times when `copyLength > S`, advancing both
  pointers by 8 per iteration, so its last write ends at most at
  `lop + copyLength + 6`. Both are below `lop + copyLength + 13 <= outLen`.
  Reads are at `copyFrom`, which stays `<= copyTo` and within the same
  written/slack region; the initial read range in the doubling loop starts
  at `lop - distance >= 0`. All scratch bytes read above `lop` were written
  earlier in the same match by the doubling loop or the first copy.
- **Status**: PROVEN

#### I-22 — `inflate.nim:567-583`
```nim
  let
    len = b.readBits(16).int
    nlen = b.readBits(16).int
  if len + nlen != 65535:
    failUncompress()
  if len > 0:
    if op + len > maxSize: failOutputLimit(maxSize)
    dst.setLen(op + len) # Make room for the bytes to be copied to
    b.readBytes(dst[op].addr, len)
  op += len
```
- **What / index**: `dst.setLen(op + len)` and
  `b.readBytes(dst[op].addr, len)`.
- **Invariant**: `len` is `0..65535` from `readBits(16)`. The access runs
  only when `len > 0`; line 580 ensures `op + len <= maxSize`. `op >= 0`
  (starts 0, increases by non-negative block lengths), so `dst.len = op +
  len > op` and `dst[op]` is valid; `readBytes` writes `len` bytes into
  `dst[op ..< op+len]`. Input bounds are checked inside `readBytes`
  (BS-03).
- **Status**: PROVEN

#### I-23 — `inflate.nim:324-357`
```nim
  let fastLopLimit = min(outLen - maxMatchLen - 13, maxSize - maxMatchLen)
  if nb >= 0:
    while pos + 8 <= srcLen and lop <= fastLopLimit:
      # Load the literal/length entry before the refill so the table load
      # does not wait for the refill shift and OR. fastMask is 511 and
      # litTab, litTotal have 512 entries.
      let eIdx = bb and fastMask
      var
        eTotal = int(litTotal[eIdx])
        e = litTab[eIdx]
      if nb < 48:
        let oldNb = nb
        bb = bb or (read64(srcp, pos) shl nb)
        pos += (63 - nb) shr 3
        nb = nb or 56
        # Refill writes bits from position oldNb up. When oldNb < 9 it
        # changes the low fastBits bits, so reload the entry.
        if oldNb < 9:
          # fastMask is 511 and litTab, litTotal have 512 entries.
          let eIdx = bb and fastMask
          eTotal = int(litTotal[eIdx])
          e = litTab[eIdx]
      # nb >= 48 here. A slow length code plus extra bits uses at most 20
      # bits, and a slow distance code plus extra bits uses at most 28 bits.
      # 20 + 28 = 48, so nb stays >= 0 and no end-of-buffer check is needed.
```
- **What / index**: `read64(srcp, pos)` in the fast loop refill, selected by
  the loop guard `pos + 8 <= srcLen and lop <= fastLopLimit`.
- **Invariant**: The guard gives `pos + 8 <= srcLen`, so the 8-byte read ends
  at `pos + 7 <= srcLen - 1`; `pos` is `b.pos` (0, 2, or a gzip offset from
  the input contract) and only grows in the loop, so `pos >= 0` and `srcp`
  has `srcLen` bytes (I-14). The guard also gives `lop <= min(outLen -
  maxMatchLen - 13, maxSize - maxMatchLen)`, which is the output invariant
  used by I-25 and I-27. At the loop body `nb` is `48..63` (not refilled)
  or `nb or 56` in `56..63` after a refill; every symbol consumes at most
  48 bits (slow length 15 + 5 extra = 20, slow distance 15 + 13 extra =
  28), so `nb`
  stays `>= 0` and the unchecked shifts stay in range. `pos += (63 - nb)
  shr 3` is non-negative because `nb < 48 <= 63`.
- **Status**: PROVEN

#### I-24 — `inflate.nim:334-340, 348-354, 408-412`
```nim
      # Load the literal/length entry before the refill so the table load
      # does not wait for the refill shift and OR. fastMask is 511 and
      # litTab, litTotal have 512 entries.
      let eIdx = bb and fastMask
      var
        eTotal = int(litTotal[eIdx])
        e = litTab[eIdx]
...
        if oldNb < 9:
          # fastMask is 511 and litTab, litTotal have 512 entries.
          let eIdx = bb and fastMask
          eTotal = int(litTotal[eIdx])
          e = litTab[eIdx]
...
      # fastMask is 511 and distTab, distTotal have 512 entries.
      let
        dIdx = bb and fastMask
        dTotal = int(distTotal[dIdx])
        de = distTab[dIdx]
```
- **What / index**: `litTab[eIdx]`, `litTotal[eIdx]` before the refill and
  again in the `oldNb < 9` reload, and `distTab[dIdx]`, `distTotal[dIdx]`.
- **Invariant**: `fastMask = (1 shl fastBits) - 1 = 511`; all four tables
  are declared `array[1 shl fastBits, ...]` = 512 entries (BlockTables, I-11
  builds them), so every masked index is `0..511`, including the preload
  index computed before the refill and the reload index after it. At the
  loop head `nb >= 0` and the guard gives `pos + 8 <= srcLen`; inside the
  refill `oldNb` is `0..47`. The refill ORs `read64(...) shl oldNb`, whose
  low `oldNb` bits are zero, so it preserves the low 9 bits of `bb` when
  `oldNb >= 9`. When `oldNb < 9`, the reload reads `bb` after the refill, so
  the entry matches the new low bits. `pos` grows only in the refill.
- **Status**: PROVEN

#### I-25 — `inflate.nim:371-379, 398-406`
```nim
      elif e == 0:
        # Slow path: code longer than fastBits or invalid length symbol.
        let symbol = decode(literalsHuffman)
        if symbol <= 255:
          # The guard gives lop + maxMatchLen + 13 <= outLen, so outp[lop]
          # is in bounds.
          outp[lop] = uint8(symbol)
          inc lop
          continue
...
      else:
        let total = eTotal
        bb = bb shr total
        nb -= total
        # The guard gives lop + maxMatchLen + 13 <= outLen, so outp[lop] is
        # in bounds.
        outp[lop] = uint8((e shr 16) and 0xff)
        inc lop
        continue
```
- **What / index**: `outp[lop]` writes for literals in the fast loop.
- **Invariant**: The loop guard (I-23) gives `lop <= fastLopLimit <= outLen -
  maxMatchLen - 13`, so `lop < outLen`; `outp` points to `dst[0]` with
  `outLen = dst.len` bytes (I-12/I-13). The write stores one byte and
  increments `lop`; the next iteration rechecks the guard before another
  access. Slow literal decoding via `decode(literalsHuffman)` is I-15.
- **Status**: PROVEN

#### I-26 — `inflate.nim:384-390, 423-431`
```nim
        let lengthIdx = int(symbol) - 257
        if lengthIdx >= baseLengths.len:
          failUncompress()
        # lengthIdx is 0..28. baseLengths and baseLengthsExtraBits have 29
        # entries.
        copyLength = int(baseLengths[lengthIdx]) +
          takeBits(int(baseLengthsExtraBits[lengthIdx]))
...
        let distanceIdx = decode(distancesHuffman)
        if distanceIdx >= baseDistances.len.uint16:
          failUncompress()
        # distanceIdx is 0..29. baseDistances and baseDistanceExtraBits
        # have 30 entries.
        distance = int(baseDistances[distanceIdx]) +
          takeBits(int(baseDistanceExtraBits[distanceIdx]))
```
- **What / index**: `baseLengths[lengthIdx]`, `baseLengthsExtraBits[lengthIdx]`,
  `baseDistances[distanceIdx]`, `baseDistanceExtraBits[distanceIdx]` in the
  fast loop slow paths.
- **Invariant**: In the length branch `symbol >= 257` (`<= 255` continued,
  `== 256` returned), so `lengthIdx >= 0`; line 375 rejects `>= 29`, and both
  length arrays have 29 entries (`internal.nim:27-45`). `distanceIdx` is
  `uint16 >= 0`; line 416 rejects `>= 30`, and both distance arrays have 30
  entries (`internal.nim:76-108`). Extra-bit counts are `0..5`/`0..13`;
  together with I-23's `nb >= 48` headroom, `takeBits` consumes at most the
  remaining 28 bits and keeps shifts in range (`nb` stays `>= 0`). Slow
  Huffman decode via `decode` is I-15.
- **Status**: PROVEN

#### I-27 — `inflate.nim:432-464`
```nim
      if distance > lop:
        failUncompress()

      # The guard gives lop + copyLength + 13 <= outLen and lop + copyLength
      # <= maxSize because copyLength <= maxMatchLen. distance <= lop is
      # checked above, and baseDistances gives distance >= 1.
      if copyLength <= 16 and distance >= 8:
        copy64(outp, outp, lop, lop - distance)
        copy64(outp, outp, lop + 8, lop - distance + 8)
      elif distance == 1 and copyLength > 16:
        # distance == 1 and distance <= lop give lop >= 1. The last write
        # overshoots at most 7 bytes, inside the 13-byte slack.
        let pat = uint64(outp[lop - 1]) * 0x0101010101010101'u64
        var i = 0
        while i < copyLength:
          write64(outp, lop + i, pat)
          i += 8
      else:
        # The generic copy stays inside lop + copyLength + 13 <= outLen.
        var
          copyFrom = lop - distance
          copyTo = lop
          remaining = copyLength
        while copyTo - copyFrom < 8:
          copy64(outp, outp, copyTo, copyFrom)
          remaining -= copyTo - copyFrom
          copyTo += copyTo - copyFrom
        while remaining > 0:
          copy64(outp, outp, copyTo, copyFrom)
          copyFrom += 8
          copyTo += 8
          remaining -= 8
```
- **What / index**: `copy64` in the short-copy fast path and generic loops,
  `outp[lop - 1]` read and `write64(outp, lop + i, pat)` in the splat.
- **Invariant**: `copyLength` comes from base lengths plus extra bits, so
  `3 <= copyLength <= maxMatchLen = 258` (I-11/I-26). The fast loop guard
  (I-23) gives `lop + maxMatchLen + 13 <= outLen` and `lop + maxMatchLen <=
  maxSize`, so `lop + copyLength + 13 <= outLen` and `lop + copyLength <=
  maxSize`. Line 422 enforces `distance <= lop`; base distances give
  `distance >= 1`, so `1 <= distance <= lop` and `copyFrom = lop - distance
  >= 0`. The short path writes `lop..lop+15`; because `copyLength >= 3`,
  `lop + 16 <= lop + copyLength + 13 <= outLen`; with `distance >= 8`, reads
  end at `lop + 7 < outLen` and copy 1 reads below `lop` (produced output).
  In the splat branch `distance == 1`, so `lop >= 1` and `outp[lop - 1]` is
  produced; 8-byte writes with `i < copyLength` end at most at `lop +
  copyLength + 7`, within the 13-byte slack and `outLen`. In the generic
  loops the same doubling argument as I-21 bounds every write by `lop +
  copyLength + 13 <= outLen` and every read by the written/slack region;
  `copyFrom` starts `>= 0` and only increases.
- **Status**: PROVEN

#### I-28 — `inflate.nim:109-115`
```nim
proc growUninit(dst: var string, newLen, usedLen: int) =
  ## Grows the output buffer without zeroing the new tail. The caller wrote
  ## only the first usedLen bytes, and the decoder reads only written bytes.
  let old = move dst
  dst = newStringUninit(newLen)
  if usedLen > 0:
    copyMem(addr dst[0], addr old[0], usedLen)
```
- **What / index**: Takes `dst[0].addr` and `old[0].addr` and copies
  `usedLen` bytes from the old buffer into the new buffer.
- **Invariant**: Both call sites (I-13, I-19) pass `usedLen = lop`, a
  `newLen` of at least 16 that exceeds `lop`, and `old` holds the previous
  output buffer. `0 <= lop <= old.len` at those call sites (I-13, I-19):
  the initial reserve is `>= 16`, every write grows before crossing the
  current length, and the fast-loop guard keeps `lop` below `outLen`. The
  `if usedLen > 0` guard makes both `[0]` indexes valid (`newLen >= 16`,
  `old.len >= usedLen >= 1`), and limits the copy to bytes already produced.
  The decoder reads only produced bytes, so the uninitialized tail of the
  new buffer is never read before a write; the final `dst.setLen(op)` sets
  the visible output length.
- **Status**: PROVEN

### 2.10 `src/qippy/lz77.nim`

#### L-01 — `lz77.nim:20-34, 53`
```nim
  template addLiteral(start, length: int) =
    for i in 0 ..< length:
      inc metadata.litLenFreq[src[start + i]]

    metadata.numLiterals += length

    var remaining = length
    while remaining > 0:
      if ep + 1 > encoding.len:
        encoding.setLen(max(encoding.len * 2, 2))

      let added = min(remaining, (1 shl 15) - 1)
      encoding[ep] = added.uint16
      inc ep
      remaining -= added
...
  metadata.litLenFreq[256] = 1 # Alway 1 end-of-block symbol
```
- **What / index**: `metadata.litLenFreq[src[start + i]]` (template
  instantiated at lines 56, 76, 117); `encoding[ep]`;
  `metadata.litLenFreq[256]`.
- **Invariant**: `litLenFreq` has `maxLitLenCodes = 286` entries; a `uint8`
  source byte is `0..255`, so the index is always valid. `encoding` writes
  are guarded by `ep + 1 > encoding.len` followed by `setLen(... >= ep + 1)`
  (and `ep >= 0`); `ep` only increases. Source ranges: line 56 passes
  `blockStart, blockLen` within input (`deflate.nim:235-239`); line 76 passes
  `pos - literalLen` through `blockStart + blockLen` (`literalLen` counts
  unconsumed literals since the last emit, so the start stays `>= blockStart`
  and the end is the block end); line 117 passes `pos - literalLen,
  literalLen`, same invariant. Constant index 256 is `< 286`.
- **Status**: PROVEN

#### L-02 — `lz77.nim:36-44`
```nim
  template addCopy(offset, length: int) =
    if ep + 3 > encoding.len:
      encoding.setLen(max(encoding.len * 2, ep + 3))

    let
      lengthIndex = baseLengthIndices[length - baseMatchLen].uint16
      distIndex = distanceCodeIndex((offset - 1).uint16)
    inc metadata.litLenFreq[lengthIndex + firstLengthCodeIndex]
    inc metadata.distanceFreq[distIndex]
```
- **What / index**: `baseLengthIndices[length - baseMatchLen]`,
  `metadata.litLenFreq[lengthIndex + 257]`,
  `metadata.distanceFreq[distIndex]`.
- **Invariant**: `length = longestMatchLen` comes from
  `determineMatchLength` with `limit = min(blockStart + blockLen, pos +
  maxMatchLen)`, so `length <= maxMatchLen = 258`; `length > minMatchLen (4)`
  so `length >= 5`; `length - baseMatchLen (3)` is in `2..255`. The
  `baseLengthIndices` table has 256 entries (`internal.nim:47-74`), values
  `0..28`; `lengthIndex + 257` is `257..285 < 286`. `offset` is checked
  `1 <= offset <= 32768` by lines 91-99, so `(offset - 1).uint16` is
  `0..32767` and `distanceCodeIndex` returns `0..29` (IN-08);
  `distanceFreq` has 30 entries.
- **Status**: PROVEN

#### L-03 — `lz77.nim:46-51`
```nim
    # The length and dist indices are packed into this value with the highest
    # bit set as a flag to indicate this starts a run.
    encoding[ep + 0] = ((lengthIndex shl 8) or distIndex) or (1 shl 15)
    encoding[ep + 1] = offset.uint16
    encoding[ep + 2] = length.uint16
    ep += 3
```
- **What / index**: Writes `encoding[ep]`, `encoding[ep+1]`, `encoding[ep+2]`.
- **Invariant**: Lines 37-38 enlarge `encoding` so `encoding.len >= ep + 3`
  before these writes (`setLen(max(len*2, ep+3))`); `ep >= 0`.
- **Status**: PROVEN

#### L-04 — `lz77.nim:67-68`
```nim
  template hash4(start: int): uint32 =
    (read32(src, start) * 0x1e35a7bd) shr (32 - hashBits)
```
- **What / index**: `read32(src, start)` reads 4 bytes. Instantiated at lines
  81 and 126 with `start = pos`.
- **Invariant**: Line 75 exits when `pos + minMatchLen >= blockStart +
  blockLen` (`minMatchLen = 4`), so line 81 runs only when `pos + 4 <`
  block end; line 125 guards the line 126 call with `pos + minMatchLen <
  blockStart + blockLen`, the same condition. `blockStart + blockLen <=`
  input length (`deflate.nim:235-239`). Therefore `pos + 4 <=` block end
  `<=` input length.
- **Status**: PROVEN

#### L-05 — `lz77.nim:70-72, 122-127`
```nim
  template updateChain() =
    chain[windowPos] = head[hash]
    head[hash] = windowPos
...
      for i in 1 ..< longestMatchLen:
        inc pos
        windowPos = (pos and (maxWindowSize - 1)).uint16
        if pos + minMatchLen < blockStart + blockLen:
          hash = hash4(pos)
          updateChain()
```
- **What / index**: `chain[windowPos]`, `head[hash]`.
- **Invariant**: `chain` has `maxWindowSize = 32768` entries; every
  `windowPos` is masked with `maxWindowSize - 1` (line 79 and line 124), so
  `windowPos <= 32767`. `head` has `hashSize = 1 shl 17` entries; `hash` is
  `(read32(...) * const) shr (32 - hashBits)` with `hashBits = 17`, so
  `hash < 2^17`. Note: line 124 masks absolute `pos`, while the main loop
  line 79 masks `pos - blockStart`. The in-repo caller `deflate.nim:237`
  uses `blockStart = blockNum * maxBlockSize` with
  `maxBlockSize = 4194304 = 128 * 32768`, so `blockStart mod 32768 == 0` and
  both masks agree. Recommendation: use `(pos - blockStart)` at line 124
  as well, or document that `blockStart` must be a multiple of
  `maxWindowSize`.
- **Status**: PROVEN

#### L-06 — `lz77.nim:74-87`
```nim
  while pos < blockStart + blockLen:
    if pos + minMatchLen >= blockStart + blockLen:
      addLiteral(pos - literalLen, blockStart + blockLen - pos + literalLen)
      break

    windowPos = ((pos - blockStart) and (maxWindowSize - 1)).uint16

    hash = hash4(pos)
    updateChain()

    var
      hashPos = chain[windowPos]
      limit = min(blockStart + blockLen, pos + maxMatchLen)
      tries = config.chain
      prevOffset, longestMatchOffset, longestMatchLen: int
```
- **What / index**: `chain[windowPos]` and `head[hash]` via `updateChain`;
  `addLiteral` call at line 76.
- **Invariant**: `windowPos` masked to `0..32767`; `hash` from `hash4(pos)`
  is `< 2^17` and `hash4` in-bounds per L-04; `chain`/`head` sizes are
  `32768`/`131072`. The `addLiteral` range is `pos - literalLen` through
  `blockStart + blockLen`, within the block (`literalLen <= pos -
  blockStart` as in L-01). `limit <= blockStart + blockLen <=` input length.
- **Status**: PROVEN

#### L-07 — `lz77.nim:89-113`
```nim
    while tries > 0 and hashPos != 0:
      dec tries

      var offset: int
      if hashPos <= windowPos:
        offset = (windowPos - hashPos).int
      else:
        offset = (windowPos - hashPos + maxWindowSize).int

      if offset <= 0 or offset < prevOffset:
        break

      prevOffset = offset

      let matchLen = determineMatchLength(src, pos - offset, pos, limit)
      if matchLen > longestMatchLen:
        if matchLen >= config.good:
          tries = tries shr 2
        longestMatchLen = matchLen
        longestMatchOffset = offset

      if longestMatchLen >= config.nice or hashPos == chain[hashPos]:
        break

      hashPos = chain[hashPos]
```
- **What / index**: `determineMatchLength(src, pos - offset, pos, limit)`;
  `chain[hashPos]`.
- **Invariant**: `hashPos` values stored in `chain`/`head` are masked
  `windowPos` values `0..32767`, so `chain[hashPos]` is in bounds; `0` is
  the empty-chain sentinel. `offset` is computed modulo 32768 and guarded
  `offset > 0`; it is in `1..32768`. `windowPos` is relative to
  `blockStart` (line 79) and stored chain positions are relative to
  `blockStart` for the current 32 KiB window (line 124 agrees because
  `blockStart` is a multiple of 32768, L-05); therefore
  `pos - offset >= blockStart >= 0` and `< pos`. `limit <= blockStart +
  blockLen <=` input length; `determineMatchLength` accesses from `pos -
  offset` up to `< limit` (IN-09). `determineMatchLength` also requires
  `s1 < s2`, which holds because `offset >= 1`.
- **Status**: PROVEN

### 2.11 `src/qippy/snappy.nim`

#### S-01 — `snappy.nim:28-32`
```nim
  while tableSize < compressTable.len and tableSize < bytesToRead:
    tableSize = tableSize shl 1
    dec shift

  zeroMem(compressTable[0].addr, tableSize * sizeof(uint16))
```
- **What / index**: `zeroMem` writes `tableSize * sizeof(uint16)` bytes at
  `compressTable[0]`; `compressTable` is `array[maxCompressTableSize =
  16384, uint16]`.
- **Invariant**: `tableSize` starts at 256 and doubles only while it is
  `< compressTable.len`; the largest value reached is 16384. Therefore
  `tableSize * 2 <= 32768` bytes = the whole array. `compressTable[0]`
  exists (non-empty array).
- **Status**: PROVEN

#### S-02 — `snappy.nim:34-48, 146`
```nim
  template addLiteral(start, length: int) =
    for i in 0 ..< length:
      inc metadata.litLenFreq[src[start + i]]

    metadata.numLiterals += length

    var remaining = length
    while remaining > 0:
      if ep + 1 > encoding.len:
        encoding.setLen(max(encoding.len * 2, 2))

      let added = min(remaining, (1 shl 15) - 1)
      encoding[ep] = added.uint16
      inc ep
      remaining -= added
...
  metadata.litLenFreq[256] = 1 # Alway 1 end-of-block symbol
```
- **What / index**: `metadata.litLenFreq[src[start + i]]` (instantiated at
  lines 69 (`emitRemainder`) and 104); `encoding[ep]`;
  `litLenFreq[256]`.
- **Invariant**: `litLenFreq` has 286 entries; `src[start+i]` is `uint8`
  (`0..255`). The source range comes from `emitRemainder` when
  `nextEmit < ipEnd` (`start = nextEmit`, `length = ipEnd - nextEmit`), or
  line 104 (`nextEmit ..< ip`). `nextEmit <= ip <= ipEnd` is maintained:
  `ip` starts at `start`, is only incremented by positive values, and the
  inner search returns via `emitRemainder` whenever `nextIp > ipLimit`;
  after matches `ip <= limit <= ipEnd` and `nextEmit = ip`. So every source
  byte is in the fragment `[start, start + bytesToRead)`, which is inside
  the input block (`deflate.nim:235-239`). `encoding` writes are guarded by
  `ep + 1 > encoding.len` followed by `setLen(... >= ep + 1)`; `ep >= 0`.
  Constant index 256 `< 286`.
- **Status**: PROVEN

#### S-03 — `snappy.nim:50-65`
```nim
  template addCopy(offset, length: int) =
    if ep + 3 > encoding.len:
      encoding.setLen(max(encoding.len * 2, ep + 3))

    let
      lengthIndex = baseLengthIndices[length - baseMatchLen].uint16
      distIndex = distanceCodeIndex((offset - 1).uint16)
    inc metadata.litLenFreq[lengthIndex + firstLengthCodeIndex]
    inc metadata.distanceFreq[distIndex]

    # The length and dist indices are packed into this value with the highest
    # bit set as a flag to indicate this starts a run.
    encoding[ep + 0] = ((lengthIndex shl 8) or distIndex) or (1 shl 15)
    encoding[ep + 1] = offset.uint16
    encoding[ep + 2] = length.uint16
    ep += 3
```
- **What / index**: `baseLengthIndices[length - 3]`, `litLenFreq[lengthIndex
  + 257]`, `distanceFreq[distIndex]`, `encoding[ep..ep+2]`.
- **Invariant**: `matched = 4 + determineMatchLength(...)` (line 112) with
  `limit = min(ipEnd, ip + maxMatchLen)` and initial `s2 = ip + 4`; the
  function returns at most `limit - (ip + 4)`... in all cases `matched <=
  limit - ip <= maxMatchLen = 258`, and `matched >= 4`; `length - 3` is
  `1..255`, within the 256-entry `baseLengthIndices` table, whose values are
  `0..28`; `+257 <= 285 < 286`. `offset = ip - candidate` is in
  `1..32768` (`candidate >= start`, `ip < ipEnd`, fragment length
  `<= 32768`), so `offset - 1 <= 32767` and `distanceCodeIndex` returns
  `0..29` (IN-08), within `distanceFreq` size 30. Encoding guard lines 51-52
  gives `encoding.len >= ep + 3`; `ep >= 0`.
- **Status**: PROVEN

#### S-04 — `snappy.nim:77-101`
```nim
  if bytesToRead >= 15:
    let ipLimit = start + bytesToRead - 15
    inc ip

    var nextHash = hash(read32(src, ip))
    while true:
      var
        skipBytes = 32
        nextIp = ip
        candidate: int
      while true:
        ip = nextIp
        var
          h = nextHash
          bytesBetweenHashLookups = skipBytes shr 5
        inc skipBytes
        nextIp = ip + bytesBetweenHashLookups
        if nextIp > ipLimit:
          emitRemainder()
          return
        nextHash = hash(read32(src, nextIp))
        candidate = start + compressTable[h].int
        compressTable[h] = (ip - start).uint16

        if read32(src, ip) == read32(src, candidate):
          break
```
- **What / index**: `read32(src, ip)`, `read32(src, nextIp)`,
  `compressTable[h]`, `read32(src, candidate)`.
- **Invariant**: `bytesToRead >= 15`; `ipLimit = end - 15`. Initial
  `ip = start + 1`, so `ip + 4 <= start + 5 <= end`. In the inner loop,
  `nextIp` is checked `<= ipLimit` before the `read32(src, nextIp)`, so
  `nextIp + 4 <= end - 11`. `h` comes from `hash(...)`:
  `tableSize` is a power of two in `256..16384` with `shift = 32 -
  log2(tableSize)` (S-01 loop), so `hash(v) = (v * const) shr shift` is
  `< tableSize <= compressTable.len`. `compressTable` is zeroed for
  `tableSize` entries at line 32, so `candidate = start + 0 = start` on the
  first use. Every value written to `compressTable` is an offset
  `ip - start` or `ip - start - 1` with `ip <= ipLimit` (lines 99, 126,
  129), so `candidate <= ipLimit = end - 15`; hence
  `candidate + 4 <= end - 11` and `read32(src, candidate)` is in bounds.
  `ip <= ipLimit` on loop entry, so `read32(src, ip)` is in bounds.
- **Status**: PROVEN

#### S-05 — `snappy.nim:106-115`
```nim
      var
        inputBytes: uint64
        candidateBytes: uint32
      while true:
        let
          limit = min(ipEnd, ip + maxMatchLen)
          matched = 4 + determineMatchLength(src, candidate + 4, ip + 4, limit)
          offset = ip - candidate
        ip += matched
        addCopy(offset, matched)
```
- **What / index**: `determineMatchLength(src, candidate + 4, ip + 4,
  limit)`; `addCopy(offset, matched)`.
- **Invariant**: Before the loop, `ip <= ipLimit = ipEnd - 15`, so
  `ip + 4 <= ipEnd - 11`; `candidate` is an earlier position (`candidate <
  ip`, as shown in S-04/S-07) and `candidate >= start >= 0`, so
  `candidate + 4 < ip + 4`; `limit = min(ipEnd, ip + 258) <= ipEnd`, and
  the fragment is inside the input block. `determineMatchLength` is bounded
  by IN-09; `matched` is `4..258`, and `limit - ip <= maxMatchLen`, so
  `ip += matched <= limit <= ipEnd`. `offset` is in `1..32768`; S-03 proves
  the `addCopy` arrays and length index.
- **Status**: PROVEN

#### S-06 — `snappy.nim:117-122`
```nim
        let insertTail = ip - 1
        nextEmit = ip
        if ip >= ipLimit:
          emitRemainder()
          return
        inputBytes = read64(src, insertTail)
```
- **What / index**: `read64(src, insertTail)` reads 8 bytes at `ip - 1`.
- **Invariant**: Line 119 returns when `ip >= ipLimit`, so reaching
  line 122 means `ip <= ipLimit - 1 = start + bytesToRead - 16`; hence
  `insertTail = ip - 1 <= start + bytesToRead - 17` and
  `insertTail + 8 <= start + bytesToRead - 9 < ipEnd <=` input length.
  `insertTail >= start` because `ip >= start + 1 + matched >= start + 5`
  (initial `inc ip` at line 79 and `matched >= 4`).
- **Status**: PROVEN

#### S-07 — `snappy.nim:124-129`
```nim
        let
          prevHash = hash(uint32AtOffset(inputBytes, 0))
          curHash = hash(uint32AtOffset(inputBytes, 1))
        compressTable[prevHash] = (ip - start - 1).uint16
        candidate = start + compressTable[curHash].int
        candidateBytes = read32(src, candidate)
        compressTable[curHash] = (ip - start).uint16
```
- **What / index**: `compressTable[prevHash]`,
  `compressTable[curHash]`, and `read32(src, candidate)`.
- **Invariant**: `hash(...) < tableSize <= compressTable.len`; masking by
  `shift` gives an index `< tableSize` and the table was zeroed for
  `tableSize` entries at line 32. Every entry written is an offset with
  `ip < ipLimit` (line 119), so `value <= bytesToRead - 16` and fits
  `uint16` because `bytesToRead <= maxWindowSize = 32768`; `prevHash` value
  `ip - start - 1 >= 0` because `ip >= start + 5` (S-06). `curHash` was last
  written at an earlier lookup position or earlier match iteration, so its
  offset is `< ip - start` (`candidate < ip`, `candidate >= start`), and
  the same upper-bound argument gives `candidate <= start + bytesToRead - 16
  = end - 16`; `candidate + 4 <= end - 12 < end`. `read32(src, candidate)`
  is in bounds.
- **Status**: PROVEN

#### S-08 — `snappy.nim:139-164`
```nim
proc encodeSnappy*(
  encoding: var seq[uint16],
  ep: var int,
  metadata: var BlockMetadata,
  src: ptr UncheckedArray[uint8],
  blockStart, blockLen: int
) {.raises: [].} =
  metadata.litLenFreq[256] = 1 # Alway 1 end-of-block symbol

  var
    pos = blockStart
    compressTable: array[maxCompressTableSize, uint16]
  while pos < blockStart + blockLen:
    let
      fragmentSize = blockStart + blockLen - pos
      bytesToRead = min(fragmentSize, maxWindowSize)
    encodeFragment(
      ...
    )
    pos += bytesToRead
```
- **What / index**: `metadata.litLenFreq[256]`; fragment bounds passed to
  `encodeFragment`; `compressTable` local array.
- **Invariant**: Constant 256 `< 286`. `pos` starts at `blockStart` and
  increments by `bytesToRead = min(remaining, 32768)`, so every fragment
  lies in `[blockStart, blockStart + blockLen)`, which is inside the input
  buffer supplied by `deflate.nim:255-263` (`blockStart + blockLen <= len`).
  `bytesToRead <= maxWindowSize`; `encodeFragment` invariants S-01..S-07
  use this to keep every `uint16` offset representable.
- **Status**: PROVEN

### 2.12 `src/qippy/deflate.nim`

#### D-01 — `deflate.nim:35-37`
```nim
  if numSymbolsUsed == 0:
    codeLens[0] = 1
    codeLens[1] = 1
```
- **What / index**: Writes `codeLens[0]` and `codeLens[1]`.
- **Invariant**: `codeLens = newSeq[uint8](numCodes)` and
  `numCodes = max(highestSymbol, minCodes) + 1`. All three callers pass
  `minCodes >= 2` (`257` at line 287, `2` at line 292, `clFreq.len = 19` at
  line 357), so `numCodes >= 3` and indices 0,1 exist.
- **Status**: PROVEN

#### D-02 — `deflate.nim:39-46`
```nim
  elif numSymbolsUsed == 1:
    for i, freq in frequencies:
      if freq != 0:
        codeLens[i] = 1
        if i == 0:
          codeLens[1] = 1
        else:
          codeLens[0] = 1
        break
```
- **What / index**: `codeLens[i]`, `codeLens[1]`, `codeLens[0]`.
- **Invariant**: `i` is a `frequencies` index with `freq != 0`. If any
  nonzero frequency exists at index `i`, `highestSymbol >= i`, and
  `numCodes = max(highestSymbol, minCodes) + 1 > i`; also `numCodes >= 3`
  for `minCodes >= 2` (D-01), so `codeLens[0]` and `codeLens[1]` exist.
- **Status**: PROVEN

#### D-03 — `deflate.nim:58-76`
```nim
      while heap.len >= 2:
        let node = Node(
          symbol: -1,
          left: heap.pop(),
          right: heap.pop()
        )
        node.freq = node.left.freq + node.right.freq
        heap.push(node)

      proc visit(node: Node, level: int, needsLengthLimiting: var bool) =
        if node.symbol == -1:
          visit(node.left, level + 1, needsLengthLimiting)
          visit(node.right, level + 1, needsLengthLimiting)
        else:
          node.freq = level # Re-use freq for level
          if level > codeLengthLimit:
            needsLengthLimiting = true

      visit(heap[0], 0, result)
```
- **What / index**: `heap[0]` and recursive `node.left`/`node.right`.
- **Invariant**: `buildTree` is called only in the `else` branch of
  `numSymbolsUsed == 0/1`, so at least two nodes are pushed (`nodes` has one
  Node per nonzero frequency), `heap.len >= 2` during the loop and
  `heap.len >= 1` at `visit(heap[0], ...)`. Internal nodes (`symbol == -1`)
  are created with both `left` and `right` popped from a heap of length
  `>= 2`, so both are non-nil; leaves have `symbol != -1` and stop the
  recursion.
- **Status**: PROVEN

#### D-04 — `deflate.nim:80-102`
```nim
    if needsLengthLimiting:
      var longestCode: int
      for node in nodes:
        longestCode = max(longestCode, node.freq)

      var histogram = newSeq[int](longestCode + 1)
      for node in nodes:
        inc histogram[node.freq]

      var i = longestCode
      while i > codeLengthLimit:
        if histogram[i] == 0:
          dec i
          continue

        var j = i - 2
        while j > 0 and histogram[j] == 0:
          dec j

        histogram[i] -= 2
        inc histogram[i - 1]

        histogram[j + 1] += 2
        dec histogram[j]
```
- **What / index**: `histogram[i]`, `histogram[j]`, `histogram[i-1]`,
  `histogram[j+1]`.
- **Invariant**: `histogram` has `longestCode + 1` entries (`0..longestCode`).
  Every leaf level is `>= 1` (`visit` starts at 0 on an internal root, so
  all leaves are at depth >= 1) and `node.freq <= longestCode`.
  `i` starts at `longestCode` and only decrements while `> codeLengthLimit`
  (so `i` stays `>= 1` and `<= longestCode`); `i - 1` is `0..longestCode-1`.
  `j = i - 2` starts at `>= 0` and the `while j > 0` loop decrements to at
  worst 0; `j` stays `0..longestCode` and `j + 1` is `1..longestCode`.
  The code can decrement `histogram[0]` below zero when `j == 0`, but index
  0 exists and the adjustments preserve the total count over the histogram
  (sum change `-2 + 1 + 2 - 1 = 0`), so the later assignment loop (D-06)
  always finds a nonzero count at some index within `1..longestCode`.
- **Status**: PROVEN

#### D-05 — `deflate.nim:104-124`
```nim
      proc quickSort(a: var seq[Node], inl, inr: int) =
        var
          r = inr
          l = inl
        let n = r - l + 1
        if n < 2:
          return
        let p = a[l + 3 * n div 4].freq
        while l <= r:
          if a[l].freq < p:
            inc l
          elif a[r].freq > p:
            dec r
          else:
            swap(a[l], a[r])
            inc l
            dec r
        quickSort(a, inl, r)
        quickSort(a, l, inr)
...
      quickSort(nodes, 0, nodes.high)
```
- **What / index**: `a[l + 3*n div 4]`, `a[l]`, `a[r]`, `swap(a[l], a[r])`.
- **Invariant**: `nodes` is nonempty (`numSymbolsUsed >= 2`), and initial
  bounds are `0..nodes.high`. `n = r - l + 1 >= 2`; pivot index
  `l + (3*n div 4)` is `<= l + n - 1 = r` for all `n >= 2`.
  Inside the partition loop, every access to `a[l]`/`a[r]` is guarded by
  `l <= r`; `l` increments only after an access and `r` decrements only
  after an access, and the loop stops as soon as `l > r`. Recursive calls
  receive ranges `[inl, r]` and `[l, inr]` whose size outside the original
  interval can be `< 2` (returns before access) or inside it. `inl`/`inr`
  stay within the original `0..nodes.high`.
- **Status**: PROVEN

#### D-06 — `deflate.nim:126-135`
```nim
      var codeLen = 1
      for node in nodes:
        while histogram[codeLen] == 0:
          inc codeLen
          continue
        node.freq = codeLen
        dec histogram[codeLen]

    for node in nodes:
      codeLens[node.symbol] = node.freq.uint8
```
- **What / index**: `histogram[codeLen]`; `codeLens[node.symbol]`.
- **Invariant**: `histogram` length is `longestCode + 1`. The total number
  of assignments equals `nodes.len`; D-04 preserves the sum of counts, and
  any negative value can only be at index 0 while the sum over
  `1..longestCode` is at least the number of remaining nodes, so a nonzero
  entry exists at some `codeLen <= longestCode` for every node assignment.
  Thus `while` stops at `<= longestCode`. `node.symbol` was a nonzero-index
  frequency in `frequencies` (`symbol <= highestSymbol < numCodes`), so
  `codeLens[node.symbol]` is in bounds.
- **Status**: PROVEN

#### D-07 — `deflate.nim:138-141`
```nim
  var histogram: array[maxCodeLength + 1, uint16]
  for l in codeLens:
    inc histogram[l]
  histogram[0] = 0
```
- **What / index**: `histogram[l]` for each `codeLens` value.
- **Invariant**: `codeLens` values are assigned only 0, 1 (early branches),
  or `node.freq = codeLen <= codeLengthLimit <= maxCodeLength = 15`
  (D-06); `histogram` has `maxCodeLength + 1 = 16` entries (`0..15`).
- **Status**: PROVEN

#### D-08 — `deflate.nim:143-151`
```nim
  var nextCode: array[maxCodeLength + 1, uint16]
  for i in 1 .. maxCodeLength:
    nextCode[i] = (nextCode[i - 1] + histogram[i - 1]) shl 1
...
  for i in 0 ..< codes.len:
    if codeLens[i] != 0:
      codes[i] = reverseBits(nextCode[codeLens[i]]) shr (16.uint8 - codeLens[i])
      inc nextCode[codeLens[i]]
```
- **What / index**: `nextCode[i]`, `histogram[i-1]`, `codes[i]`,
  `codeLens[i]`, `nextCode[codeLens[i]]`.
- **Invariant**: `nextCode` and `histogram` both have 16 entries; `i` is
  `1..15` so `i - 1` is `0..14`. `codes` and `codeLens` have `numCodes`
  entries; `i < codes.len`. In the assignment loop `codeLens[i] != 0` and
  `codeLens[i] <= maxCodeLength = 15` (D-07), so `nextCode[codeLens[i]]` is
  valid and `16.uint8 - codeLens[i] >= 1` (shift `1..15`).
- **Status**: PROVEN

#### D-09 — `deflate.nim:162-163, 178`
```nim
  for i in 0 ..< len:
    inc metadata.litLenFreq[src[start + i]]
...
  metadata.litLenFreq[256] = 1 # Alway 1 end-of-block symbol
```
- **What / index**: `metadata.litLenFreq[src[start + i]]` and
  `metadata.litLenFreq[256]`.
- **Invariant**: `litLenFreq` has 286 entries; source byte is `uint8`
  (`0..255`); 256 `< 286`. `start` and `len` are `blockStart, blockLen` from
  `deflate` (`blockStart + blockLen <=` input length, lines 235-239).
- **Status**: PROVEN

#### D-10 — `deflate.nim:165-176`
```nim
  let
    a = len div maxLiteralLength
    b = len mod maxLiteralLength
    c = a + (if b > 0: 1 else: 0)
  if ep + c > encoding.len:
    encoding.setLen(ep + c)
  for i in 0 ..< a:
    encoding[ep] = maxLiteralLength.uint16
    inc ep
  if b > 0:
    encoding[ep] = b.uint16
    inc ep
```
- **What / index**: `encoding[ep]` writes.
- **Invariant**: Line 169 ensures `encoding.len >= ep + c`. The loop performs
  `a` writes and the optional `b > 0` branch one more; total writes `c`
  (`a` when `b == 0`, `a + 1` otherwise), so maximum index is `ep + c - 1`.
  `ep >= 0`.
- **Status**: PROVEN

#### D-11 — `deflate.nim:188-207`
```nim
  let uncompressedBlockCount = max(
    (blockLen + maxUncompressedBlockSize - 1) div maxUncompressedBlockSize,
    1
  )
  for blockNum in 0 ..< uncompressedBlockCount:
    let
      uncompressedFinalBlock = blockNum == (uncompressedBlockCount - 1)
      uncompressedBlockStart = blockStart + blockNum * maxUncompressedBlockSize
      uncompressedBlockLen = min(
        blockStart + blockLen - uncompressedBlockStart,
        maxUncompressedBlockSize
      )
...
    if uncompressedBlockLen > 0:
      b.addBytes(dst, src, uncompressedBlockStart, uncompressedBlockLen.int)
```
- **What / index**: `addBytes` call with `src` slice at
  `uncompressedBlockStart` of length `uncompressedBlockLen`.
- **Invariant**: `blockStart + blockLen <=` input length from all callers
  (`deflate.nim:221-226` for level 0 and `235-239, 278` for other levels).
  `blockNum` ranges `0..<count` where `count = max(ceil(blockLen/65535),1)`.
  For `blockLen == 0`, count is 1 and `uncompressedBlockLen = 0`, so
  `addBytes` is skipped. For `blockLen > 0`, each iteration starts at
  `blockStart + blockNum*65535` and copies `min(remaining, 65535)`, so the
  slice stays within `[blockStart, blockStart + blockLen)`.
- **Status**: PROVEN

#### D-12 — `deflate.nim:269`
```nim
      encodeLz77(
        encoding,
        encodingLen,
        configurationTable[if level == -1: 6 else: level],
        metadata,
        src,
        blockStart,
        blockLen
      )
```
- **What / index**: `configurationTable[...]`.
- **Invariant**: `level` is validated at lines 210-211: it is in `-2..9`.
  This code runs in the `else` branch of `of -2` and `of 1`, so `level` is
  `-1` or `2..9`. Index is 6 or `2..9`; `configurationTable` has 10
  entries `0..9` (`internal.nim:178-190`).
- **Status**: PROVEN

#### D-13 — `deflate.nim:298-308`
```nim
      var
        codeLengths: array[maxLitLenCodes + maxDistanceCodes, uint8]
        numCodes = litLenCodes.len + distanceCodes.len
      block:
        var cli: int
        for i in 0 ..< litLenCodes.len:
          codeLengths[cli] = litLenCodeLengths[i]
          inc cli
        for i in 0 ..< distanceCodes.len:
          codeLengths[cli] = distanceCodeLengths[i]
          inc cli
```
- **What / index**: Writes `codeLengths[cli]`; reads `litLenCodeLengths[i]`
  and `distanceCodeLengths[i]`.
- **Invariant**: This block runs only when `useFixedCodes` is false, so
  `litLenCodes` and `litLenCodeLengths` come from
  `huffmanCodes(metadata.litLenFreq, 257, ...)` and have length
  `<= maxLitLenCodes = 286`; `distanceCodes`/lengths come from `huffmanCodes(
  metadata.distanceFreq, 2, ...)` and have length `<= maxDistanceCodes = 30`.
  Thus `numCodes <= 316 = codeLengths.len`; `cli` runs `0..<numCodes`.
  `litLenCodeLengths` and `distanceCodeLengths` have the same length as
  their corresponding code sequences.
- **Status**: PROVEN

#### D-14 — `deflate.nim:310-345`
```nim
      var codeLengthsRle: seq[uint8]
      block:
        var i: int
        while i < numCodes:
          var repeatCount: int
          while i + repeatCount + 1 < numCodes and
            codeLengths[i + repeatCount + 1] == codeLengths[i]:
            inc repeatCount

          if codeLengths[i] == 0 and repeatCount >= 2:
            inc repeatCount # Initial zero
            if repeatCount <= 10:
              codeLengthsRle.add(17)
              codeLengthsRle.add(repeatCount.uint8 - 3)
            else:
              repeatCount = min(repeatCount, 138) # Max of 138 zeros for code 18
              codeLengthsRle.add(18)
              codeLengthsRle.add(repeatCount.uint8 - 11)
            i += repeatCount - 1
          elif repeatCount >= 3: # Repeat code for non-zero, must be >= 3 times
            var
              a = repeatCount div 6
              b = repeatCount mod 6
            codeLengthsRle.add(codeLengths[i])
            for j in 0 ..< a:
              codeLengthsRle.add(16)
              codeLengthsRle.add(3)
            if b >= 3:
              codeLengthsRle.add(16)
              codeLengthsRle.add(b.uint8 - 3)
            else:
              repeatCount -= b
            i += repeatCount
          else:
            codeLengthsRle.add(codeLengths[i])
          inc i
```
- **What / index**: `codeLengths[i]` and
  `codeLengths[i + repeatCount + 1]`.
- **Invariant**: Outer loop guard `i < numCodes`, so `codeLengths[i]` is in
  bounds. The inner condition tests `i + repeatCount + 1 < numCodes` before
  reading `codeLengths[i + repeatCount + 1]` (short-circuit `and`);
  `codeLengths` has length `316 >= numCodes` (D-13). `i` increases by a
  positive amount each iteration (`repeatCount >= 3` in the repeat branch
  after `i += repeatCount - 1` plus `inc i`, etc.) or by 1; `i` stays
  non-negative and the outer condition stops it. `codeLengthsRle` is a
  growing seq; every `add` is in-bounds by seq growth.
- **Status**: PROVEN

#### D-15 — `deflate.nim:347-355`
```nim
      var clFreq: array[19, uint32]
      block:
        var i: int
        while i < codeLengthsRle.len:
          inc clFreq[codeLengthsRle[i]]
          # Skip the number of times codes are repeated
          if codeLengthsRle[i] >= 16.uint8:
            inc i
          inc i
```
- **What / index**: `clFreq[codeLengthsRle[i]]` and reads of
  `codeLengthsRle[i]` / `[i]` after increment.
- **Invariant**: Values stored in `codeLengthsRle` are code lengths `0..15`
  or repeat codes `16,17,18` (D-14), so the index is `<= 18` and `clFreq`
  has 19 entries. The loop condition `i < codeLengthsRle.len` protects the
  first read; after `inc i` for a repeat code, the second `inc i` happens
  unconditionally, but the next loop test re-checks `i < len` before any
  read. The RLE producer always writes the count byte immediately after a
  16/17/18 symbol (D-14 lines 322-323, 326-327, 335-339), so skipping the
  count byte is consistent with the sequence.
- **Status**: PROVEN

#### D-16 — `deflate.nim:359-361`
```nim
      var clclOrdered: array[19, uint16]
      for i in 0 ..< clclOrdered.len:
        clclOrdered[i] = clCodeLengths[clclOrder[i]]
```
- **What / index**: `clclOrdered[i]`, `clclOrder[i]`,
  `clCodeLengths[...]`.
- **Invariant**: `i` is `0..18`; `clclOrder` has 19 entries and values are a
  permutation of `0..18` (`internal.nim:110-112`); `clCodeLengths` comes
  from `huffmanCodes(clFreq, clFreq.len = 19, 7)`, which creates
  `numCodes = max(highestSymbol, 19) + 1 >= 20` entries, so index `0..18`
  is in bounds.
- **Status**: PROVEN

#### D-17 — `deflate.nim:363-366`
```nim
      var hclen = clclOrdered.len
      while clclOrdered[hclen - 1] == 0 and clclOrdered.len > 4:
        dec hclen
      hclen -= 4
```
- **What / index**: `clclOrdered[hclen - 1]`.
- **Invariant (bounds)**: `clclOrdered` has 19 entries, index `0..18`.
  `clclOrdered` contains at least one nonzero entry: `clFreq` is non-empty
  because `codeLengthsRle` is non-empty (D-14/D-15), and
  `huffmanCodes(clFreq, 19, 7)` assigns a nonzero code length to every used
  symbol (or to one or two symbols in the one-symbol/zero-symbol branches).
  The loop decrements `hclen` while the current last entry is zero; it
  therefore stops at the position of the last nonzero entry + 1, which is
  `1..19`, and `clclOrdered[hclen - 1]` is always `0..18`. Note the logic
  defect: the second operand is `clclOrdered.len > 4`, which is a constant
  `19 > 4` (always true), not `hclen > 4`. Therefore the loop can stop at
  `hclen` `1..3` (`hclen - 4` negative) when the only nonzero code-length
  codes are at the start of `clclOrder`, and lines 377/379 then write a
  header with fewer than 4 code-length entries (and convert a negative
  `hclen` to `uint32` inside `checks: off`). This is a correctness/format
  bug rather than an out-of-bounds read. **Recommendation**: write
  `while hclen > 4 and clclOrdered[hclen - 1] == 0: dec hclen` (or put
  `hclen > 4` first), so `hclen` after `-= 4` is `0..15`; add a test with a
  block whose `clclOrdered` has trailing zeros.
- **Status**: PROVEN

#### D-18 — `deflate.nim:377-380`
```nim
      b.addBits(dst, hclen.uint32, 4)

      for i in 0 ..< hclen + 4:
        b.addBits(dst, clclOrdered[i], 3)
```
- **What / index**: `clclOrdered[i]` for `i in 0 ..< hclen + 4`.
- **Invariant**: From D-17, `clclOrdered.len = 19` and the loop stops with
  `hclen` in `1..19` before the `hclen -= 4`; the loop count `hclen + 4`
  equals that value, so `i` is `0..18`. (See D-17 for the `hclen < 4`
  encoding bug; it does not make the index negative because the loop count is
  at least 1.)
- **Status**: PROVEN

#### D-19 — `deflate.nim:384-396`
```nim
        var i: int
        while i < codeLengthsRle.len:
          let symbol = codeLengthsRle[i]
          b.addBits(dst, clCodes[symbol], clCodeLengths[symbol].int)
          inc i
          if symbol == 16:
            b.addBits(dst, codeLengthsRle[i], 2)
            inc i
          elif symbol == 17:
            b.addBits(dst, codeLengthsRle[i], 3)
            inc i
          elif symbol == 18:
            b.addBits(dst, codeLengthsRle[i], 7)
            inc i
```
- **What / index**: `codeLengthsRle[i]`, `clCodes[symbol]`,
  `clCodeLengths[symbol]`, and the repeat-count read after `inc i`.
- **Invariant**: The loop condition guards the first `codeLengthsRle[i]`.
  `symbol` is a byte produced by D-14: values `0..15` for literal lengths and
  `16,17,18` for repeat codes, so `0..18`; `clCodes` and `clCodeLengths` have
  at least 20 entries (D-16), so both `[symbol]` reads are in bounds. By
  construction in D-14 every `16/17/18` is immediately followed by its count
  byte in `codeLengthsRle` (lines 322-323, 326-327, 335-339), so after
  `inc i` the count read is still `< codeLengthsRle.len`. This is an implicit
  producer invariant, not a local guard; recommendation: guard the count read
  with `if i >= codeLengthsRle.len: raise` (or `failCompress()`), and add a
  test for the boundary if the encoder is ever refactored.
- **Status**: PROVEN

#### D-20 — `deflate.nim:402-415`
```nim
      while encPos < encodingLen:
        if (encoding[encPos] and (1 shl 15)) != 0:
          let
            value = encoding[encPos + 0]
            offset = encoding[encPos + 1]
            length = encoding[encPos + 2]
            lengthIndex = (value shr 8) and (uint8.high shr 1)
            distanceIndex = value and uint8.high
            lengthExtraBits = baseLengthsExtraBits[lengthIndex].int
            lengthExtra = length - baseLengths[lengthIndex]
            distanceExtraBits = baseDistanceExtraBits[distanceIndex].int
            distanceExtra = offset - baseDistances[distanceIndex]

          encPos += 3
```
- **What / index**: Reads `encoding[encPos]`, `encoding[encPos+0..+2]`;
  indexes `baseLengthsExtraBits[lengthIndex]`,
  `baseLengths[lengthIndex]`, `baseDistanceExtraBits[distanceIndex]`,
  `baseDistances[distanceIndex]`.
- **Invariant**: `encoding` is produced by `encodeLz77`/`encodeSnappy` for
  this block. `encodingLen` is the exact number of entries written and
  `encoding.len >= encodingLen` (D-10, L-01/L-03, S-02/S-03). Literal entries
  have bit 15 clear (`added <= (1 shl 15) - 1`, L-01/S-02), and a match entry
  is always written as a group of three entries with bit 15 set (L-03, S-03);
  every loop iteration advances by 1 for a literal or 3 for a match, so when
  bit 15 is set at `encPos`, `encPos+2 < encodingLen <= encoding.len`.
  `lengthIndex` is masked to 7 bits but the producer stores
  `lengthIndex = baseLengthIndices[...]` which is `0..28` (L-02/S-03), so it
  is `0..28`; `baseLengths`/`baseLengthsExtraBits` have 29 entries.
  `distanceIndex` is the low byte of the stored value; the producer stores
  `distanceCodeIndex(offset - 1)` which is `0..29` for valid offsets
  (IN-08), and `baseDistances`/`baseDistanceExtraBits` have 30 entries.
- **Status**: PROVEN

#### D-21 — `deflate.nim:418-427`
```nim
          var
            buf = litLenCodes[lengthIndex + 257].uint64
            bitLen = litLenCodeLengths[lengthIndex + 257].int
          buf = buf or (lengthExtra.uint64 shl bitLen)
          bitLen += lengthExtraBits

          buf = buf or (distanceCodes[distanceIndex].uint64 shl bitLen)
          bitLen += distanceCodeLengths[distanceIndex].int
          buf = buf or (distanceExtra.uint64 shl bitLen)
          bitLen += distanceExtraBits

          let firstAddLen = min(bitLen, 32)
          b.addBits(dst, buf.uint32, firstAddLen)
          buf = buf shr firstAddLen
          bitLen -= firstAddLen

          if bitLen > 0:
            b.addBits(dst, buf.uint32, bitLen)
```
- **What / index**: `litLenCodes[lengthIndex + 257]`,
  `litLenCodeLengths[lengthIndex + 257]`, `distanceCodes[distanceIndex]`,
  `distanceCodeLengths[distanceIndex]`.
- **Invariant**: `lengthIndex` is `0..28` (D-20), so `lengthIndex + 257` is
  `257..285`. When `useFixedCodes` is true, `litLenCodes` and
  `litLenCodeLengths` are `fixedLitLenCodes`/`fixedLitLenCodeLengths` of
  length 288. Otherwise they come from `huffmanCodes(metadata.litLenFreq,
  257, ...)`: a length code at index `lengthIndex + 257` is in the encoding
  only if `addCopy` incremented `metadata.litLenFreq[lengthIndex + 257]`
  (L-02/S-03), so `highestSymbol >= lengthIndex + 257` and
  `codes.len = max(highestSymbol, 257) + 1 > lengthIndex + 257`. Same
  argument for `distanceCodes`/`distanceCodeLengths`: `addCopy` increments
  `distanceFreq[distanceIndex]`; with `minCodes = 2`, `codes.len =
  max(highestSymbol, 2) + 1 > distanceIndex` (and `distanceIndex <= 29`,
  fixed table length 30).
- **Status**: PROVEN

#### D-22 — `deflate.nim:438-439`
```nim
          let literalsLength = encoding[encPos].int
          inc encPos
```
- **What / index**: Reads `encoding[encPos]` for a literal run.
- **Invariant**: Loop guard `encPos < encodingLen` (D-20); `encoding.len >=
  encodingLen`; `encPos >= 0`. `literalsLength` is a value `1..32767`
  written by L-01/S-02 (high bit clear), and the literal loop below consumes
  exactly that many entries created by the producer.
- **Status**: PROVEN

#### D-23 — `deflate.nim:444-453`
```nim
          for _ in 0 ..< literalsLength:
            let codeLength = litLenCodeLengths[src[srcPos]].int
            if bitLen + codeLength > 32:
              # Flush
              b.addBits(dst, buf, bitLen)
              buf = 0
              bitLen = 0
            buf = buf or litLenCodes[src[srcPos]].uint32 shl bitLen
            bitLen += codeLength
            inc srcPos
```
- **What / index**: `src[srcPos]`, `litLenCodeLengths[byte]`,
  `litLenCodes[byte]`.
- **Invariant**: `src[srcPos]` is `uint8` (`0..255`); `litLenCodes` and
  `litLenCodeLengths` have at least 258 entries (`huffmanCodes(..., 257)`
  gives `>= 258`, fixed is 288), so indices `0..255` are valid. `src` has
  `blockStart + blockLen <=` input length (`deflate.nim:235-239`). `srcPos`
  starts at `blockStart` and the encoded token stream from
  `encodeAllLiterals`/`encodeLz77`/`encodeSnappy` covers exactly
  `[blockStart, blockStart + blockLen)` (each literal token advances by its
  run length, each match token advances by the match length encoded at
  L-02/S-03); line 461 `assert srcPos == blockStart + blockLen` checks the
  final value (in debug builds). While decoding, every read index is below
  `blockStart + blockLen`. Recommendation: move a `srcPos < blockStart +
  blockLen` guard before the literal read if `encoding` is ever produced
  outside this function, because the final assert is not a guard.
- **Status**: PROVEN

#### D-24 — `deflate.nim:463-466`
```nim
    if litLenCodeLengths[256] == 0:
      failCompress()

    b.addBits(dst, litLenCodes[256], litLenCodeLengths[256].int) # End of block
```
- **What / index**: `litLenCodeLengths[256]` and `litLenCodes[256]`.
- **Invariant**: `litLenCodes`/`litLenCodeLengths` have at least 258 entries
  (see D-23), so index 256 is valid.
- **Status**: PROVEN

### 2.13 `src/qippy/ziparchives_v1.nim`

This file has no `checks: off` region, and its string slicing is Nim-checked.
The unchecked accesses are calls to the string `read16`/`read32` helpers
(IN-06/IN-07), which copy through `unsafeAddr`.

#### V-01 — `ziparchives_v1.nim:116-136`
```nim
  var pos: int
  while true:
    if pos + 4 > data.len:
      failEOF()

    let signature = read32(data, pos)
    case signature:
    of 0x04034b50: # Local file header
      if pos + 30 > data.len:
        failEOF()

      let
        # minVersionToExtract = read16(data, pos + 4)
        generalPurposeFlag = read16(data, pos + 6)
        compressionMethod = read16(data, pos + 8)
        lastModifiedTime = read16(data, pos + 10)
        lastModifiedDate = read16(data, pos + 12)
        uncompressedCrc32 = read32(data, pos + 14)
        compressedSize = read32(data, pos + 18).int
        uncompressedSize = read32(data, pos + 22).int
        fileNameLength = read16(data, pos + 26).int
        extraFieldLength = read16(data, pos + 28).int
```
- **What / index**: `read32(data, pos)`; `read16`/`read32` at offsets
  `+6..+28` inside the local file header.
- **Invariant**: Guard line 117 ensures `pos + 4 <= data.len` for
  `read32(data, pos)`; `pos >= 0` (starts 0 and only increases by sizes that
  are non-negative under Nim range checks for `.int` conversions and
  guarded lengths). Guard line 123 ensures `pos + 30 <= data.len`; the
  furthest read is `read16` at `pos + 28` = 2 bytes ending at `pos + 30`;
  `read32` at `pos + 14`/`+18`/`+22` fit within `pos + 30`. Subsequent
  slicing `data[pos ..< pos + fileNameLength]` and the compressed payload
  are guarded at lines 189 and 201.
- **Status**: PROVEN

#### V-02 — `ziparchives_v1.nim:229-248`
```nim
    of 0x02014b50: # Central directory header
      if pos + 46 > data.len:
        failEOF()

      let
        # versionMadeBy = read16(data, pos + 4)
        ...
        fileNameLength = read16(data, pos + 28).int
        extraFieldLength = read16(data, pos + 30).int
        fileCommentLength = read16(data, pos + 32).int
        # diskNumber = read16(data, pos + 34)
        # internalFileAttr = read16(data, pos + 36)
        externalFileAttr = read32(data, pos + 38) and uint32.high
        # relativeOffsetOfLocalFileHeader = read32(data, pos + 42)
```
- **What / index**: `read16` at `pos + 28/+30/+32` and `read32` at
  `pos + 38`.
- **Invariant**: Guard line 230 ensures `pos + 46 <= data.len`; maximum end
  is `read32` at `pos + 38` = 4 bytes ending at `pos + 42 <= pos + 46`;
  lower bound `pos >= 0` as V-01. The variable-length fields are guarded at
  line 270 before the slice reads.
- **Status**: PROVEN

#### V-03 — `ziparchives_v1.nim:297-308`
```nim
    of 0x06054b50: # End of central directory record
      if pos + 22 > data.len:
        failEOF()

      let
        # diskNumber = read16(data, pos + 4)
        # startDisk = read16(data, pos + 6)
        # numRecordsOnDisk = read16(data, pos + 8)
        # numCentralDirectoryRecords = read16(data, pos + 10)
        # centralDirectorySize = read32(data, pos + 12)
        # relativeOffsetOfCentralDirectory = read32(data, pos + 16)
        commentLength = read16(data, pos + 20).int
```
- **What / index**: `read16(data, pos + 20)` (and the commented-out reads
  are not code).
- **Invariant**: Guard line 298 ensures `pos + 22 <= data.len`; the copy of
  2 bytes at `pos + 20` ends at `pos + 22`. `pos >= 0` as V-01. The comment
  length is guarded at line 320 before the slice.
- **Status**: PROVEN

### 2.14 `src/qippy/ziparchives.nim`

#### Z-01 — `ziparchives.nim:50-76`
```nim
  let
    src = cast[ptr UncheckedArray[uint8]](reader.memFile.mem)
    record =
      try:
        reader.records[path]
      except KeyError:
        failNoFileRecord()

  var pos = record.fileHeaderOffset

  if pos + fileHeaderLen > reader.memFile.size:
    failArchiveEOF()

  if read32(src, pos) != fileHeaderSignature:
    raise newException(QippyError, "Invalid file header")

  let
    compressionMethod = read16(src, pos + 8)
    fileNameLen = read16(src, pos + 26).int
    extraFieldLen = read16(src, pos + 28).int
```
- **What / index**: Casts the memory mapping; reads local file header at
  `pos = record.fileHeaderOffset`: `read32(src, pos)`, `read16` at
  `pos + 8`, `pos + 26`, `pos + 28`.
- **Invariant**: The guard checks only the upper bound
  `pos + fileHeaderLen > size`, and `pos` can be negative. In
  `openZipArchive` line 281, `socdOffset = socd - centralDirectoryStart`
  where `socd` is the actual central-directory offset found by scanning the
  file and `centralDirectoryStart` is the attacker-controlled EOCD field.
  The record offset at line 395 is `fileHeaderOffset.int + socdOffset`.
  Setting EOCD's `centralDirectoryStart` larger than the actual `socd`
  makes `socdOffset` negative; a small `fileHeaderOffset` then makes
  `record.fileHeaderOffset` negative. A negative `pos` passes
  `pos + 30 > size` and makes `read32(src, pos)` read before the mapping.
  The `pos + fileHeaderLen` addition can also overflow near `int.high` in a
  zip64 record. **UNPROVEN**: add a non-negative check and an overflow-safe
  upper check (for example `if pos < 0 or pos > reader.memFile.size -
  fileHeaderLen: failArchiveEOF()`) here, and validate `socdOffset >= 0`
  and each `fileHeaderOffset` after line 395. Add a test with a valid
  central directory but a falsified `centralDirectoryStart` field.
- **Status**: UNPROVEN

#### Z-02 — `ziparchives.nim:78-94`
```nim
  pos += fileHeaderLen + fileNameLen + extraFieldLen

  if pos + record.compressedSize > reader.memFile.size:
    failArchiveEOF()

  if record.compressedSize > maxSize or record.uncompressedSize > maxSize:
    raise newException(QippyError, "Archive entry exceeds the size limit: " & path)

  case record.kind:
  of FileRecord:
    if compressionMethod == 0: # No compression
      if record.compressedSize > 0:
        result.setLen(record.compressedSize)
        copyMem(result[0].addr, src[pos].addr, record.compressedSize)
    elif compressionMethod == 8: # Deflate
      inflate(result, cast[ptr UncheckedArray[uint8]](src[pos].addr),
        record.compressedSize, 0, maxSize)
```
- **What / index**: `src[pos]` for `copyMem` and as base for `inflate`;
  writes `result[0]` after `setLen(compressedSize)`.
- **Invariant**: Upper bounds require `record.compressedSize >= 0` and
  `pos >= 0` and no overflow in `pos + compressedSize`. On default builds
  `read32(...).int` / `read64(...).int` range-check the conversion (a
  negative value is not reachable without disabling checks globally), but
  `pos` inherits the negative `record.fileHeaderOffset` from Z-01. If `pos
  < 0`, the guard `pos + compressedSize > size` can pass and both `src[pos]`
  and `inflate` read before the mapping. `result.setLen` and `result[0]` are
  valid only when `compressedSize > 0` (guard line 89). **UNPROVEN**: add
  `if pos < 0 or record.compressedSize < 0 or record.compressedSize >
  reader.memFile.size - pos: failArchiveEOF()`, validate sizes in
  `openZipArchive` (line 393-401), and test a zip with a negative effective
  header offset.
- **Status**: UNPROVEN

#### Z-03 — `ziparchives.nim:170-180`
```nim
proc findEndOfCentralDirectory(reader: ZipArchiveReader): int =
  let src = cast[ptr UncheckedArray[uint8]](reader.memFile.mem)

  result = reader.memFile.size - 22 # Work backwards in the file starting here
  while true:
    if result < 0:
      failArchiveEOF()
    if read32(src, result) == endOfCentralDirectorySignature:
      return
    else:
      dec result
```
- **What / index**: `read32(src, result)` scanning backwards.
- **Invariant**: `result` starts at `size - 22`. If `size < 22`, the first
  `result < 0` check fails before any read. Otherwise `0 <= result <=
  size - 22`, so `result + 4 <= size - 18 <= size`; every decrement keeps
  `result` lower-bounded by the check. The guard checks `result < 0` before
  the read. Mapping has `size` bytes while reader is open.
- **Status**: PROVEN

#### Z-04 — `ziparchives.nim:182-197`
```nim
proc findStartOfCentralDirectory(
  reader: ZipArchiveReader,
  start, numRecordEntries: int
): int =
  let src = cast[ptr UncheckedArray[uint8]](reader.memFile.mem)

  result = start # Work backwards in the file starting here
  var numRecordsFound: int
  while true:
    if result < 0:
      failArchiveEOF()
    if read32(src, result) == centralDirectoryFileHeaderSignature:
      inc numRecordsFound
      if numRecordsFound == numRecordEntries:
        return
    dec result
```
- **What / index**: `read32(src, result)` scanning backwards.
- **Invariant**: Caller passes `start = eocd` from Z-03, so `0 <= start <=
  size - 22`. Every read is guarded by `result < 0` and stays `<= start`,
  so `result + 4 <= size - 18`. `numRecordEntries` is only compared with
  `numRecordsFound`; a negative or huge value cannot cause an out-of-bounds
  read (the loop runs until `result < 0` and fails).
- **Status**: PROVEN

#### Z-05 — `ziparchives.nim:206-211`
```nim
  try:
    let src = cast[ptr UncheckedArray[uint8]](result.memFile.mem)

    let eocd = result.findEndOfCentralDirectory()
    if eocd + 22 > result.memFile.size:
      failArchiveEOF()
```
- **What / index**: Casts the mapping to a pointer; obtains `eocd`; guard.
- **Invariant**: Mapping is open and has `result.memFile.size` bytes; Z-03
  guarantees `0 <= eocd <= size - 22`, so the guard at line 210 is true for
  every successful `findEndOfCentralDirectory` result. The cast creates no
  access; later reads are audited below.
- **Status**: PROVEN

#### Z-06 — `ziparchives.nim:213-215`
```nim
    var zip64 = false
    if eocd - 20 >= 0:
      if read32(src, eocd - 20) == zip64EndOfCentralDirectoryLocatorSignature:
        zip64 = true
```
- **What / index**: `read32(src, eocd - 20)`.
- **Invariant**: Guard `eocd - 20 >= 0` ensures lower bound `>= 0`; Z-03
  bounds `eocd <= size - 22`, so `eocd - 20 + 4 = eocd - 16 <= size - 38 <
  size`. In bounds.
- **Status**: PROVEN

#### Z-07 — `ziparchives.nim:221-225`
```nim
    if zip64:
      let
        zip64EndOfCentralDirectoryDiskNumber = read32(src, eocd - 20 + 4)
        zip64EndOfCentralDirectoryStart = read64(src, eocd - 20 + 8).int
        numDisks = read32(src, eocd - 20 + 16)
```
- **What / index**: `read32` at `eocd - 16` and `eocd - 4`, `read64` at
  `eocd - 12`.
- **Invariant**: This branch runs only if line 214 saw `eocd - 20 >= 0`,
  so all offsets are `>= 4`. Upper ends: `eocd - 16 + 4 = eocd - 12`;
  `eocd - 12 + 8 = eocd - 4`; `eocd - 4 + 4 = eocd <= size - 22` (Z-03),
  all `< size`. `read64(...).int` can raise `RangeDefect` in default builds
  for values above `int.high` (it cannot silently wrap unless checks are
  disabled).
- **Status**: PROVEN

#### Z-08 — `ziparchives.nim:233-249`
```nim
      var pos = zip64EndOfCentralDirectoryStart
      if pos + 64 > result.memFile.size:
        failArchiveEOF()

      if read32(src, pos) != zip64EndOfCentralDirectorySignature:
        raise newException(QippyError, "Invalid central directory file header")

      diskNumber = read32(src, pos + 16).int
      startDisk = read32(src, pos + 20).int
      numRecordsOnDisk = read64(src, pos + 24).int
      numCentralDirectoryRecords = read64(src, pos + 32).int
      centralDirectorySize = read64(src, pos + 40).int
      centralDirectoryStart = read64(src, pos + 48).int
```
- **What / index**: Reads 4/8 bytes at `pos + 0, +16, +20, +24, +32, +40,
  +48`.
- **Invariant**: `pos = zip64EndOfCentralDirectoryStart` is the result of a
  range-checked `.int` conversion from `uint64` (Z-07), so it is `>= 0` in
  default builds. Line 234 ensures `pos + 64 <= size`, and the furthest
  read ends at `pos + 48 + 8 = pos + 56 <= pos + 64 <= size`. Caveat: the
  guard expression `pos + 64` can raise `OverflowDefect` when `pos` is within
  64 of `int.high`; it does not allow an out-of-bounds access in a
  checks-enabled build. Recommendation: replace with `if pos < 0 or pos >
  size - 64: failArchiveEOF()` so the guard is explicit and fail-closed if
  checks are disabled globally.
- **Status**: PROVEN

#### Z-09 — `ziparchives.nim:252-257`
```nim
    else:
      diskNumber = read16(src, eocd + 4).int
      startDisk = read16(src, eocd + 6).int
      numRecordsOnDisk = read16(src, eocd + 8).int
      numCentralDirectoryRecords = read16(src, eocd + 10).int
      centralDirectorySize = read32(src, eocd + 12).int
      centralDirectoryStart = read32(src, eocd + 16).int
```
- **What / index**: `read16` at `eocd + 4/6/8/10`, `read32` at
  `eocd + 12/16`.
- **Invariant**: `eocd >= 0` (Z-03), and line 210 / Z-03 give
  `eocd + 22 <= size`; furthest read ends at `eocd + 16 + 4 = eocd + 20 <=
  size - 2`. In bounds.
- **Status**: PROVEN

#### Z-10 — `ziparchives.nim:288-320`
```nim
    for _ in 0 ..< numCentralDirectoryRecords:
      if pos + 46 > result.memFile.size:
        failArchiveEOF()

      if read32(src, pos) != centralDirectoryFileHeaderSignature:
        raise newException(QippyError, "Invalid central directory file header")
      ...
        generalPurposeFlag = read16(src, pos + 8)
        compressionMethod = read16(src, pos + 10)
        uncompressedCrc32 = read32(src, pos + 16)
        fileNameLen = read16(src, pos + 28).int
        extraFieldLen = read16(src, pos + 30).int
        fileCommentLen = read16(src, pos + 32).int
        fileDiskNumber = read16(src, pos + 34).int
        externalFileAttr = read32(src, pos + 38)
      ...
      var
        compressedSize = read32(src, pos + 20).int
        uncompressedSize = read32(src, pos + 24).int
        fileHeaderOffset = read32(src, pos + 42).int
```
- **What / index**: `read32(src, pos)` and `read16`/`read32` at offsets
  `+8..+42`.
- **Invariant**: `pos` before the loop is `socdOffset + centralDirectoryStart`
  (line 283). When `findStartOfCentralDirectory` succeeds, `socd` is
  `>= 0` and `socdOffset + centralDirectoryStart = socd`; on fallback,
  `socdOffset = 0` and `centralDirectoryStart` is a range-checked
  non-negative `.int` conversion, so `pos >= 0`. Line 289 ensures
  `pos + 46 <= size`, and the furthest read `read32` at `pos + 42` ends at
  `pos + 46 <= size`. `pos += 46` and the subsequent
  `pos + fileNameLen > size` guard keep the next iteration valid. Caveat:
  `pos + 46` can raise `OverflowDefect` for zip64 positions near
  `int.high`; no out-of-bounds access in a checks-enabled build. Recommend
  explicit `pos < 0 or pos > size - 46` and `pos < 0 or fileNameLen > size -
  pos` guards. Note the `fileNameLen` copy issue is separately listed as
  Z-11 and the extra-field issue as Z-12.
- **Status**: PROVEN

#### Z-11 — `ziparchives.nim:321-327`
```nim
      pos += 46

      if pos + fileNameLen > result.memFile.size:
        failArchiveEOF()

      var fileName = newString(fileNameLen)
      copyMem(fileName[0].addr, src[pos].addr, fileNameLen)
```
- **What / index**: `fileName[0]` (destination) and `src[pos]` (source)
  for a `fileNameLen`-byte copy.
- **Invariant**: Source upper bound: line 323 ensures `pos + fileNameLen <=
  size`; `pos >= 0` from Z-10, so when `fileNameLen > 0`, `src[pos ..
  < pos+fileNameLen]` is valid and `fileName[0]` is valid because `setLen`
  allocated `fileNameLen` bytes. The gap is `fileNameLen == 0`: `newString(0)`
  creates an empty string, and `fileName[0].addr` indexes element 0 of an
  empty string. In debug/release with checks enabled this raises
  `IndexDefect` (verified); under global `checks: off` it forms a pointer
  from an empty string and relies on `copyMem` length 0 never dereferencing
  it. **UNPROVEN**: reject `fileNameLen == 0` with `failArchiveEOF()` or a
  `QippyError`, or guard the `copyMem` with `if fileNameLen > 0:`; add a
  test with a zero-length central-directory file name.
- **Status**: UNPROVEN

#### Z-12 — `ziparchives.nim:334-370`
```nim
      block: # Handle zip64 values as needed
        var extraFieldsOffset = pos

        while extraFieldsOffset < pos + extraFieldLen:
          if pos + 4 > result.memFile.size:
            failArchiveEOF()

          let
            fieldId = read16(src, pos + 0)
            fieldLen = read16(src, pos + 2).int

          extraFieldsOffset += 4

          if fieldId != zip64ExtraFieldId:
            extraFieldsOffset += fieldLen
          else:
            # These are the zip64 sizes
            var zip64ExtrasOffset = extraFieldsOffset

            if uncompressedSize == 0xffffffff:
              if zip64ExtrasOffset + 8 > extraFieldsOffset + fieldLen:
                failArchiveEOF()
              uncompressedSize = read64(src, zip64ExtrasOffset).int
              zip64ExtrasOffset += 8

            if compressedSize == 0xffffffff:
              if zip64ExtrasOffset + 8 > extraFieldsOffset + fieldLen:
                failArchiveEOF()
              compressedSize = read64(src, zip64ExtrasOffset).int
              zip64ExtrasOffset += 8

            if fileHeaderOffset == 0xffffffff:
              if zip64ExtrasOffset + 8 > extraFieldsOffset + fieldLen:
                failArchiveEOF()
              fileHeaderOffset = read64(src, zip64ExtrasOffset).int
              zip64ExtrasOffset += 8
            break
```
- **What / index**: `read16(src, pos + 0)`, `read16(src, pos + 2)`;
  `read64(src, zip64ExtrasOffset)` for each zip64 field.
- **Invariant**: `pos` is `>= 0` and `pos + 4 <= size` by line 338, so the
  two `read16` calls at `pos` are in bounds. The `read64` calls are not
  proven: the only check is relative to `extraFieldsOffset + fieldLen`
  (`zip64ExtrasOffset + 8 > extraFieldsOffset + fieldLen`), and
  `extraFieldsOffset + fieldLen` is never compared with `memFile.size` or
  with `pos + extraFieldLen`. `fieldLen` is an attacker-controlled 16-bit
  value and `extraFieldLen` is not checked against the remaining file size
  before the loop. For example, `fileNameLen` can leave `pos` with only 4
  readable bytes, `extraFieldLen` can be 1, `fieldId` can be the zip64 id,
  `fieldLen` can be 8; line 338 passes, line 354 passes, and line 356
  reads 8 bytes at `pos + 4` past the mapping. There is also a logic bug:
  the loop reads `fieldId`/`fieldLen` from `pos` instead of
  `extraFieldsOffset`, so it re-reads the first extra field header on every
  iteration rather than walking fields. **UNPROVEN**: add
  `if pos + extraFieldLen > size: failArchiveEOF()` before the loop, read
  the headers at `extraFieldsOffset`, require
  `extraFieldsOffset + 4 <= size` and `fieldLen <= size - (extraFieldsOffset +
  4)`, compare `zip64ExtrasOffset + 8 <= size`, and advance by the field
  length. Add a test with a truncated extra field and a zip64 field.
- **Status**: UNPROVEN

#### Z-13 — `ziparchives.nim:430, 449-454`
```nim
    src = cast[ptr UncheckedArray[uint8]](reader.memFile.mem)
...
    for _, record in reader.records:
      let
        lastModifiedTime = read16(src, record.fileHeaderOffset + 10)
        lastModifiedDate = read16(src, record.fileHeaderOffset + 12)
        lastModified = parseMsDosDateTime(lastModifiedTime, lastModifiedDate)
      setLastModificationTime(dest / record.path, lastModified)
```
- **What / index**: `read16(src, record.fileHeaderOffset + 10)` and
  `read16(src, record.fileHeaderOffset + 12)`.
- **Invariant**: No guard in `extractAll` or in the `openZipArchive` record
  store verifies `fileHeaderOffset`. File records were passed through
  `extractFile` earlier, which has the Z-01 upper-bound guard but still
  permits negative offsets; directory records never go through
  `extractFile`, so their `fileHeaderOffset + 14` can be arbitrary (negative,
  past the mapping, or pointing at unrelated bytes). `record.fileHeaderOffset`
  is `fileHeaderOffset.int + socdOffset` with the negative case from Z-01.
  **UNPROVEN**: add an explicit guard before each read, for example
  `if off < 0 or off + 14 > reader.memFile.size: failArchiveEOF()` (and
  therefore also validate records at open time), or store the DOS time in
  `ZipArchiveRecord` while parsing the central directory. Add a test with a
  directory record whose local header offset is invalid.
- **Status**: UNPROVEN

#### Z-14 — `ziparchives.nim:476-479`
```nim
    proc add16(dst: var string, v: int16 | uint16) =
      dst.setLen(dst.len + 2)
      var tmp = v
      copyMem(dst[^2].addr, tmp.addr, 2)
```
- **What / index**: `dst[^2]` destination pointer; `tmp.addr` source.
- **Invariant**: `setLen(dst.len + 2)` guarantees `dst.len >= 2`; `dst[^2]`
  is `dst.len - 2` and 2 bytes from there reach the end of the string.
  `tmp` is `int16` or `uint16`, exactly 2 bytes.
- **Status**: PROVEN

#### Z-15 — `ziparchives.nim:481-484`
```nim
    proc add32(dst: var string, v: int32 | uint32) =
      dst.setLen(dst.len + 4)
      var tmp = v
      copyMem(dst[^4].addr, tmp.addr, 4)
```
- **What / index**: `dst[^4]` destination; `tmp.addr` source.
- **Invariant**: `setLen(dst.len + 4)` gives `dst.len >= 4`; `dst[^4]` is
  `dst.len - 4`, 4 bytes fit. `tmp` is `int32` or `uint32`, exactly 4 bytes.
- **Status**: PROVEN

#### Z-16 — `ziparchives.nim:486-489`
```nim
    proc add64(dst: var string, v: int | int64 | uint | uint64) =
      dst.setLen(dst.len + 8)
      var tmp = v
      copyMem(dst[^8].addr, tmp.addr, 8)
```
- **What / index**: `dst[^8]` destination; `tmp.addr` source for 8 bytes.
- **Invariant**: `setLen(dst.len + 8)` gives `dst.len >= 8` and `dst[^8]`
  is `dst.len - 8`, so destination bounds hold. Source: `tmp` is a copy of
  `v`; for `int64`/`uint64` it is 8 bytes, but for `int` it is 4 bytes on
  32-bit targets. Every current call (`uncompressedLen`, `compressed.len`,
  `entry.uncompressedLen`, `entry.compressedLen`, `entry.fileHeaderOffset`,
  `44`, `records.len`, `centralDirectoryEnd - centralDirectoryStart`,
  `centralDirectoryStart`, `centralDirectoryEnd`) passes an `int`, and the
  codebase explicitly handles `sizeof(int) == 4` in `gzip.nim:70,78,88`.
  On a 32-bit target `copyMem(..., 8)` reads 4 bytes past `tmp`. **UNPROVEN**
  for 32-bit targets: accept only `int64 | uint64` (or convert with
  `v.int64`/`v.uint64`), or put a `when sizeof(int) == 8` compile-time guard
  in the overload; add a 32-bit compile test if 32-bit is supported.
- **Status**: UNPROVEN

#### Z-17 — `ziparchives.nim:576-582`
```nim
      # result.add(compressed)
      if compressed != "":
        result.setLen(result.len + compressed.len)
        copyMem(
          result[result.len - compressed.len].addr,
          compressed.cstring,
          compressed.len
        )
```
- **What / index**: `result[result.len - compressed.len]` destination;
  `compressed.cstring` source; length `compressed.len`.
- **Invariant**: The branch requires `compressed != ""`, so `compressed.len`
  is `> 0` and `compressed.cstring` points to its bytes. Before `setLen`,
  old length is `L`; after `setLen(L + n)`, index `result.len -
  compressed.len` is `L >= 0`, and `L + n - 1` is the last index. All
  `[L, L + n)` bytes are in the new string.
- **Status**: PROVEN

## 3. Summary

### 3.1 Per-file counts

| File | Locations | PROVEN | UNPROVEN |
|---|---:|---:|---:|
| `bitstreams.nim` | 5 | 5 | 0 |
| `crc.nim` | 3 | 3 | 0 |
| `crc32_simd.nim` | 10 | 10 | 0 |
| `adler32.nim` | 1 | 1 | 0 |
| `adler32_simd.nim` | 7 | 7 | 0 |
| `gzip.nim` | 3 | 3 | 0 |
| `tarballs.nim` | 3 | 3 | 0 |
| `internal.nim` | 11 | 11 | 0 |
| `inflate.nim` | 27 | 26 | 1 |
| `lz77.nim` | 7 | 7 | 0 |
| `snappy.nim` | 8 | 8 | 0 |
| `deflate.nim` | 24 | 24 | 0 |
| `ziparchives_v1.nim` | 3 | 3 | 0 |
| `ziparchives.nim` | 17 | 11 | 6 |
| **Total (`src/qippy/`)** | **129** | **122** | **7** |

### 3.2 UNPROVEN locations

| ID | Location | Missing guard |
|---|---|---|
| I-12 | `inflate.nim:268` (with `604`) | `len * 4` can overflow for huge input lengths; initial `dst.len` calculation is unguarded (the `maxSize < 0` guard at line 591 is present). |
| Z-01 | `ziparchives.nim:50-76` | `record.fileHeaderOffset` can be negative via `socdOffset`; local header guard checks upper bound only. |
| Z-02 | `ziparchives.nim:78-94` | Same negative `pos`; `pos + compressedSize` guard is upper-bound-only; validate offsets and sizes. |
| Z-11 | `ziparchives.nim:321-327` | `fileNameLen == 0` makes `fileName[0]` out of bounds; guard or reject empty names. |
| Z-12 | `ziparchives.nim:334-370` | Extra-field loop reads at `pos` instead of `extraFieldsOffset`; zip64 `read64` is checked only against declared `fieldLen`, not against file size or `extraFieldLen`. |
| Z-13 | `ziparchives.nim:449-454` | `extractAll` reads `record.fileHeaderOffset + 10/12` with no guard; directory records never pass `extractFile` validation. |
| Z-16 | `ziparchives.nim:486-489` | `add64` copies 8 bytes from `tmp` derived from `int`, which is 4 bytes on 32-bit targets. |

## 4. Recommendations and excluded casts

### 4.1 Priority fixes from this audit

1. Guard `len * 4` overflow at the public boundary before `inflate` uses
   `newStringUninit` (I-12); the `maxSize >= 0` guard is already at line 591.
2. In `ziparchives.nim`, make all file offsets/sizes non-negative and
   overflow-safe at parse time: validate `socdOffset >= 0`, each record's
   `fileHeaderOffset` after adding `socdOffset`, and all `pos + N <= size`
   guards using subtraction (`pos > size - N`) with an explicit `pos < 0`
   check (Z-01, Z-02, Z-10). Add tests with forged
   `centralDirectoryStart`, negative effective offsets, and invalid
   directory record offsets (Z-13).
3. Reject or handle empty zip file names (`fileNameLen == 0`, Z-11).
4. Fix the extra-field walker to read at `extraFieldsOffset`, bound the
   entire extra field against the file size, and check `zip64ExtrasOffset +
   8 <= size` (Z-12). Add a truncated-extra-field test.
5. Fix `add64` to copy 8 bytes from an explicit 64-bit value (Z-16); check
   `sizeof(int)` assumptions if 32-bit targets are supported.
6. Fix the `hclen` loop condition in `deflate.nim:364` (`hclen > 4`, not
   `clclOrdered.len > 4`) so the encoder never emits a negative/short HCLEN
   (D-17). Add a test with a block whose code-length codes have trailing
   zeros.
7. Add invariant comments required by plan section 6.1 at the pointers and
   copy helpers (`bitstreams`, `inflate`, `internal`, `lz77`, `snappy`,
   `ziparchives`, `ziparchives_v1`).
8. Use explicit subtraction guards in `ziparchives.nim` and `deflate.nim`
   where `pos + constant` can raise `OverflowDefect` on zip64 positions
   (Z-08, Z-10); this keeps failures as `QippyError` rather than `Defect`.
9. `crc32_simd.nim` uses `mm_load_si128` on `uint64` arrays (`k1k2`,
   `k3k4`, `poly`); verify 16-byte alignment or switch to unaligned loads.
   This is an alignment precondition, not a bounds violation.
10. `lz77.nim:124` uses `(pos and (maxWindowSize - 1))` while line 79 uses
    `(pos - blockStart)`; current callers satisfy `blockStart mod 32768 ==
    0`, but using `(pos - blockStart)` at both sites removes a latent
    precondition (L-05).
11. `internal.distanceCodeIndex` returns `30`/`31` for `value >= 32768`;
    current callers stay `<= 32767` (offsets `<= 32768`). Document the
    `value <= 32767` contract or reject larger values (IN-08).
12. `deflate.nim` literal decoding relies on the implicit producer token
    coverage (`srcPos`); keep the `assert` and consider a checked guard if
    the encoder inputs ever become untrusted (D-23).

### 4.2 Non-pointer casts reviewed (excluded from the bounds count)

These are reinterpretation casts that do not index or dereference a pointer:

- `tarballs.nim:121` and `tarballs_v1.nim:149`: `cast[uint32](mode)` /
  `cast[uint32](fileMode)` numeric conversion.
- `tarballs_v1.nim:83`: `cast[uint8](data[1])` numeric conversion.
- `ziparchives_v1.nim:394-482`: `cast[array[N, uint8]](scalar)` to append
  little-endian header fields, and `cast[seq[uint8]](path)` /
  `cast[seq[uint8]](compressed)` string-to-byte-seq reinterpretation. They
  rely on little-endian host byte order and Nim's string/seq layout, but
  contain no unchecked index expression of their own.
- `ziparchives_v1.nim:488`: `cast[string](data)` for the old-Nim
  `writeFile`.
- `ziparchives.nim:565,598`: `cast[uint16](fileName.len)` after the
  `fileName.len > uint16.high` check (line 529) and after every key passed
  through that check.
- `qippy.nim:101,187` (appendix): `cast[string](src)` and
  `cast[seq[uint8]](...)` reinterpretation in the public API wrapper;
  excluded because it is not a pointer access, but note it depends on Nim's
  string/seq representation.
- SIMD pointer templates in `adler32_simd.nim:158-172` are included as
  AS-03. The `header` pragma `{.push header: ...}` regions in
  `adler32_simd.nim` and `crc32_simd.nim` are not `checks: off` regions.

## Appendix A — `src/qippy.nim` root module (outside `src/qippy/`)

Included for completeness because it is part of the library and passes
pointers to the audited internals. Not included in the 129 total above.

#### A-01 — `qippy.nim:18, 44, 47, 73, 81`
```nim
  let src = cast[ptr UncheckedArray[uint8]](src)
...
    deflate(result, src, len, level)
...
      checksum = crc32(src, len)
...
    let checksum = adler32(src, len)
```
- **What / index**: Casts the `compressRaw` pointer and passes it with `len`
  to `deflate`, `crc32`, `adler32`.
- **Invariant**: Caller contract: `src` points to `len` bytes (from
  `compress*`: `src.cstring, src.len`). All three callees stay within `len`
  bytes for `len >= 0`.
- **Status**: PROVEN

#### A-02 — `qippy.nim:110-127`
```nim
  let src = cast[ptr UncheckedArray[uint8]](src)
  case dataFormat:
  of dfDetect:
    if (
      len > 18 and
      src[0].uint8 == 31 and src[1].uint8 == 139 and src[2].uint8 == 8 and
      (src[3].uint8 and 0b11100000) == 0
    ):
...
    if (
      len > 6 and
      (src[0].uint8 and 0b00001111) == 8 and
      (src[0].uint8 shr 4) <= 7 and
      ((src[0].uint16 * 256) + src[1].uint8) mod 31 == 0
    ):
```
- **What / index**: `src[0..3]` after `len > 18`; `src[0..1]` after
  `len > 6`.
- **Invariant**: Short-circuit `and` evaluates the length condition first.
  `len > 18` implies indices `0..3` exist; `len > 6` implies indices `0..1`
  exist. Caller contract `src` has `len` bytes.
- **Status**: PROVEN

#### A-03 — `qippy.nim:131-162`
```nim
  of dfGzip:
    uncompressGzip(result, src, len, maxSize = maxSize)
...
  of dfZlib:
    if len < 6:
      failUncompress()

    let
      cmf = src[0].uint8
      flg = src[1].uint8
      cm = cmf and 0b00001111
      cinfo = cmf shr 4
...
    inflate(result, src, len, 2, maxSize)

    let checksum = (
      src[len - 4].uint32 shl 24 or
      src[len - 3].uint32 shl 16 or
      src[len - 2].uint32 shl 8 or
      src[len - 1].uint32
    )
```
- **What / index**: Gzip pointer pass-through; zlib header reads `src[0]`,
  `src[1]` after `len < 6` guard; trailer reads `src[len - 4 .. len - 1]`;
  `inflate` call.
- **Invariant**: In `dfZlib`, line 135 rejects `len < 6`, so `src[0]`,
  `src[1]` exist and `len - 4 >= 2 >= 0`; the trailer indices are
  `len-4..len-1 < len`. In `dfGzip`, `uncompressGzip` checks `len < 18`
  internally (GZ-01). Caller contract for `src`/`len`.
- **Status**: PROVEN
