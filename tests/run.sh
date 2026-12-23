#!/bin/sh
# run.sh: compiles app/Scan.swift with the tests and runs them. Only on GitHub's machine, never on the Mac.
set -e
cd "$(dirname "$0")/.."; mkdir -p build
swiftc -swift-version 5 -parse-as-library -o build/ScanTests app/Scan.swift tests/ScanTests.swift
exec build/ScanTests
