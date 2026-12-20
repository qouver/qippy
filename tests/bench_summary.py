#!/usr/bin/env python3
"""Summarize qippy x86-64 decompression benchmark runs."""

import math
import os
import statistics
import sys

REAL_CORPUS = [
    "alice29.txt",
    "urls.10K",
    "paper-100k.pdf",
    "geo.protodata",
    "tor-list.gold",
]


def run_paths(results_dir, run_count):
    paths = []
    if run_count:
        for index in range(1, run_count + 1):
            path = os.path.join(results_dir, f"run-{index}.txt")
            if not os.path.isfile(path):
                raise SystemExit(f"missing run file: {path}")
            paths.append(path)
    else:
        index = 1
        while True:
            path = os.path.join(results_dir, f"run-{index}.txt")
            if not os.path.isfile(path):
                break
            paths.append(path)
            index += 1
    if not paths:
        raise SystemExit(f"no run-*.txt files in {results_dir}")
    return paths


def parse_run(path):
    rows = {}
    with open(path, encoding="utf-8") as file:
        for line in file:
            stripped = line.strip()
            if not stripped or stripped.startswith("#") or stripped.startswith("dataset"):
                continue
            parts = stripped.split()
            if len(parts) != 6:
                continue
            name = parts[0]
            qippy_mbs = float(parts[3])
            zlib_mbs = float(parts[4])
            if qippy_mbs <= 0 or zlib_mbs <= 0:
                continue
            rows[name] = (qippy_mbs, zlib_mbs)
    if not rows:
        raise SystemExit(f"no benchmark rows in {path}")
    return rows


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 tests/bench_summary.py <results-dir>")
    results_dir = sys.argv[1]
    run_count_env = os.environ.get("RUN_COUNT", "").strip()
    run_count = int(run_count_env) if run_count_env else 0
    commit = os.environ.get("COMMIT_SHA", "unknown")
    reps = os.environ.get("REPS", "unknown")

    order = None
    runs = []
    for path in run_paths(results_dir, run_count):
        rows = parse_run(path)
        if order is None:
            order = list(rows.keys())
        elif list(rows.keys()) != order:
            raise SystemExit(f"datasets differ in {path}")
        runs.append(rows)

    lines = [
        "# qippy x86-64 decompression benchmark",
        "",
        "This is a single manual run for a report, not a merge gate.",
        "",
        f"- commit: {commit}",
        f"- processes: {len(runs)}",
        f"- timed reps per engine per process: {reps}",
        "- engine mode: both (qippy and zlib measured in one process per dataset)",
        "- speed ratio: qippy MB/s divided by zlib MB/s from the same process",
        "- the harness ratio column is the compression ratio and is not used here",
        "",
        "| dataset | qippy MB/s (median) | zlib MB/s (median) | speed ratio median | min | max |",
        "| --- | ---: | ---: | ---: | ---: | ---: |",
    ]
    median_ratios = {}
    below = []
    for name in order:
        qippy_values = [run[name][0] for run in runs]
        zlib_values = [run[name][1] for run in runs]
        ratios = [q / z for q, z in zip(qippy_values, zlib_values)]
        median_ratio = statistics.median(ratios)
        median_ratios[name] = median_ratio
        if median_ratio < 1.0:
            below.append(f"{name} ({median_ratio:.3f})")
        lines.append(
            f"| {name} | {statistics.median(qippy_values):.1f} | "
            f"{statistics.median(zlib_values):.1f} | {median_ratio:.3f} | "
            f"{min(ratios):.3f} | {max(ratios):.3f} |"
        )

    missing = [name for name in REAL_CORPUS if name not in median_ratios]
    if missing:
        raise SystemExit("missing real-corpus datasets: " + ", ".join(missing))
    corpus_ratios = [median_ratios[name] for name in REAL_CORPUS]
    geometric_mean = math.exp(
        sum(math.log(ratio) for ratio in corpus_ratios) / len(corpus_ratios)
    )
    worst_name = min(median_ratios, key=median_ratios.get)
    worst_ratio = median_ratios[worst_name]

    lines.append("")
    lines.append(
        f"- real-corpus geometric mean speed ratio (five files): {geometric_mean:.3f}"
    )
    lines.append(
        f"- minimum speed ratio over all datasets: {worst_ratio:.3f} ({worst_name})"
    )
    lines.append("")
    if below:
        lines.append("Median speed ratio below 1.0 on: " + ", ".join(below))
    else:
        lines.append("Median speed ratio is at least 1.0 on every dataset.")
    lines.append("")

    text = "\n".join(lines)
    summary_path = os.path.join(results_dir, "summary.md")
    with open(summary_path, "w", encoding="utf-8") as file:
        file.write(text)
    print(text)
    if below:
        print("::warning::Median qippy/zlib speed ratio below 1.0 on: " + ", ".join(below))


if __name__ == "__main__":
    main()
