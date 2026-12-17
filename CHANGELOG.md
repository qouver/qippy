# Changelog

Notable changes to qippy, newest first.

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
