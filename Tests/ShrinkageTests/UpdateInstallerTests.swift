import Foundation
import Testing
@testable import Shrinkage

@Suite(.serialized)
struct UpdateInstallerTests {
    private func makeScratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeBundle(at url: URL, version: String) throws {
        try FileManager.default.createDirectory(
            at: url.appending(path: "Contents"), withIntermediateDirectories: true
        )
        let plist = ["CFBundleShortVersionString": version]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url.appending(path: "Contents/Info.plist"))
    }

    private func version(of bundle: URL) throws -> String? {
        let data = try Data(contentsOf: bundle.appending(path: "Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return plist?["CFBundleShortVersionString"] as? String
    }

    private func stubbedAsset(_ name: String, _ stub: StubServer.Stub) -> GitHubRelease.Asset {
        let url = URL(string: "https://updates.test/\(UUID().uuidString)/\(name)")!
        StubServer.register(stub, for: url)
        return GitHubRelease.Asset(name: name, browserDownloadURL: url, size: Int64(stub.body.count))
    }

    @Test func keepsOnlyTheLastPathComponentOfTheAssetName() async throws {
        let asset = stubbedAsset("../../escape.zip", .init(body: Data([1, 2, 3])))
        let downloaded = try await UpdateInstaller.download(asset, configuration: StubServer.configuration) { _ in }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        #expect(downloaded.lastPathComponent == "escape.zip")
        #expect(downloaded.deletingLastPathComponent().lastPathComponent == "updates")
    }

    @Test func reportsAServerErrorAndKeepsNothing() async throws {
        let asset = stubbedAsset("Shrinkage-2.0.1.zip", .init(status: 404, body: Data("Not Found".utf8)))
        await #expect(throws: UpdateFeedError.self) {
            _ = try await UpdateInstaller.download(asset, configuration: StubServer.configuration) { _ in }
        }
        let leftover = try URL.scratchDirectory(named: "updates").appending(path: "Shrinkage-2.0.1.zip")
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func cancellingStopsTheDownloadAndKeepsNothing() async throws {
        let payload = Data(repeating: 1, count: 4_000_000)
        let asset = stubbedAsset("Shrinkage-2.0.2.zip", .init(body: payload, chunk: 64 * 1024, delay: 0.05))
        let reported = ProgressLog()
        let download = Task {
            try await UpdateInstaller.download(asset, configuration: StubServer.configuration) { reported.record($0) }
        }
        // Cancel once some bytes have arrived.
        for _ in 0..<200 where reported.count == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        download.cancel()
        let result = await download.result
        #expect(throws: (any Error).self) { try result.get() }
        #expect((reported.last ?? 0) < Int64(payload.count))
        let leftover = try URL.scratchDirectory(named: "updates").appending(path: "Shrinkage-2.0.2.zip")
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func installsArchiveOverExistingBundle() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let staged = scratch.appending(path: "staged/Shrinkage.app", directoryHint: .isDirectory)
        try makeBundle(at: staged, version: "2.0.0")
        let archive = scratch.appending(path: "Shrinkage-2.0.0.zip")
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
            .run(arguments: ["-c", "-k", "--keepParent", staged.path, archive.path])

        let installed = scratch.appending(path: "Applications/Shrinkage.app", directoryHint: .isDirectory)
        try makeBundle(at: installed, version: "1.0.0")
        let retired = scratch.appending(path: "retired", directoryHint: .isDirectory)

        let checked = ProgressLog()
        try await UpdateInstaller.install(
            archive: archive,
            replacing: installed,
            verify: { app in checked.record(try version(of: app) == "2.0.0" ? 1 : 0) },
            retire: { old in try FileManager.default.moveItem(at: old, to: retired) }
        )

        #expect(checked.last == 1)
        #expect(try version(of: installed) == "2.0.0")
        #expect(try version(of: retired) == "1.0.0")
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    /// A refused update leaves the running app exactly where it was.
    @Test func refusedArchiveLeavesTheOldBundleAlone() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let staged = scratch.appending(path: "staged/Shrinkage.app", directoryHint: .isDirectory)
        try makeBundle(at: staged, version: "2.0.0")
        let archive = scratch.appending(path: "Shrinkage-2.0.0.zip")
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
            .run(arguments: ["-c", "-k", "--keepParent", staged.path, archive.path])

        let applications = scratch.appending(path: "Applications", directoryHint: .isDirectory)
        let installed = applications.appending(path: "Shrinkage.app", directoryHint: .isDirectory)
        try makeBundle(at: installed, version: "1.0.0")
        let retired = ProgressLog()

        await #expect(throws: UpdateVerificationError.unsigned) {
            try await UpdateInstaller.install(
                archive: archive,
                replacing: installed,
                verify: { _ in throw UpdateVerificationError.unsigned },
                retire: { _ in retired.record(1) }
            )
        }
        #expect(retired.count == 0)
        #expect(try version(of: installed) == "1.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: applications.path) == ["Shrinkage.app"])
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func refusesUnwritableLocation() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let archive = scratch.appending(path: "x.zip")
        try Data().write(to: archive)
        await #expect(throws: UpdateInstallError.self) {
            try await UpdateInstaller.install(archive: archive, replacing: URL(fileURLWithPath: "/System/Shrinkage.app"), verify: { _ in })
        }
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []

    func record(_ value: Int64) {
        lock.lock(); values.append(value); lock.unlock()
    }

    var last: Int64? { lock.lock(); defer { lock.unlock() }; return values.last }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
}

/// Serves registered URLs from memory, in chunks and with an optional pause
/// between them, so downloads report progress and can be cancelled midway.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status = 200
        var body: Data
        var chunk = 64 * 1024
        var delay: TimeInterval = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [URL: Stub] = [:]
    private let stopped = NSLock()
    nonisolated(unsafe) private var isStopped = false

    static func register(_ stub: Stub, for url: URL) {
        lock.withLock { stubs[url] = stub }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return lock.withLock { stubs[url] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let stub = Self.lock.withLock({ Self.stubs[url] }) else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: stub.status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(stub.body.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let client = client
        DispatchQueue.global().async { [self] in
            var offset = 0
            while offset < stub.body.count {
                if stopped.withLock({ isStopped }) { return }
                let end = min(offset + stub.chunk, stub.body.count)
                client?.urlProtocol(self, didLoad: stub.body.subdata(in: offset..<end))
                offset = end
                if stub.delay > 0 { Thread.sleep(forTimeInterval: stub.delay) }
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stopped.withLock { isStopped = true }
    }
}
