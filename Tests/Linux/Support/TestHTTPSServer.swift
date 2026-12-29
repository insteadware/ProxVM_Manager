import Foundation
import XCTest

/// Runs https_server.py with throwaway self-signed certificates.
final class TestHTTPSServer {
    let directory: URL
    let port: Int
    private let process = Process()
    private let input = Pipe()

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pvm-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, subject) in [
            ("first", "DNS:localhost,IP:127.0.0.1,IP:::1"),
            ("second", "DNS:localhost,IP:127.0.0.1,IP:::1"),
            ("othername", "DNS:other.test")
        ] {
            try Self.run("openssl", [
                "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2",
                "-subj", "/CN=\(name).test", "-addext", "subjectAltName=\(subject)",
                "-keyout", directory.appendingPathComponent("\(name).key").path,
                "-out", directory.appendingPathComponent("\(name).crt").path
            ])
        }
        try "first".write(to: directory.appendingPathComponent("mode"), atomically: true, encoding: .utf8)

        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("https_server.py").path, directory.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let ports = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        port = try XCTUnwrap(ports.first)
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Chooses the certificate and behaviour, and clears the log.
    func use(_ mode: String) throws {
        try mode.write(to: directory.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("log"))
    }

    /// OpenSSL's own idea of the fingerprint, independent of the app's code.
    func fingerprint(_ name: String) throws -> String {
        let output = try Self.run("openssl", ["x509", "-in", directory.appendingPathComponent("\(name).crt").path, "-noout", "-fingerprint", "-sha256"])
        return try XCTUnwrap(output.split(separator: "=").last).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Entry: Decodable {
        let server: String
        let event: String
        let resumed: Bool?
        let received: String?
    }

    func log() -> [Entry] {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("log"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Entry.self, from: Data($0.utf8)) }
    }

    /// Everything any client sent after a completed handshake.
    func received() -> [String] {
        log().compactMap(\.received).filter { !$0.isEmpty }
    }

    /// Waits until the server has finished with at least this many connections.
    func waitForConnections(_ count: Int) async throws {
        for _ in 0..<300 where log().count < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(log().count, count)
    }

    @discardableResult
    private static func run(_ command: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(command) failed")
        return String(decoding: data, as: UTF8.self)
    }
}
