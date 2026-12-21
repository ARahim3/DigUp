import AppKit
import DigUpKit

struct QuickAnswer {
    let value: String?
    let detail: String
}

/// Fetch the same public table for every request. No terms, amounts or identifiers leave the panel.
enum CurrencyRates {
    static let key = "launcherRates"
    static let refreshed = "launcherRateFetch"
    static var retryAfter = Date.distantPast

    static func answer(_ n: Double, _ from: String, _ to: String) async -> QuickAnswer {
        let store = AppSettings.defaults
        let fetched = store.object(forKey: refreshed) as? Date ?? .distantPast
        var table = store.data(forKey: key).flatMap { try? JSONDecoder().decode(RateTable.self, from: $0) }
        var stale = Date().timeIntervalSince(fetched) > 86400
        let online = store.object(forKey: "currencyOnline") as? Bool ?? true
        if online && stale && Date() >= retryAfter {
            do {
                let request = URLRequest(
                    url: URL(string: "https://api.frankfurter.dev/v1/latest")!,
                    cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
                let (data, response) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 32768,
                    let new = try? JSONDecoder().decode(RateTable.self, from: data),
                    new.exchange(1, from: "USD", to: "ILS") != nil
                else { throw URLError(.badServerResponse) }
                store.set(data, forKey: key)
                store.set(Date(), forKey: refreshed)
                table = new
                stale = false
            } catch {
                if !Task.isCancelled { retryAfter = Date().addingTimeInterval(300) }
            }
        }
        guard let table, let result = table.exchange(n, from: from, to: to) else {
            return QuickAnswer(
                value: nil,
                detail: online
                    ? "Rates unavailable. Try again later." : "Enable currency downloads in Settings → General.")
        }
        let detail = (stale ? "Stale cache · " : "") + "Frankfurter · " + table.date
        return QuickAnswer(value: String(format: "%.2f %@", result, to), detail: detail)
    }
}

enum SettingsLinks {
    static let panes: [(title: String, aliases: [String], id: String)] = [
        ("Wi-Fi", ["wifi", "wi-fi", "רשת אלחוטית"], "wifi-settings-extension"),
        ("Bluetooth", ["bluetooth", "בלוטות"], "BluetoothSettings"),
        ("Displays", ["display", "displays", "מסכים"], "Displays-Settings.extension"),
        ("Sound", ["sound", "audio", "שמע"], "Sound-Settings.extension"),
        ("Keyboard", ["keyboard", "מקלדת"], "Keyboard-Settings.extension"),
        ("Battery", ["battery", "סוללה"], "Battery-Settings.extension"),
        ("Network", ["network", "רשת"], "Network-Settings.extension"),
        (
            "Privacy & Security", ["privacy", "security", "privacy & security", "פרטיות"],
            "settings.PrivacySecurity.extension"
        ),
        ("Notifications", ["notifications", "עדכונים"], "Notifications-Settings.extension"),
        ("Trackpad", ["trackpad"], "Trackpad-Settings.extension"),
        ("General", ["general", "כללי"], "SystemSettings.GeneralSettings"),
    ]

    static func match(_ variants: [String]) -> ResultRow? {
        for variant in variants {
            let text = variant.lowercased()
            let term = text.hasPrefix("settings ") ? String(text.dropFirst(9)) : text
            if let pane = panes.first(where: { $0.aliases.contains(term) }) {
                return ResultRow(
                    local: URL(fileURLWithPath: "/System/Applications/System Settings.app"),
                    pane: pane.title, link: URL(string: "x-apple.systempreferences:com.apple." + pane.id))
            }
        }
        return nil
    }
}

/// Short-lived, local Spotlight query. Keep exact results independent of broad substring matches.
final class MetadataNames: NSObject {
    private var running: NSMetadataQuery?
    private var timeout: Task<Void, Never>?
    private var completion: (([String]) -> Void)?

    func stop() {
        timeout?.cancel()
        timeout = nil
        if let running {
            NotificationCenter.default.removeObserver(
                self, name: .NSMetadataQueryDidFinishGathering, object: running)
            running.stop()
        }
        running = nil
        completion = nil
    }

    func start(_ names: FilenameMatches, partial: Bool, receive: @escaping ([String]) -> Void) {
        stop()
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryLocalComputerScope]
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemDateAddedKey, ascending: false)]
        // Spotlight raises an Objective-C exception for a one-child compound predicate.
        let predicates: [NSPredicate]
        if partial {
            predicates = names.partials.map { words in
                let parts = words.map { NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, $0) }
                return parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
            }
        } else {
            predicates = names.variants.map { NSPredicate(format: "%K ==[cd] %@", NSMetadataItemFSNameKey, $0) }
        }
        guard let first = predicates.first else { return }
        q.predicate = predicates.count == 1 ? first : NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        completion = receive
        running = q
        NotificationCenter.default.addObserver(
            self, selector: #selector(done(_:)),
            name: .NSMetadataQueryDidFinishGathering, object: q)
        guard q.start() else {
            stop()
            return
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.finish() }
        }
    }

    @objc private func done(_ notification: Notification) {
        guard let source = notification.object as? NSMetadataQuery, source === running else { return }
        finish()
    }

    private func finish() {
        guard let q = running else { return }
        q.disableUpdates()
        let rows = (0..<min(48, q.resultCount)).compactMap { i -> String? in
            guard let item = q.result(at: i) as? NSMetadataItem,
                let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
            else { return nil }
            return path
        }
        let receive = completion
        stop()
        receive?(rows)
    }
}
