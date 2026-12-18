# Decoder profiling runbook

This runbook describes how to profile the qippy decoder on macOS and how to
inspect the generated hot loop of `decodeSymbols`.

Run all commands from the repository root. Use a quiet machine. Parallel builds
and benchmarks add noise to the profile samples.

## 1. Build the benchmark

Build the benchmark binary with release optimizations:

```sh
mkdir -p tmp
nim c -d:release -o:tmp/bench_decompress tests/bench_decompress.nim
```

`tmp/` is ignored by Git. The benchmark takes three arguments:
`<engine> <reps> <dataset>`. Restrict the run to one dataset with the third
argument:

```sh
tmp/bench_decompress qippy 5 text
```

The harness compresses the input once with zlib. Then it decompresses the input
`reps` times. Use enough reps to keep the process alive during the profile. For
example, `qippy 300 text` runs for several seconds.

## 2. Record a Time Profiler trace with xctrace

Status: unverified on the authoring machine, because only CommandLineTools are
installed.

`xctrace` needs a full Xcode installation. The active developer directory must
point to `Xcode.app`, not `CommandLineTools`. Confirm the directory first:

```sh
xcode-select -p
```

The output must be `/Applications/Xcode.app/Contents/Developer`. If it is not,
select Xcode:

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

Check the available templates and the record options:

```sh
xctrace list templates | grep 'Time Profiler'
xctrace help record
```

Record one dataset (`text`, 300 reps):

```sh
rm -rf tmp/bench.trace
xctrace record \
  --template 'Time Profiler' \
  --time-limit 10s \
  --output tmp/bench.trace \
  --launch -- tmp/bench_decompress qippy 300 text
```

`--launch --` must be the last xctrace option. The arguments after `--` go to
the benchmark binary.

Confirm that the trace contains the time profile table:

```sh
xctrace export --input tmp/bench.trace --toc | grep 'schema="time-profile"'
```

Export the time profile table to XML:

```sh
xctrace export --input tmp/bench.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' \
  --output tmp/time-profile.xml
```

Print the top symbols by sample count:

```sh
python3 - tmp/time-profile.xml <<'PY'
import collections
import re
import sys

xml = open(sys.argv[1], encoding="utf-8", errors="replace").read()

names = {}
for tag in re.findall(r"<frame\b[^>]*>", xml):
    fid = re.search(r'\bid="(\d+)"', tag)
    name = re.search(r'\bname="([^"]+)"', tag)
    if fid and name:
        names[fid.group(1)] = name.group(1)

stacks = {}
for m in re.finditer(r'<backtrace\b[^>]*\bid="(\d+)"[^>]*>(.*?)</backtrace>',
                     xml, re.S):
    frames = re.findall(r'<frame\b[^>]*\b(?:id|ref)="(\d+)"', m.group(2))
    stacks[m.group(1)] = frames

counts = collections.Counter()
for row in re.findall(r"<row\b[^>]*>(.*?)</row>", xml, re.S):
    bt = re.search(r'<backtrace\b[^>]*\b(?:id|ref)="(\d+)"', row)
    if bt is None:
        continue
    frames = stacks.get(bt.group(1), [])
    if not frames:
        continue
    leaf = frames[0]
    counts[names.get(leaf, "frame#" + leaf)] += 1

total = sum(counts.values())
if total == 0:
    raise SystemExit("no samples found in time-profile table")
for name, count in counts.most_common(20):
    print(f"{count:6d} {100.0 * count / total:5.1f}%  {name}")
print(f"total samples: {total}")
PY
```

The export must contain symbolicated frames (Xcode 14.3 or later). Without
symbols, the script prints frame numbers and no symbol names.

## 3. Profile with sample when Xcode is not installed

`sample` ships with macOS and does not need Xcode. Use it when `xctrace` is not
available. Start the benchmark, sample it for two seconds, and wait for it:

```sh
tmp/bench_decompress qippy 300 text >/dev/null 2>&1 &
pid=$!
sample "$pid" 2 1 -mayDie -file tmp/sample.txt >/dev/null 2>&1
wait "$pid"

grep -A 20 'Sort by top of stack' tmp/sample.txt
```

The benchmark must run longer than the sample duration. Increase the rep count
when the process exits before sampling ends.

## 4. Inspect decodeSymbols with nm and otool -tV

Find the mangled symbol name:

```sh
nm -n tmp/bench_decompress | grep decodeSymbols
```

Dump only the `decodeSymbols` function:

```sh
sym=$(nm -n tmp/bench_decompress | awk '/_decodeSymbols_u0/ {print $3; exit}')
otool -tV tmp/bench_decompress |
  awk -v s="$sym:" '$0 == s {f=1} f && /^_/ && $0 != s {exit} f' \
  > tmp/decodeSymbols.asm
```

List the call instructions:

```sh
grep -E '\b(bl|blr)\b' tmp/decodeSymbols.asm
```

## 5. What a good result looks like

### Time profile

A good profile has `decodeSymbols_u0__OOZsrcZqippyZinflate` as the top symbol
on `text`, with most of the samples. The `adler32Neon_...` symbol has a small
share, about 3% on `text`. The cold helpers have small or zero shares. Samples
in `libz` come from the one-time compression step.

A bad profile has a large share in `___memcpy_chk`, `_setLengthStrV2`,
`_nimNewObj`, `_fillBitBuffer_u0__OOZsrcZqippyZbitstreams`, or an allocation
procedure. A large share in `decodeSymbolSlow` shows that the slow Huffman path
is hot. If `libz` is the top symbol, increase the rep count. If symbols show as
raw addresses, the trace has no symbols for the binary.

### Call instructions

A good call list contains only the expected cold helpers:

- `blr x8` once at function entry.
- `___memcpy_chk` in the end-of-input refill path.
- `_failOutputLimit_u0__OOZsrcZqippyZinflate` on the output limit error.
- `_setLengthStrV2` when the output string grows.
- `_fillBitBuffer_u0__OOZsrcZqippyZbitstreams` when the bit buffer needs a
  refill at the end of input.
- `_nimNewObj` and `_raiseExceptionEx` on exception paths.

`read64`, `write64`, and `copy64` must not appear in the call list. They are
`{.inline.}` procedures.

A bad call list has a call in the straight-line symbol decode path. It also has
unexpected helpers, for example `___memcpy_chk` on each symbol, a call to
`decodeSymbolSlow` for each slow symbol, or a call to an allocation procedure in
the normal path.
