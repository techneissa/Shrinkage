import Foundation
import ImageIO
import Testing
@testable import Shrinkage

/// Whole runs through the model, on real files in a scratch folder.
@MainActor
struct CompressionRunTests {
    private func makeModel(defaults: UserDefaults? = nil) -> ShrinkageModel {
        ShrinkageModel(store: SettingsStore(defaults: defaults ?? makeDefaults(), legacy: nil))
    }

    private func makeDefaults() -> UserDefaults {
        let name = "dev.techneissa.ShrinkageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageRun-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<800 where !condition() {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(condition())
    }

    private func photo(_ name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Fixtures.writeJPEG(to: url, width: 96, height: 64)
        return url
    }

    @Test func runWritesResultsAndLeavesNothingHalfDone() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try photo("a.jpg", in: dir)
        let b = try photo("b.jpg", in: dir)
        let originalA = try Data(contentsOf: a)

        let model = makeModel()
        model.add(urls: [a, b])
        try await waitUntil { model.jobs.count == 2 }

        model.compress()
        // A second press in the same turn must not start a parallel run.
        #expect(model.isCompressing)
        #expect(!model.canCompress)
        try await waitUntil { !model.isCompressing }

        #expect(model.jobs.allSatisfy { $0.isDone })
        #expect(model.completedCount == 2 && model.runCount == 2)
        let out = dir.appending(path: "compact")
        let written = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(written == ["a.jpg", "b.jpg"])
        #expect(try Data(contentsOf: a) == originalA)
        #expect(model.lastOutputFolder?.standardizedFileURL == out.standardizedFileURL)
    }

    /// With one output folder for everything, a result must not replace a
    /// listed original that happens to live there.
    @Test func resultNeverReplacesAnotherListedOriginal() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appending(path: "root", directoryHint: .isDirectory)
        let inside = try photo("Photo.jpg", in: root.appending(path: "compact", directoryHint: .isDirectory))
        let outside = try photo("photo.jpg", in: dir.appending(path: "elsewhere", directoryHint: .isDirectory))
        let insideBytes = try Data(contentsOf: inside)

        let model = makeModel()
        model.output.rootFolder = root
        model.add(urls: [outside, inside])
        try await waitUntil { model.jobs.count == 2 }
        model.compress()
        try await waitUntil { !model.isCompressing }

        #expect(model.jobs.allSatisfy { $0.isDone })
        #expect(try Data(contentsOf: inside) == insideBytes)
        // The two run side by side, so either may take the first free name.
        let results = Set(model.jobs.compactMap(\.outputURL).map { $0.lastPathComponent.lowercased() })
        #expect(results == ["photo 2.jpg", "photo 3.jpg"])
    }

    /// Without a folder name results go beside the originals, and a file
    /// already there under the suffixed name, an earlier result included,
    /// is never replaced.
    @Test func blankFolderNameWritesBesideWithoutReplacing() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try photo("a.jpg", in: dir)
        let taken = dir.appending(path: "a-shrunk.jpg")
        try Data("keep me".utf8).write(to: taken)

        let model = makeModel()
        model.output.outputFolderName = ""
        model.add(urls: [a])
        try await waitUntil { model.jobs.count == 1 }
        model.compress()
        try await waitUntil { !model.isCompressing }
        #expect(model.jobs[0].outputURL?.lastPathComponent == "a-shrunk 2.jpg")

        model.compress()
        try await waitUntil { !model.isCompressing }
        #expect(model.jobs[0].outputURL?.lastPathComponent == "a-shrunk 3.jpg")
        #expect(try Data(contentsOf: taken) == Data("keep me".utf8))
        let written = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(written == ["a-shrunk 2.jpg", "a-shrunk 3.jpg", "a-shrunk.jpg", "a.jpg"])
    }

    /// Editing several rows changes the touched field on each and leaves
    /// their other custom values alone.
    @Test func editingSeveralRowsChangesOnlyTheTouchedField() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = makeModel()
        model.add(urls: [try photo("a.jpg", in: dir), try photo("b.jpg", in: dir)])
        try await waitUntil { model.jobs.count == 2 }
        let (a, b) = (model.jobs[0].id, model.jobs[1].id)

        model.selection = [a]
        model.editedSettings.image.maxDimension = 1024
        model.selection = [b]
        model.editedSettings.image.format = .png
        model.selection = [a, b]
        model.editedSettings.image.quality = 0.5

        let first = model.settings(for: model.jobs[0]).image
        let second = model.settings(for: model.jobs[1]).image
        #expect(first.quality == 0.5 && second.quality == 0.5)
        #expect(first.maxDimension == 1024 && first.format == .original)
        #expect(second.maxDimension == 0 && second.format == .png)
    }

    /// A location on an unplugged drive is not forgotten when another
    /// output setting is saved in the meantime.
    @Test func offlineLocationSurvivesOtherOutputChanges() throws {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults, legacy: nil)
        let offline = URL(fileURLWithPath: "/Volumes/Unplugged-\(UUID().uuidString)/Shrunk")
        var saved = OutputSettings()
        saved.rootFolder = offline
        store.save(saved)

        func storedRoot() -> URL? {
            defaults.data(forKey: SettingsStore.outputKey)
                .flatMap { try? JSONDecoder().decode(OutputSettings.self, from: $0) }?.rootFolder
        }

        let model = makeModel(defaults: defaults)
        #expect(model.output.rootFolder == nil)
        model.output.outputFolderName = "small"
        #expect(storedRoot() == offline)

        // Picking a new location replaces it for good.
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.output.rootFolder = dir
        model.output.rootFolder = nil
        #expect(storedRoot() == nil)
    }

    /// A dropped folder adds every supported file inside it, skips hidden
    /// files and earlier results, and says how many files it passed over.
    @Test func folderDropAddsWhatItCanShrink() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = dir.appending(path: "Photos", directoryHint: .isDirectory)
        _ = try photo("Scan 10.jpg", in: photos)
        _ = try photo("Scan 2.jpg", in: photos.appending(path: "Trip", directoryHint: .isDirectory))
        _ = try photo(".hidden.jpg", in: photos)
        _ = try photo("old.jpg", in: photos.appending(path: "compact", directoryHint: .isDirectory))
        try Data("notes".utf8).write(to: photos.appending(path: "notes.txt"))

        let model = makeModel()
        model.add(urls: [photos])
        try await waitUntil { model.jobs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.jobs.map(\.name) == ["Scan 10.jpg", "Scan 2.jpg"])
        #expect(model.log.map(\.text) == ["Skipped 1 file in the folder that Shrinkage can't shrink."])
        #expect(model.logCounts == LogCounts(model.log) && model.logCounts.warning == 1)
    }

    @Test func oldStagingFilesAreSweptAndFreshOnesKept() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appending(path: "\(Leftovers.stagingPrefix)old.pdf")
        let fresh = dir.appending(path: "\(Leftovers.stagingPrefix)fresh.pdf")
        let result = dir.appending(path: "result.pdf")
        for url in [old, fresh, result] { try Data("x".utf8).write(to: url) }
        let longAgo = Date().addingTimeInterval(-2 * Leftovers.minimumAge)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: result.path)

        Leftovers.sweepStaging(in: dir)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == [fresh.lastPathComponent, "result.pdf"])
    }

    // MARK: Locked and protected files

    /// A JPEG saved at low quality, so re-encoding at full quality with
    /// Keep metadata on comes out larger and the original is copied.
    private func lowQualityJPEG(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, Fixtures.makeImage(width: 200, height: 150), [
            kCGImageDestinationLossyCompressionQuality: 0.1,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func setLocked(_ url: URL, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: url.path)
    }

    /// A result takes the original's created and modified dates, so it
    /// sorts beside it; without Keep metadata it is dated when it was made.
    @Test(arguments: [true, false])
    func resultTakesTheOriginalsDates(keep: Bool) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try lowQualityJPEG("old.jpg", in: dir)
        let created = Date(timeIntervalSince1970: 1_560_000_000)
        let modified = Date(timeIntervalSince1970: 1_570_000_000)
        try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: original.path)

        let model = makeModel()
        model.backendSettings.image.keepMetadata = keep
        model.add(urls: [original])
        try await waitUntil { model.jobs.count == 1 && model.jobs[0].status != .estimating }
        model.compress()
        try await waitUntil { !model.isCompressing }
        let result = try #require(model.jobs[0].outputURL)
        let attributes = try FileManager.default.attributesOfItem(atPath: result.path)
        let resultCreated = try #require(attributes[.creationDate] as? Date)
        let resultModified = try #require(attributes[.modificationDate] as? Date)
        if keep {
            #expect(abs(resultCreated.timeIntervalSince(created)) < 1)
            #expect(abs(resultModified.timeIntervalSince(modified)) < 1)
        } else {
            #expect(resultModified.timeIntervalSinceNow > -60)
        }
    }

    /// A locked file where the result would go is left alone.
    @Test func lockedFileInTheWayIsKept() async throws {
        let dir = try scratch()
        let out = dir.appending(path: "compact", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let inTheWay = out.appending(path: "a.jpg")
        try Data("mine".utf8).write(to: inTheWay)
        try setLocked(inTheWay, true)
        defer {
            try? setLocked(inTheWay, false)
            try? FileManager.default.removeItem(at: dir)
        }

        let model = makeModel()
        model.add(urls: [try photo("a.jpg", in: dir)])
        try await waitUntil { model.jobs.count == 1 }
        model.compress()
        try await waitUntil { !model.isCompressing }
        #expect(model.jobs[0].outputURL?.lastPathComponent == "a 2.jpg")
        #expect(try Data(contentsOf: inTheWay) == Data("mine".utf8))
    }
}
