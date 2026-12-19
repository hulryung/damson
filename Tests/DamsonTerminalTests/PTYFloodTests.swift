import XCTest
@testable import DamsonTerminal

/// Regression tests for output-flood handling (the `yes`-freeze): the PTY read side must
/// coalesce bytes into one main-thread drain per runloop turn (bounded backlog) instead of
/// enqueueing one main-queue block per 4KB read.
final class PTYFloodTests: XCTestCase {

    private func pump(until predicate: () -> Bool, timeout: TimeInterval = 20) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    /// With a slow consumer, individual drains must stay small enough for interactive
    /// work while still coalescing the PTY's many tiny reads.
    func testFloodIsCoalescedIntoFewMainThreadDrains() throws {
        let pty = PTYHost()
        var largestDrain = 0
        var callbackCount = 0
        var totalBytes = 0
        var sawDone = false
        var tail = Data()
        pty.onData = { chunk in
            largestDrain = max(largestDrain, chunk.count)
            callbackCount += 1
            totalBytes += chunk.count
            // Track the stream tail so the DONE marker is found even across chunk seams.
            tail.append(chunk)
            if tail.count > 4096 { tail.removeFirst(tail.count - 4096) }
            if String(decoding: tail, as: UTF8.self).contains("ZZDONEZZ") { sawDone = true }
            Thread.sleep(forTimeInterval: 0.005)  // simulate parse/render cost per drain
        }

        let bytes = 3_000_000
        try pty.spawn(
            argv: ["/bin/sh", "-c", "yes | head -c \(bytes); printf ZZDONEZZ"],
            env: ["TERM": "xterm-256color", "PATH": "/usr/bin:/bin"],
            cwd: nil, cols: 80, rows: 24
        )
        defer { pty.terminate() }

        pump(until: { sawDone })
        XCTAssertTrue(sawDone,
                      "flood did not complete in time — slow consumer was not coalesced " +
                      "(got \(totalBytes) bytes in \(callbackCount) callbacks)")
        // PTY postprocessing turns "y\n" into "y\r\n", so ≥ the generator's byte count.
        XCTAssertGreaterThanOrEqual(totalBytes, bytes)
        XCTAssertLessThanOrEqual(largestDrain, 8 * 1024, "slow consumer received an oversized batch")
        // Each 5ms-busy drain must have batched well beyond one raw read's worth: require
        // ≥5KB/callback on average (old behavior averaged ~350B/callback).
        let avg = totalBytes / max(callbackCount, 1)
        XCTAssertGreaterThan(avg, 5_000,
                             "drains too small (avg \(avg) B over \(callbackCount) callbacks) — " +
                             "read-side coalescing regressed")
    }
}
