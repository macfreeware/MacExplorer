import XCTest
@testable import MacExplorerCore

final class ProcessRunTests: XCTestCase {
    private func shell(_ script: String) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        return p
    }

    /// Hemen biten süreçlerin bitişi kaçırılmaz (arşivden sürükleyerek çıkarma burada takılıyordu).
    func testVeryShortProcessesNeverHang() async throws {
        let finished = expectation(description: "hepsi bitti")
        let task = Task {
            for _ in 0..<300 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                _ = try await p.runToEnd()
                XCTAssertEqual(p.terminationStatus, 0)
            }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 30)
        try await task.value
    }

    func testStatusAndErrorsAreReturned() async throws {
        let p = shell("echo hata >&2; exit 3")
        let message = try await p.runToEnd()
        XCTAssertEqual(p.terminationStatus, 3)
        XCTAssertEqual(String(decoding: message, as: UTF8.self), "hata\n")
    }

    /// Boru tamponundan (64 KB) çok hata yazan araç da biter.
    func testLongErrorOutputDoesNotBlock() async throws {
        let message = try await shell("head -c 300000 /dev/zero >&2").runToEnd()
        XCTAssertEqual(message.count, 300_000)
    }

    func testMissingToolThrows() async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/yok/boyle/arac")
        do { _ = try await p.runToEnd(); XCTFail("hata beklenirdi") } catch {}
    }

    func testCancellationStopsTheProcess() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        let start = Date()
        let task = Task { try await p.runToEnd() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        _ = try await task.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(p.terminationReason, .uncaughtSignal)
    }
}
