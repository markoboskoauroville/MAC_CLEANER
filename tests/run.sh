#!/bin/sh
# run.sh: compiles the tested files of app/ with the tests and runs them, on this Mac, before a release.
set -e
cd "$(dirname "$0")/.."; mkdir -p build
swiftc -swift-version 5 -parse-as-library -o build/ClearFieldTests app/ClearField.swift tests/ClearFieldTests.swift
build/ClearFieldTests
swiftc -swift-version 5 -parse-as-library -o build/ScanTests app/Scan.swift app/Updates.swift tests/ScanTests.swift
exec build/ScanTests
