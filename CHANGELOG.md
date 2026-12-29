# Changelog

Notable changes to qippy, newest first.

## 0.2.6

Patch release.

- `decodeSymbols` is now marked `gcsafe`, so a gcsafe caller can call
  `uncompress`, for example from a worker thread entry. Decoded output and
  error messages are unchanged.
- Back-references at distances 2 to 7 are copied in 64-bit words during
  decompression. Decoded output is unchanged; `tests/test_periodic.nim` covers
  distances 2 to 7 for lengths 1 to 260.

## 0.2.5

Decoder speed release. Each DEFLATE block builds its literal/length and distance
lookup tables in one pass instead of two. Decoded output and error messages are
identical to 0.2.4 for all 106 results (53 files under `tests/data`, recursive,
in detected and raw-deflate modes). In raw-deflate mode every file returns an
error, so that mode checks error messages only.

### Performance

- Paired benchmark on Apple M2, 0.2.4 against 0.2.5, five rounds
  (`tests/bench_decompress.nim ab`). Real-corpus geometric mean 1.03. Per file:
  geo.protodata 1.09, alice29.txt 1.03, paper-100k.pdf 1.02, tor-list.gold 1.01,
  urls.10K 1.00. No dataset regresses beyond noise; the lowest ratio is 0.9997
  (zeros), within the 0.1 to 0.4 percent A/A spread.
- The gain is smaller than a single base-vs-candidate figure suggests. In
  control builds that change no decode logic, only code placement, geo.protodata
  moved by up to 4 percent. The gain of this release is estimated at 1.02 to
  1.035 geomean. Part of the geo.protodata gain is layout.
- Against pinned zlib 1.3.1, random and zeros data stay well above 1.0 (speed
  ratio 7.3 and 13.7 on M2).

Full figures: `tests/bench_results/decompress-0.2.5.txt`.

## 0.2.4

Benchmark release. No library code changed since 0.2.3, so decoded output and
decoder speed are the same as in 0.2.3.

### Benchmarks

- The decompression benchmark now links zlib 1.3.1 built from the release
  archive by `tests/zlib/build_zlib.sh`. The archive's SHA-256 is checked.
  Before, it linked the zlib found on the system. The same reference is used on
  macOS and x86-64 Linux.
- Against zlib 1.3.1, five processes with 100 reps each: the real-corpus
  geometric mean of the speed ratio is 2.04 on Apple M2 and 1.55 on x86-64
  Linux. Every dataset is above 1.0 on both platforms, random data included.
  Parity with zlib 1.3.1 is reached.
- Against the zlib that ships with the macOS SDK (1.2.12), the same M2 run gives
  a real-corpus geometric mean of 0.87. qippy is slower than that build on
  binary-like data, alice29.txt, urls.10K, paper-100k.pdf, geo.protodata and
  tor-list.gold. Parity with the macOS SDK zlib is not reached in this release.
- The x86-64 benchmark workflow is still manual and report only. It uses the
  pinned build, and its summary is written by `tests/bench_summary.py`.

Full figures: `tests/bench_results/decompress-0.2.4.txt`.

## 0.2.3

Patch release. Decompression is faster on text, binary-like data and real
corpus files, and uses less peak memory on highly compressible output. Output
is byte-identical to 0.2.2. Decoded output of all 49 files in tests/data
matches between the two versions in detected and raw-deflate modes. Parity
with C zlib moves to 0.2.4.

### Security and reliability

- The CI sanitizer job uses the clang build and does not pass
  `-fno-sanitize=null`, so the UndefinedBehaviorSanitizer null check is back.
  This is a CI change; library code did not change.
- A manual x86-64 benchmark workflow was added. Its numbers are not published
  yet. They need pinned zlib first.

### Performance

- The inflate fast loop is guarded for symbol decoding. The literal/length and
  distance table entries carry their bit counts, so the loop refills and
  shifts without field extraction.
- The literal/length table entry is loaded before the refill.
- The output buffer grows without zeroing the new tail. On 20 MiB of zeros,
  peak memory falls from 163.7 MiB to 123.9 MiB.
- Measured against 0.2.2 on Apple M2 in one session, 3 interleaved rounds,
  median of paired ratios: text 1.34, binary 1.22, zeros 1.17, alice29.txt
  1.30, urls.10K 1.24, paper-100k.pdf 1.27, geo.protodata 1.16, tor-list.gold
  1.25, random 1.00. Real-corpus geometric mean 1.24.
- x86-64 numbers are not part of this release. Full figures:
  `tests/bench_results/decompress-0.2.3.txt`.

## 0.2.2

Patch release for security and reliability, plus a speedup on long single-byte
runs. Text and binary decompression are still slower than C zlib; closing that
gap is planned for 0.2.3.

### Behavior changes

- `extractAll`: `maxSize` is now a total budget for the whole call. Before, it
  applied to each entry. An archive whose total output exceeds it raises
  `QippyError`, so pass a larger `maxSize` for large archives. `extractFile` is
  unchanged.
- gzip: the header CRC16 (FHCRC) is now verified. A stream with a bad header CRC
  raises `QippyError`, as C zlib already does.
- zip: an entry with an empty file name makes the archive fail to open with
  `QippyError`. Before, it raised an `IndexDefect`.
- zip: header offsets and sizes that are negative or do not fit in `int` raise
  `QippyError`.
- tar: a GNU long name is cut at its first NUL byte. Before, a name such as
  `..\0junk` could bypass the parent-directory check.
- `uncompress` and the other decode entry points: a negative `maxSize` raises
  `QippyError`.

### Security and reliability

- Crafted zip64 or central-directory values could become negative when converted
  to `int`. Reads then went outside the mapped file in builds with checks off,
  and raised `RangeDefect` in checked builds. These values are now rejected with
  `QippyError`.
- On 32-bit targets, the zip writer's 64-bit field copy read 8 bytes from a
  4-byte `int`. It now widens the value first.
- The deflate HCLEN trim loop tested the wrong condition. Compressed output is
  unchanged on the inputs checked.
- New tests: a differential test against C zlib (same accept and reject results,
  identical output), boundary tests for inflate limits, and zip and tar edge
  cases.
- The CI sanitizer job now runs UndefinedBehaviorSanitizer. Its null check is
  off there: under gcc on Linux it reports Nim's thread-local error flag, which
  the normal build never dereferences as null. AddressSanitizer still reports
  real null dereferences.
- `docs/unchecked-audit.md` lists every unchecked access under `src/qippy/`
  with the invariant that keeps it in bounds.

### Performance

- Long runs of one repeated byte (distance 1, more than 16 bytes) are written as
  whole 64-bit words. On 20 MiB of zeros, decompression is about 1.9 times faster
  than 0.2.1 in a same-session comparison: about 7039 MB/s against 3640 MB/s
  (median of three rounds, Apple M2).
- Text and binary are not faster in this release. On Apple M2 with synthetic
  inputs, qippy decompresses text at about 0.80 times and binary-like data at
  about 0.68 times the speed of C zlib 1.2.12. Real corpus files reach 0.65 to
  0.77 times.
- Peak memory of the benchmark process is unchanged (221.8 MiB; 0.2.1 was
  221.7 MiB).
- x86-64 numbers are not part of this release. Full figures, memory and raw
  output: `tests/bench_results/decompress-0.2.2.txt`.

## 0.2.1

Patch release. Decompression is faster on text, binary-like and random input,
and uses less peak memory on most inputs. No public signatures change.

### Performance

- Decompression is faster. On 20 MiB inputs (Apple M2, median of three rounds):
  text rises from 602 to 1057 MB/s, binary-like data from 1294 to 1659 MB/s,
  and random data from 9326 to 21760 MB/s. Zeros are about 3% slower, 3752 to
  3640 MB/s.
- C zlib is still faster on text, 1312 MB/s on the same machine. The 0.2.0
  known gap therefore narrows from about 2.2 times to about 1.2 times on text.
  It is not closed.
- Peak memory for a 20 MiB decode is lower for text (140 to 83 MiB), random
  data (126 to 83 MiB) and binary-like data (154 to 129 MiB). Zeros, a 1000:1
  input, peaks higher (141 to 163 MiB), and the cause has not been
  investigated.
- The decoder's tables live outside the symbol loop's stack frame, which keeps
  sanitizer-instrumented builds fast on large outputs.
- Full figures and raw output: `tests/bench_results/decompress-0.2.1.txt`.

### Documentation

- README: usage examples (compile-checked), correct API reference link, and a
  performance section that states the measured numbers for this fork.
- Doc comments on the public compression and archive procedures; internal
  modules are marked as not part of the supported API.
- CI runs the test suite under `--gc:arc` and `--gc:orc`, as the README states.

## 0.2.0

Hardening release. It fixes a path traversal in tar extraction and adds output
limits to decompression. Public signatures change; see the breaking items.

### Security

- Tar extraction refuses to create or write any path whose components include
  a symlink created earlier in the same archive. Chained symlinks such as
  `a -> sub/..` and `b -> a/..` could previously make a later entry write
  outside the destination (CWE-59, CWE-22; upstream zippy issue #115).
- Decompression enforces a size limit. A stream that expands past the limit
  raises `QippyError` before the output buffer grows past it (CWE-409).

### Breaking

- The raw-pointer overloads `compress(src: pointer, ...)` and
  `uncompress(src: pointer, ...)` are no longer exported. Use the `string` or
  `seq[uint8]` overloads.
- `uncompress`, `tarballs.extractAll`, `ziparchives.extractAll` and
  `ziparchives.extractFile` take `maxSize` (default `DefaultMaxDecompressedSize`,
  1 GiB). Pass a larger value to decode bigger data.
- The minimum Nim version is 2.2.6.

### Changed

- Every exported procedure declares the exceptions it can raise.
- Identifiers in the NEON and SIMD code follow Nim naming; the imported C names
  are unchanged (`quicksort` is now `quickSort`).
- CI: actions are pinned to commit SHAs, workflows declare read-only
  permissions, jobs have timeouts, the matrix covers Linux, macOS and Windows
  on Nim 2.2.6 and 2.4.2, and AddressSanitizer, fuzz smoke and style lint are
  gates. The API reference is published from `main`.

### Known gaps

- Decompression is about 2.3 times slower than the C zlib library on the same
  machine (about 450 against 1000 MB/s). Tracked for a later release.

## 0.1.0

First release as qippy: the zippy fork renamed to qippy, based on upstream
commit `e41dfa36`, which carries the Huffman histogram fix that zippy 0.10.20
does not have. See `NOTICE`.
