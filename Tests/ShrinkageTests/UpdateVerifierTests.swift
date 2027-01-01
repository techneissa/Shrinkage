import Foundation
import Testing
@testable import Shrinkage

/// The checks an update passes before it may replace the running app. The
/// test host is Shrinkage.app itself, signed as a local build is, so a copy
/// of it stands in for a downloaded update.
@Suite(.serialized)
struct UpdateVerifierTests {
    private static let hostRequirement = (try? UpdateVerifier.forRunningApp())?.requirement ?? ""
    /// Ad hoc and unsigned hosts have a cdhash requirement that a re-signed
    /// copy could meet by accident, so signer tests need a real identity.
    private static let hostHasIdentity = hostRequirement.contains("certificate leaf")

    private func makeScratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A copy of the running app, signature and all.
    private func hostCopy(in scratch: URL) async throws -> URL {
        let copy = scratch.appending(path: "Shrinkage.app", directoryHint: .isDirectory)
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
            .run(arguments: [Bundle.main.bundleURL.path, copy.path])
        return copy
    }

    private func verifier(current: String = "0.0.1", identifier: String = "dev.techneissa.Shrinkage", requirement: String? = nil) -> UpdateVerifier {
        UpdateVerifier(
            bundleIdentifier: identifier,
            currentVersion: AppVersion(current)!,
            requirement: requirement ?? Self.hostRequirement
        )
    }

    private func refusal(_ verifier: UpdateVerifier, _ app: URL) -> UpdateVerificationError? {
        do {
            try verifier.verify(app)
            return nil
        } catch {
            return error as? UpdateVerificationError
        }
    }

    @Test func acceptsANewerCopySignedTheSameWay() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        #expect(refusal(verifier(), copy) == nil)
    }

    @Test func refusesTheSameOrAnOlderVersion() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        let running = try #require(AppVersion.current)
        #expect(refusal(verifier(current: running.description), copy) == .notNewer(running.description))
        #expect(refusal(verifier(current: "999.0"), copy) == .notNewer(running.description))
    }

    @Test func refusesAnotherBundleIdentifier() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        let other = verifier(identifier: "dev.techneissa.Other", requirement: #"identifier "dev.techneissa.Shrinkage""#)
        #expect(refusal(other, copy) == .otherApp("dev.techneissa.Shrinkage"))
    }

    @Test func refusesAnotherSigningIdentity() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        let stranger = #"identifier "dev.techneissa.Shrinkage" and certificate leaf = H"0000000000000000000000000000000000000000""#
        #expect(refusal(verifier(requirement: stranger), copy) == .otherSigner)
        // Apple's own software: no certificate a build here can have.
        #expect(refusal(verifier(requirement: "anchor apple"), copy) == .otherSigner)
    }

    @Test(.enabled(if: hostHasIdentity)) func refusesACopyResignedAdHoc() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/codesign"))
            .run(arguments: ["--force", "--deep", "--sign", "-", copy.path])
        #expect(refusal(verifier(), copy) == .otherSigner)
    }

    @Test func refusesATamperedResource() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        let resources = copy.appending(path: "Contents/Resources")
        let file = try #require(FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "car" })
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        guard case .damaged = refusal(verifier(), copy) else {
            Issue.record("A changed resource was not refused as damaged")
            return
        }
    }

    @Test func refusesATamperedExecutable() async throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = try await hostCopy(in: scratch)
        let executable = copy.appending(path: "Contents/MacOS/Shrinkage")
        var bytes = try Data(contentsOf: executable)
        // Past the headers and signature offsets, inside the code pages.
        bytes[bytes.count / 3] ^= 0xFF
        try bytes.write(to: executable)
        guard case .damaged = refusal(verifier(), copy) else {
            Issue.record("A changed executable was not refused as damaged")
            return
        }
    }

    @Test func refusesAnUnsignedBundle() throws {
        let scratch = try makeScratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let app = scratch.appending(path: "Shrinkage.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "dev.techneissa.Shrinkage", "CFBundleShortVersionString": "9.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: app.appending(path: "Contents/MacOS/Shrinkage"))
        #expect(refusal(verifier(), app) == .unsigned)
    }
}
