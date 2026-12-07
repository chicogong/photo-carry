#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
reference=${1:-v0.6.0}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/photocarry-benchmark.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/baseline"
git archive "$reference" Sources/PhotoCore | tar -x -C "$scratch/baseline"
for version in baseline candidate; do
    sources="$PWD/Sources/PhotoCore"
    if [[ "$version" == baseline ]]; then sources="$scratch/baseline/Sources/PhotoCore"; fi
    xcrun swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos27.2" \
        "$sources"/*.swift Tests/Benchmarks/BrowsingBenchmark.swift -lsqlite3 -o "$scratch/$version-tool"
done
"$scratch/baseline-tool" seed "$scratch/library"
"$scratch/candidate-tool" upgrade "$scratch/library"
python3 - "$scratch" <<'PY'
import json
import math
from pathlib import Path
from statistics import median
import subprocess
import sys

root = Path(sys.argv[1])
samples = {"baseline": [], "candidate": []}

def measure(version, operation="measure"):
    directory = root / "library" if operation == "measure" else root
    output = subprocess.check_output([root / (version + "-tool"), operation, directory])
    return json.loads(output)

for version in samples:
    measure(version)
for turn in range(8):
    order = ("baseline", "candidate") if turn % 2 == 0 else ("candidate", "baseline")
    for version in order:
        samples[version].extend(measure(version))

def report(groups, operations):
    for index, operation in enumerate(operations):
        baseline, candidate = [[row[index] for row in group] for group in groups.values()]
        rank = math.ceil(0.95 * len(baseline)) - 1
        print(operation, len(baseline), f"{median(baseline):.4f}", f"{median(candidate):.4f}",
              f"{median(baseline) / median(candidate):.2f}", f"{sorted(baseline)[rank]:.4f}", f"{sorted(candidate)[rank]:.4f}")

print("operation samples baseline_median_ms candidate_median_ms median_speedup baseline_p95_ms candidate_p95_ms")
report(samples, ("count", "open_first_120", "middle_120", "last_120", "folder_10"))
writes = {"baseline": [], "candidate": []}
for turn in range(6):
    order = ("baseline", "candidate") if turn % 2 == 0 else ("candidate", "baseline")
    for version in order:
        writes[version].append(measure(version, "writes"))
report(writes, ("scan_512_jpegs", "mark_128"))
PY
