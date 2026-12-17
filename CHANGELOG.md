# Changelog

Notable changes to qippy, newest first.

## Unreleased

### Performance

- Decompression is faster: about 800 MB/s on 20 MB of text, up from about
  560 MB/s, and about 830 MB/s on binary data, up from about 660 MB/s. Measured
  on an Apple silicon Mac with zlib level 6 streams, best of five. C zlib is
  still faster on text.
- Decoder tables live outside the symbol loop's stack frame. This keeps
  sanitizer-instrumented builds fast on large outputs.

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
