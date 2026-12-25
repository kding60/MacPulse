import Foundation
import IOKit

// MARK: - Storage & Junk Models

struct StorageCategory: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bytes: UInt64
    let colorHex: String
}

struct StorageSnapshot: Equatable, Sendable {
    let totalBytes: UInt64
    let availableBytes: UInt64
    let usedBytes: UInt64
    var trashBytes: UInt64? // nil until measured
    var trashAccessDenied: Bool
    let ssdHealthPercent: Int?
    let ssdTempCelsius: Double?
    let categories: [StorageCategory]
    let hasBreakdown: Bool
    /// Free without macOS clearing anything; `availableBytes` also counts what it can clear on demand.
    var freeNowBytes: UInt64 = 0
    var purgeableBytes: UInt64 { availableBytes > freeNowBytes ? availableBytes - freeNowBytes : 0 }

    static let empty = StorageSnapshot(
        totalBytes: 0, availableBytes: 0, usedBytes: 0, trashBytes: nil,
        trashAccessDenied: false, ssdHealthPercent: nil, ssdTempCelsius: nil,
        categories: [], hasBreakdown: false
    )
}

struct JunkCategory: Identifiable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let paths: [URL]
    var bytes: UInt64
    var isSelected: Bool
}

// MARK: - Storage & Safe Junk Service

final class StorageCleanerService: @unchecked Sendable {
    private let fm = FileManager.default

    /// Protected or separately-managed entries inside ~/Library/Caches that must not be swept by the generic app caches.
    private static let protectedCachePrefixes = [
        "com.apple.",
        "CloudKit",
        "GeoServices",
        "FamilyCircle",
        "PassKit"
    ]

    private static let excludedCacheNames: Set<String> = [
        "Homebrew",
        "pip",
        "ms-playwright"
    ]

    static func isCrashReportFolder(name: String) -> Bool {
        name == "CrashReporter" || name.hasPrefix("DiagnosticReports")
    }

    static func isSafeCacheEntry(name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return false }
        if excludedCacheNames.contains(name) { return false }
        for prefix in protectedCachePrefixes where name.hasPrefix(prefix) {
            return false
        }
        return true
    }

    /// Instant volume capacity lookup (<0.1ms, zero directory traversal).
    func collectVolumeCapacity(preserving previous: StorageSnapshot) -> StorageSnapshot {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        let values = try? rootURL.resourceValues(forKeys: keys)
        let total = UInt64(values?.volumeTotalCapacity ?? 0)
        let available = UInt64(values?.volumeAvailableCapacityForImportantUsage ?? Int64(values?.volumeAvailableCapacity ?? 0))
        let used = total > available ? (total - available) : 0

        return StorageSnapshot(
            totalBytes: total,
            availableBytes: available,
            usedBytes: used,
            trashBytes: previous.trashBytes,
            trashAccessDenied: previous.trashAccessDenied,
            ssdHealthPercent: previous.ssdHealthPercent,
            ssdTempCelsius: previous.ssdTempCelsius,
            categories: previous.categories,
            hasBreakdown: previous.hasBreakdown,
            freeNowBytes: UInt64(max(0, values?.volumeAvailableCapacity ?? 0))
        )
    }

    /// Full directory breakdown (only invoked when opening StorageDetailView).
    func collectStorageOverview(trash: (bytes: UInt64, accessDenied: Bool)) -> StorageSnapshot {
        let base = collectVolumeCapacity(preserving: .empty)
        let total = base.totalBytes
        let available = base.availableBytes
        let used = base.usedBytes

        let home = fm.homeDirectoryForCurrentUser

        let appsBytes = directorySize(URL(fileURLWithPath: "/Applications"))
        let docsBytes = directorySize(home.appendingPathComponent("Documents"))
            + directorySize(home.appendingPathComponent("Desktop"))
        let downloadsBytes = directorySize(home.appendingPathComponent("Downloads"))
        let mediaBytes = directorySize(home.appendingPathComponent("Movies"))
            + directorySize(home.appendingPathComponent("Pictures"))
            + directorySize(home.appendingPathComponent("Music"))
        let devBytes = directorySize(home.appendingPathComponent("Library/Developer"))

        let accounted = appsBytes + docsBytes + downloadsBytes + mediaBytes + devBytes
        let otherBytes = used > accounted ? (used - accounted) : 0

        let categories: [StorageCategory] = [
            StorageCategory(id: "apps", name: "Applications", bytes: appsBytes, colorHex: "#5C95FF"),
            StorageCategory(id: "docs", name: "Documents", bytes: docsBytes, colorHex: "#56C7DE"),
            StorageCategory(id: "media", name: "Media", bytes: mediaBytes, colorHex: "#3DDBA3"),
            StorageCategory(id: "downloads", name: "Downloads", bytes: downloadsBytes, colorHex: "#D3A6FF"),
            StorageCategory(id: "dev", name: "Developer", bytes: devBytes, colorHex: "#A08CFF"),
            StorageCategory(id: "other", name: "System and other", bytes: otherBytes, colorHex: "#7B80A0")
        ].filter { $0.bytes > 0 }

        let smart = readNVMeSMART()

        return StorageSnapshot(
            totalBytes: total,
            availableBytes: available,
            usedBytes: used,
            trashBytes: trash.bytes,
            trashAccessDenied: trash.accessDenied,
            ssdHealthPercent: smart.health,
            ssdTempCelsius: smart.tempC,
            categories: categories,
            hasBreakdown: true,
            freeNowBytes: base.freeNowBytes
        )
    }

    func measureTrash() -> (bytes: UInt64, accessDenied: Bool) {
        let trashURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let entries = try? fm.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: []) else {
            return (0, true)
        }
        return (entries.reduce(UInt64(0)) { $0 + directorySize($1) }, false)
    }

    func scanJunkCategories() -> [JunkCategory] {
        let home = fm.homeDirectoryForCurrentUser
        var items: [JunkCategory] = []

        // 1. App caches (excluding protected Apple system caches)
        let cachesDir = home.appendingPathComponent("Library/Caches")
        if let entries = try? fm.contentsOfDirectory(at: cachesDir, includingPropertiesForKeys: nil, options: []) {
            let safeEntries = entries.filter { Self.isSafeCacheEntry(name: $0.lastPathComponent) }
            let total = safeEntries.reduce(UInt64(0)) { $0 + directorySize($1) }
            items.append(JunkCategory(
                id: "user_caches",
                name: "App caches",
                subtitle: "~/Library/Caches (non-Apple)",
                paths: safeEntries,
                bytes: total,
                isSelected: true
            ))
        }

        // 2. User Logs (keeping crash reports, which are not regenerable)
        let logsDir = home.appendingPathComponent("Library/Logs")
        if let entries = try? fm.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: nil, options: [])
            .filter({ !Self.isCrashReportFolder(name: $0.lastPathComponent) }) {
            let total = entries.reduce(UInt64(0)) { $0 + directorySize($1) }
            items.append(JunkCategory(
                id: "user_logs",
                name: "App logs",
                subtitle: "~/Library/Logs (keeps crash reports)",
                paths: entries,
                bytes: total,
                isSelected: true
            ))
        }

        // 3. Trash
        let trashDir = home.appendingPathComponent(".Trash")
        if let entries = try? fm.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil, options: []) {
            let total = entries.reduce(UInt64(0)) { $0 + directorySize($1) }
            items.append(JunkCategory(
                id: "trash",
                name: "Trash",
                subtitle: "Your deleted files, not regenerable",
                paths: entries,
                bytes: total,
                isSelected: false
            ))
        }

        // 4. Optional Developer Caches (only shown if present on disk)
        let devTargets: [(id: String, name: String, relPath: String)] = [
            ("xcode_dd", "Xcode DerivedData", "Library/Developer/Xcode/DerivedData"),
            ("homebrew", "Homebrew cache", "Library/Caches/Homebrew"),
            ("npm", "npm cache", ".npm/_cacache"),
            ("pip", "pip cache", "Library/Caches/pip")
        ]

        for target in devTargets {
            let url = home.appendingPathComponent(target.relPath)
            guard fm.fileExists(atPath: url.path) else { continue }
            let entries = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])) ?? []
            let total = entries.reduce(UInt64(0)) { $0 + directorySize($1) }
            if total > 1_000_000 { // > 1 MB
                items.append(JunkCategory(
                    id: target.id,
                    name: target.name,
                    subtitle: "~/" + target.relPath,
                    paths: entries,
                    bytes: total,
                    isSelected: false // Opt-in for dev caches
                ))
            }
        }

        return items
    }

    func cleanCategories(_ categories: [JunkCategory]) -> UInt64 {
        var freed: UInt64 = 0
        for cat in categories where cat.isSelected {
            for url in cat.paths {
                let sz = directorySize(url)
                do {
                    try fm.removeItem(at: url)
                    freed += sz
                } catch {
                    // Skip locked/in-use files cleanly
                    continue
                }
            }
        }
        return freed
    }

    func emptyTrash() -> UInt64 {
        let trashDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let entries = try? fm.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil, options: []) else {
            return 0
        }
        var freed: UInt64 = 0
        for url in entries {
            let sz = directorySize(url)
            if (try? fm.removeItem(at: url)) != nil {
                freed += sz
            }
        }
        return freed
    }

    // MARK: - Helpers

    /// Allocated size of a file or a whole directory tree, counting hard-linked files once.
    /// Does not follow symlinks, cross volumes, or download iCloud files.
    /// Can take several seconds for large trees: keep it off the telemetry queue.
    func directorySize(_ url: URL) -> UInt64 {
        guard let path = strdup(url.path) else { return 0 }
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(stream) }

        // Listing a folder that lives only in iCloud would otherwise fetch it.
        let icloudPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(0, icloudPolicy)) }

        var seenHardLinks = Set<UInt64>() // inodes; FTS_XDEV keeps us on one volume
        var total: UInt64 = 0
        while let entry = fts_read(stream) {
            guard entry.pointee.fts_info == UInt16(FTS_F), let info = entry.pointee.fts_statp else { continue }
            if info.pointee.st_nlink > 1, !seenHardLinks.insert(UInt64(info.pointee.st_ino)).inserted { continue }
            total += UInt64(info.pointee.st_blocks) * 512
        }
        return total
    }

    private func readNVMeSMART() -> (health: Int?, tempC: Double?) {
        // shortcut: reads IOKit NVMe SMART properties if exposed by AppleANS; falls back cleanly to nil when sandboxed/restricted.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IONVMeBlockStorageDevice"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }
        if let props = IORegistryEntryCreateCFProperty(service, "SMART Data" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
            let pctUsed = props["Percentage Used"] as? Int
            let health = pctUsed.map { max(0, 100 - $0) }
            let temp = (props["Temperature"] as? Double)
            return (health, temp)
        }
        return (nil, nil)
    }
}
