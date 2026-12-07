import XCTest

// Build this with unchanged production SleepDetect and its Foundation-only
// dependencies, plus SleepDetectFragmentEntryReproducer.swift.
// Expected reference outcome: the first test fails; the isolated-fragment control passes.
XCTMain([testCase(SleepDetectFragmentEntryReproducer.allTests)])
