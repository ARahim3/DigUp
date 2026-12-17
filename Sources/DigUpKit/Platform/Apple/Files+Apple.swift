// File kinds, the file system and metadata on macOS: Uniform Type Identifiers, the screenshot xattr, iCloud placeholders,
// Spotlight's page counts and durations. Platform/Portable has the same names for Linux and Windows.
#if canImport(UniformTypeIdentifiers)
import CoreGraphics
import CoreServices
import Foundation
import UniformTypeIdentifiers

extension Rules {
    public static func classify(_ url: URL, type: UTType?, options: IndexOptions) -> Classification {
        let ext = url.pathExtension.lowercased()
        if options.excludedExtensions.contains(ext) { return .skip("excluded type") }
        if protectedExtensions.contains(ext) { return .skip("copy-protected") }
        // .ts / .mts are usually TypeScript, which Spotlight calls MPEG-2 video. Only a real transport stream is video.
        if ext == "ts" || ext == "mts" || ext == "m2ts" {
            // The look inside would download a cloud placeholder; the crawl leaves placeholders alone anyway.
            if FileSystem.info(of: url.path)?.dataless == true { return .skip("in the cloud, not downloaded") }
            if isMPEGTransportStream(url) { return .index(.video) }
            return options.includeCode ? .index(.doc) : .skip("code or data file")
        }
        if docExtensions.contains(ext) { return .index(.doc) }
        if codeExtensions.contains(ext) { return options.includeCode ? .index(.doc) : .skip("code or data file") }
        guard let type else { return .ignore }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) {
            return options.includeCode ? .index(.doc) : .skip("code or data file")
        }
        if type.conforms(to: .pdf) { return .index(.pdf) }
        if type.conforms(to: .image) { return .index(isScreenshot(url) ? .screenshot : .image) }
        if type.conforms(to: .movie) { return .index(.video) }
        if type.conforms(to: .audio) { return .index(.audio) }
        return .ignore
    }

    /// What the crawl asks, with the type among the file's resource values.
    static func classify(_ url: URL, values: URLResourceValues?, options: IndexOptions) -> Classification {
        classify(url, type: values?.contentType, options: options)
    }

    /// Whether a change the folder watcher reports at `path` can change what's indexed: a folder (created, moved or
    /// removed with what's in it), or a file of a type the crawl indexes that isn't inside a bundle (which the crawl
    /// skips whole). A database rewritten every few seconds asked for a full sync each time, which found nothing new
    /// and took minutes on a big folder: MongoDB's diagnostic.data on the Desktop kept the helper busy all day.
    public static func changeMayMatter(_ path: String, isFolder: Bool, excludedExtensions: Set<String>) -> Bool {
        let url = URL(fileURLWithPath: path)
        // Only folders with an extension can be bundles, so most changes ask the file system nothing.
        var folder = isFolder ? url : url.deletingLastPathComponent()
        while folder.path != "/" {
            if !folder.pathExtension.isEmpty,
               (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                return false
            }
            folder.deleteLastPathComponent()
        }
        if isFolder { return true }
        var options = IndexOptions()
        options.excludedExtensions = excludedExtensions
        if case .index = classify(url, type: UTType(filenameExtension: url.pathExtension), options: options) {
            return true
        }
        return false
    }

    /// macOS's screenshot marker, an extended attribute that survives moves and copies.
    static func hasScreenshotMarker(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }
}

extension URL {
    /// Automatic result previews may read local files only. Check at display time because
    /// a file can be evicted after indexing, or downloaded by the user since then.
    package var canPreviewLocally: Bool {
        guard isFileURL, let info = FileSystem.info(of: path) else { return false }
        return info.isRegular && !info.dataless
    }
}

enum FileSystem {
    /// Downloading cloud placeholders to read them is a Mac feature.
    static let canFetchCloud = true

    /// Ask File Provider for the contents through an ordinary read. An explicit
    /// startDownloadingUbiquitousItem request can outlive a successful eviction on iCloud
    /// and bring the file back seconds later, even with no other readers.
    static func download(_ path: String, timeout: TimeInterval) -> Bool {
        guard let original = info(of: path), original.isRegular else { return false }
        guard original.dataless else { return true }

        // Opening a placeholder can itself block. Wait for the descriptor to close before
        // returning so it can't hold the file open when the extractor finishes.
        return readPlaceholder(path, original: original, timeout: timeout, removeDownload: evict) {
            let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var byte: UInt8 = 0
            _ = Darwin.read(fd, &byte, 1)
        }
    }

    static func readPlaceholder(_ path: String, original: FileInfo, timeout: TimeInterval,
                                queue: DispatchQueue = .global(qos: .utility),
                                removeDownload: @escaping @Sendable (String) -> Bool,
                                read: @escaping @Sendable () -> Void) -> Bool {
        let finished = DispatchSemaphore(value: 0)
        let request = DispatchWorkItem {
            read()
            finished.signal()
        }
        queue.async(execute: request)
        guard request.wait(timeout: .now() + timeout) == .success else {
            // Cancellation only prevents queued work. A blocked open/read can still
            // materialize the file. Wait for close before retrying a busy provider.
            request.cancel()
            request.notify(queue: queue) {
                guard finished.wait(timeout: .now()) == .success else { return }
                for delay in [0, 0.25, 1, 2] {
                    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                    guard let current = info(of: path), current.isRegular, !current.dataless,
                          current.device == original.device, current.inode == original.inode,
                          current.size == original.size, current.mtime == original.mtime else { return }
                    if removeDownload(path) { return }
                }
            }
            return false
        }
        guard let current = info(of: path) else { return false }
        return current.isRegular && !current.dataless && current.device == original.device
            && current.inode == original.inode
    }

    /// Makes a file that was downloaded to be read a placeholder again, as "Optimize Mac Storage" would have. False
    /// when its provider declined; the file then stays local, as it was before `fetchCloud` read it.
    static func evict(_ path: String) -> Bool {
        (try? FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: path))) != nil
    }

    /// What the crawl asks of each URL. Not iCloud's download status: in a File Provider folder (iCloud Drive, Google
    /// Drive, OneDrive…) that's a round trip to the provider for every entry, about 1.2 ms against 0.02 ms without, which
    /// made a sync over a few hundred thousand entries take ten minutes. A file that isn't downloaded is `dataless`
    /// (`info`) on every macOS DigUp runs on.
    static let crawlKeys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentTypeKey]

    /// An app, a framework, a library bundle: one thing to the Finder, skipped whole.
    static func isPackage(_ url: URL, _ values: URLResourceValues?) -> Bool {
        values?.isPackage == true
    }

    /// The file's own facts, without following a link. `dataless`: a placeholder ("Optimize Mac Storage", File Providers)
    /// whose contents would be downloaded on read.
    static func info(of path: String) -> FileInfo? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileInfo(isRegular: (info.st_mode & S_IFMT) == S_IFREG, size: Int64(info.st_size),
                        mtime: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9,
                        inode: UInt64(info.st_ino), device: UInt64(bitPattern: Int64(info.st_dev)),
                        dataless: info.st_flags & 0x4000_0000 != 0)   // SF_DATALESS
    }

    /// The folder opens for listing (macOS's Files and Folders privacy says no here, and may ask first). Cheaper than
    /// listing it: a cloud folder's top level can hold thousands of entries the provider answers for one by one.
    static func canList(_ path: String) -> Bool {
        guard let dir = opendir(path) else { return false }
        closedir(dir)
        return true
    }

    /// A git that's really installed (Xcode's, the command line tools', Homebrew's). /usr/bin/git on a Mac without the
    /// developer tools only asks to install them.
    static let git: String? = {
        var candidates: [String] = []
        if let developer = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
            candidates.append(developer + "/usr/bin/git")
        }
        candidates += ["/Library/Developer/CommandLineTools/usr/bin/git",
                       "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git",
                       "/usr/local/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()
}

extension Estimator {
    static func pages(of path: String) -> Int {
        if let pages = spotlight(path, kMDItemNumberOfPages), pages > 0 { return Int(pages) }
        return CGPDFDocument(URL(fileURLWithPath: path) as CFURL)?.numberOfPages ?? 1
    }

    static func duration(of path: String) -> Double {
        if let seconds = spotlight(path, kMDItemDurationSeconds), seconds > 0 { return seconds }
        return MediaInfo.duration(of: URL(fileURLWithPath: path)) ?? 0
    }

    private static func spotlight(_ path: String, _ attribute: CFString) -> Double? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return (MDItemCopyAttribute(item, attribute) as? NSNumber)?.doubleValue
    }
}
#endif
