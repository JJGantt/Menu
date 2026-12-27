#!/bin/bash
# The recorder's chirp gate, tested on the Mac without a watch.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library -o "$out/t" MenuWatch/CueGate.swift Tests/CueGateTests.swift
"$out/t"
