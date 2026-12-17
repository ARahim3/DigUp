import Foundation
import Testing
@testable import DigUpKit

/// Files that are only in the cloud (`IndexOptions.fetchCloud`): the crawl takes placeholders in or leaves them
/// out, estimates never open one, and reading downloads it and makes it a placeholder again.
@Suite final class CloudFilesTests {
    let folder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = caches.appendingPathComponent("DigUpTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    var root: URL { folder.appendingPathComponent("root") }

    func file(_ name: String, bytes: Int = 1) throws -> String {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(name)
        try Data(repeating: 0, count: bytes).write(to: url)
        return url.path
    }

    /// The walk's facts for these names: every one a cloud placeholder of `sizes` (1 byte by default). Other paths
    /// are what the file system says.
    func placeholders(_ names: Set<String>, sizes: [String: Int64] = [:]) -> (String) -> FileInfo? {
        { path in
            let name = (path as NSString).lastPathComponent
            guard names.contains(name) else { return nil }
            return FileInfo(isRegular: true, size: sizes[name] ?? 1, mtime: 1, inode: 1, device: 1, dataless: true)
        }
    }

    @Test func placeholdersAreReadOnlyWhenAsked() throws {
        _ = try file("a.jpg")
        _ = try file("b.png")
        let info = placeholders(["a.jpg", "b.png"])

        let off = Crawler.crawl([root], options: IndexOptions(), progress: nil, info: info)
        #expect(off.candidates.isEmpty)
        #expect(off.cloudOnly[root.path] == 2)
        #expect(off.leftOut[root.path]?["in the cloud, not downloaded"] == 2)

        var options = IndexOptions()
        options.fetchCloud = true
        let on = Crawler.crawl([root], options: options, progress: nil, info: info)
        #expect(on.candidates.count == 2)
        #expect(on.candidates.filter(\.dataless).count == 2)
        #expect(on.cloudOnly[root.path] == 2)   // the apps say how many either way
        #expect(on.leftOut[root.path]?["in the cloud, not downloaded"] == nil)
    }

    @Test func placeholdersOverTheSizeCapStayOut() throws {
        _ = try file("big.jpg")
        var options = IndexOptions()
        options.fetchCloud = true
        options.maxCloudBytes = 100
        let report = Crawler.crawl([root], options: options, progress: nil,
                                   info: placeholders(["big.jpg"], sizes: ["big.jpg": 101]))
        #expect(report.candidates.isEmpty)
        #expect(report.cloudOnly[root.path] == 1)
        #expect(report.leftOut[root.path]?["in the cloud, over the size limit"] == 1)
    }

    @Test func theCodeIndexNeverFetchesPlaceholders() throws {
        _ = try file("main.swift")
        var options = IndexOptions()
        options.code = true
        options.fetchCloud = true
        let report = Crawler.crawl([root], options: options, progress: nil, info: placeholders(["main.swift"]))
        #expect(report.candidates.isEmpty)
        #expect(report.cloudOnly.isEmpty)   // the code index has its own tab and no cloud count
        #expect(report.leftOut[root.path]?["in the cloud, not downloaded"] == 1)
    }

    @Test func estimatesTakeAPlaceholderByItsSize() {
        // Pages are never counted by opening a placeholder: 500 KB is 10 pages at 50 KB a page.
        let file = Candidate(path: "/nowhere/a.pdf", kind: .pdf, size: 500_000, mtime: 1, inode: 1, device: 1,
                             dataless: true)
        let estimate = Estimator.estimate([file], options: IndexOptions())
        #expect(estimate.files[.pdf] == 1)
        #expect(estimate.pdfPagesTotal == 10)
        #expect(estimate.pdfPages == 10)
        #expect(estimate.seconds > 0)
    }

    // MARK: Reading

    #if os(macOS)
    @Test func timedOutReadCleansUpAfterCloseAndRetriesBusyFile() throws {
        let path = try file("late.pdf")
        let original = try #require(FileSystem.info(of: path))
        let close = DispatchSemaphore(value: 0)
        let busy = DispatchSemaphore(value: 0)
        busy.signal()
        let removed = DispatchSemaphore(value: 0)
        let ok = FileSystem.readPlaceholder(path, original: original, timeout: 1,
                                            queue: DispatchQueue(label: "test.blockedRead"), removeDownload: { _ in
            if busy.wait(timeout: .now()) == .success { return false }
            removed.signal()
            return true
        }) {
            _ = close.wait(timeout: .now() + 10)
        }
        #expect(!ok)
        #expect(removed.wait(timeout: .now()) == .timedOut)
        close.signal()
        #expect(removed.wait(timeout: .now() + 3) == .success)
    }

    @Test func downloadRejectsMissingFilesAndLinks() throws {
        let path = try file("local.txt")
        let link = root.appendingPathComponent("link.txt").path
        #expect(!FileSystem.download(link, timeout: 1))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        #expect(!FileSystem.download(link, timeout: 1))
        #expect(!URL(fileURLWithPath: link).canPreviewLocally)
        #expect(URL(fileURLWithPath: path).canPreviewLocally)
        #expect(FileSystem.download(path, timeout: 1))
    }

    /// Opt in with DIGUP_TEST_PLACEHOLDER pointing to a disposable, already uploaded,
    /// cloud-only file. A fake provider can't reproduce iCloud re-downloading it later.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DIGUP_TEST_PLACEHOLDER"] != nil))
    func evictionSticksAfterAnOnDemandRead() throws {
        let path = try #require(ProcessInfo.processInfo.environment["DIGUP_TEST_PLACEHOLDER"])
        let original = try #require(FileSystem.info(of: path))
        try #require(original.isRegular && original.dataless)
        let url = URL(fileURLWithPath: path)
        #expect(!url.canPreviewLocally)
        let reader = CloudReader()
        guard case .local(ours: true) = reader.materialize(path, size: original.size) else {
            Issue.record("could not download the test placeholder")
            return
        }
        #expect(url.canPreviewLocally)
        reader.evict(path)
        reader.finishPass()
        #expect(!url.canPreviewLocally)
        try #require(FileSystem.info(of: path)?.dataless == true)
        Thread.sleep(forTimeInterval: 10)
        #expect(FileSystem.info(of: path)?.dataless == true)
    }
    #endif

    final class FakeCloudAccess: CloudFileAccess, @unchecked Sendable {
        var dataless: Set<String>
        var failing = false
        var downloaded: [String] = []
        var evicted: [String] = []
        var busyAttempts = 0

        init(dataless: Set<String>) {
            self.dataless = dataless
        }

        func isDataless(_ path: String) -> Bool { dataless.contains(path) }

        func download(_ path: String, timeout: TimeInterval) -> Bool {
            downloaded.append(path)
            guard !failing else { return false }
            dataless.remove(path)
            return true
        }

        func evict(_ path: String) -> Bool {
            evicted.append(path)
            if evicted.count <= busyAttempts { return false }
            dataless.insert(path)
            return true
        }
    }

    @Test func busyFileIsRetriedUntilEvicted() throws {
        let path = try file("busy.pdf")
        let access = FakeCloudAccess(dataless: [path])
        access.busyAttempts = 2
        let reader = CloudReader()
        reader.access = access
        var events: [String] = []
        reader.report = { _, state in events.append(state) }
        _ = reader.materialize(path, size: 1)
        reader.evict(path)
        reader.retryEvictions()
        reader.finishPass()
        #expect(access.evicted.count == 3)
        #expect(access.isDataless(path))
        #expect(events == ["downloaded", "evict deferred", "evicted"])
    }

    @Test func changedFileIsLeftLocalOnRetry() throws {
        let path = try file("edited.pdf")
        let access = FakeCloudAccess(dataless: [path])
        access.busyAttempts = 1
        let reader = CloudReader()
        reader.access = access
        _ = reader.materialize(path, size: 1)
        reader.evict(path)
        _ = try file("edited.pdf", bytes: 20)
        reader.retryEvictions()
        #expect(access.evicted == [path])
    }

    @Test func aPlaceholderIsDownloadedOnceAndEvictedAfterReading() {
        let access = FakeCloudAccess(dataless: ["/cloud/a.jpg"])
        let reader = CloudReader()
        reader.access = access
        var reports: [String] = []
        reader.report = { _, state in reports.append(state) }

        guard case .local(let ours) = reader.materialize("/cloud/a.jpg", size: 10) else {
            Issue.record("the placeholder didn't come")
            return
        }
        #expect(ours)
        reader.evict("/cloud/a.jpg")
        #expect(access.downloaded == ["/cloud/a.jpg"])
        #expect(access.evicted == ["/cloud/a.jpg"])
        #expect(reports == ["downloaded", "evicted"])
    }

    @Test func aFileThatIsAlreadyHereIsLeftAlone() {
        let access = FakeCloudAccess(dataless: [])
        let reader = CloudReader()
        reader.access = access
        guard case .local(let ours) = reader.materialize("/cloud/a.jpg", size: 10) else {
            Issue.record("a local file must be ready")
            return
        }
        #expect(!ours)   // someone else downloaded it: not ours to evict
        #expect(access.downloaded.isEmpty)
    }

    @Test func aFailedDownloadHoldsTheRestBack() {
        let access = FakeCloudAccess(dataless: ["/cloud/a.jpg", "/cloud/b.jpg"])
        access.failing = true
        let reader = CloudReader()
        reader.access = access

        guard case .failed(let first) = reader.materialize("/cloud/a.jpg", size: 10) else {
            Issue.record("a failed download must fail")
            return
        }
        #expect(first == "in the cloud: download failed")
        guard case .failed(let second) = reader.materialize("/cloud/b.jpg", size: 10) else {
            Issue.record("the next placeholder must wait")
            return
        }
        #expect(second == "in the cloud: waiting for the network")
        #expect(access.downloaded == ["/cloud/a.jpg"])   // the second wasn't tried
    }

    @Test func aCloudFileIsEvictedOnceItHasBeenRead() throws {
        let pictures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Pictures")
        let source = pictures.appendingPathComponent("pattern-o6.jpg")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("photo.jpg").path
        try FileManager.default.copyItem(at: source, to: URL(fileURLWithPath: path))
        let facts = try #require(FileSystem.info(of: path))

        let record = FileRecord(id: 1, path: path, kind: .image, size: facts.size, mtime: facts.mtime,
                                inode: facts.inode, device: facts.device, state: "pending", detail: nil)
        let access = FakeCloudAccess(dataless: [path])
        let reader = CloudReader()
        reader.access = access
        let scratch = folder.appendingPathComponent("scratch")
        let prepared = Indexer.prepare(Indexer.Job(files: [record]), options: IndexOptions(), into: scratch,
                                       cloud: reader)
        #expect(prepared.outcomes.isEmpty)
        #expect(access.evicted == [path])   // downloaded for reading, then a placeholder again
    }

    @Test func aFailedCloudDownloadIsRetriedByTheNextSync() throws {
        _ = try file("a.jpg", bytes: 1024)
        let store = try IndexStore(directory: folder.appendingPathComponent("index"))
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { FakeEmbedder() })
        let first = try indexer.sync([root])
        #expect(first.added == 1)

        let rows = try store.files(under: [root.path])
        let row = try #require(rows.first)
        try store.finish(row.id, state: "failed", detail: "in the cloud: download failed")
        let second = try indexer.sync([root])
        #expect(second.retried == 1)
        #expect(try store.files(under: [root.path]).first?.state == "pending")
    }
}
