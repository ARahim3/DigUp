import AppKit
import DigUpKit
import Observation
import Quartz
import SwiftUI

enum SearchPhase: Equatable {
    case empty       // nothing typed
    case words       // keyword results, meaning results on the way
    case meaning     // words + meaning: final
    case wordsOnly   // final, but there's no meaning search (the model is downloading, or the encoder failed)
    case codeHint    // "code:" and nothing yet: what to type
    case codeOff     // "code:" without code folders: how to turn code search on
}

/// The hotkey panel: type, see results grouped by kind with the selected one previewed big on the right, and open /
/// reveal / Quick Look / copy / drag them out.
///
/// Every keystroke shows keyword results at once (file names, OCR and document text, the last word as a prefix).
/// After a short pause in typing the query is embedded and the full hybrid results replace them. Results far weaker
/// than the best one are folded under "N weaker matches". Apps the query names (`AppLauncher`) come first, at once,
/// so that ↩ launches one as in Spotlight.
@Observable
final class SearchPanelController {
    static let width: CGFloat = 780
    static let listWidth: CGFloat = 330
    static let fieldHeight: CGFloat = 56
    static let expandedHeight: CGFloat = 480
    static let rowsPerGroup = 6
    static let typingPause: Duration = .milliseconds(230)
    /// It fades in and out, like Spotlight's panel.
    static let fadeIn: TimeInterval = 0.15
    static let fadeOut: TimeInterval = 0.12
    /// The selectable row that folds and unfolds the weaker matches.
    static let weakerToggle = "\u{0}weaker"

    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var answer: QuickAnswer?
    @ObservationIgnored private let lookup = MetadataNames()
    @ObservationIgnored private let partialLookup = MetadataNames()
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var exact: [String] = []
    @ObservationIgnored private var partial: [String] = []
    @ObservationIgnored private var names: [ResultRow] = []
    private(set) var results = ResultSet.empty
    private(set) var showWeaker = false
    private(set) var selection: String?
    private(set) var phase = SearchPhase.empty
    /// The query is a search of code ("code: …"): the code index, and nothing else.
    private(set) var isCode = false
    private(set) var note: String?
    var encoder: EngineStatus.Encoder { model.status.encoder }

    @ObservationIgnored let model: AppModel
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private unowned let app: AppController
    @ObservationIgnored private var window: SearchPanelWindow?
    @ObservationIgnored weak var field: NSTextField?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var nameTask: Task<Void, Never>?
    @ObservationIgnored private var meaningTask: Task<Void, Never>?
    /// The apps the query names: the first group, whatever the index finds.
    @ObservationIgnored private var apps: [ResultRow] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var keyWindowObserver: NSObjectProtocol?
    @ObservationIgnored private var shownAt = Date.distantPast
    /// Fading out: still on screen, but gone as far as everything else is concerned.
    @ObservationIgnored private var fading = false
    /// The panel took the Dock icon away from an open window (see `show()`); it comes back once the panel is gone.
    @ObservationIgnored private var withoutDockIcon = false
    @ObservationIgnored private var activity: NSObjectProtocol?
    /// True once ↑/↓ moved the selection since the last edit: then Space previews instead of typing a space.
    @ObservationIgnored private var navigated = false
    @ObservationIgnored private var typedAt = Date()
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    /// Called when the final results for the current query are on screen (debug hooks use it).
    @ObservationIgnored var onFinalResults: (() -> Void)?
    /// Where ⌘C puts the file (debug runs use a private pasteboard so the real clipboard stays untouched).
    @ObservationIgnored var pasteboard = NSPasteboard.general

    init(app: AppController) {
        self.app = app
        model = app.model
        engine = app.engine
        AppLauncher.shared.onChange = { [weak self] in self?.appsChanged() }
        AppLauncher.shared.refresh()
    }

    var isVisible: Bool { window?.isVisible == true && !fading }
    var windowNumber: Int { window?.windowNumber ?? 0 }
    var isPreviewing: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
    /// The selectable rows in order: strong results group by group, the fold, then the weaker ones if unfolded.
    var rowIDs: [String] {
        results.groups.flatMap { $0.rows.map(\.id) }
            + (results.weaker.isEmpty ? [] : [Self.weakerToggle])
            + (showWeaker ? results.weaker.map(\.id) : [])
    }
    var rows: [ResultRow] { results.groups.flatMap(\.rows) + (showWeaker ? results.weaker : []) }
    var selectedRow: ResultRow? { rows.first { $0.id == selection } }

    // MARK: Showing

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let started = Date()
        shownAt = started
        AppLauncher.shared.refresh()
        let window = self.window ?? makeWindow()
        window.place(height: desiredHeight, on: SearchPanelWindow.pointerScreen)
        if !query.isEmpty, !isCode, answer == nil {
            findNames(query.trimmingCharacters(in: .whitespacesAndNewlines), generation: generation)
        }
        if AppController.offscreen { return }
        // With a window open the app is regular (it has the Dock icon), and a regular app's windows don't join another
        // app's fullscreen Space: the panel would stay on the desktop it was last shown on, and macOS would switch
        // there. So unless you're in one of the app's windows already, the Dock icon steps away while the panel is up.
        if NSApp.activationPolicy() == .regular, !NSApp.isActive {
            NSApp.setActivationPolicy(.accessory)
            withoutDockIcon = true
        }
        // Activate for real: a background app's main thread drops to efficiency cores (App Nap), which can make
        // search 5× slower.
        bringAppToFront()
        fading = false   // shown again while it faded out: it comes back from where it got to
        window.ignoresMouseEvents = false
        window.canHide = true
        if !window.isVisible { window.alphaValue = 0 }
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            window.animator().alphaValue = 1
        }
        // SwiftUI may not have created the field at the first presentation.
        if field == nil { window.contentView?.layoutSubtreeIfNeeded() }
        if let field {
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)   // like Spotlight: the last query, selected
        }
        installKeyMonitor()
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Search panel open")
        }
        let shown = Date()
        DispatchQueue.main.async {
            // The next turn of the main loop, after the window's first layout and display.
            log("panel: shown in \(ms(since: started, until: shown)), drawn by \(ms(since: started))")
        }
    }

    func hide() {
        generation += 1
        nameTask?.cancel()
        meaningTask?.cancel()
        stopNames()
        // A cancelled lookup cannot finish on reopen. Clear it so the same text can be retried.
        if phase == .words || (phase == .empty && !query.isEmpty) || (answer != nil && answer?.value == nil) {
            query = ""
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        window?.cancelPanelDrag()
        removeKeyMonitor()
        PreviewPlayback.shared.stop()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        Thumbnails.shared.clear()
        Previews.shared.clear()
        guard let window, window.isVisible, !fading else { return }
        fading = true
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeOut
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fading else { return }   // shown again meanwhile
                self.fading = false
                window.orderOut(nil)
                window.canHide = true
                if self.withoutDockIcon {
                    self.withoutDockIcon = false
                    // Back, unless the window it stepped away for closed meanwhile.
                    if NSApp.windows.contains(where: {
                        $0 !== window && $0.level == .normal && ($0.isVisible || $0.isMiniaturized)
                    }) {
                        NSApp.setActivationPolicy(.regular)
                    }
                }
            }
        }
    }

    // MARK: Searching

    private func queryChanged() {
        generation += 1
        let current = generation
        typedAt = Date()
        let edited = ContinuousClock.now
        navigated = false
        nameTask?.cancel()
        meaningTask?.cancel()
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let codeText = CodeQuery.text(of: typed)
        isCode = codeText != nil
        let code = isCode
        let text = codeText ?? typed
        apps = []
        names = []
        answer = nil
        stopNames()
        showWeaker = false
        results = .empty
        selection = nil
        guard !typed.isEmpty else {
            results = .empty
            selection = nil
            phase = .empty
            resizeWindow()
            return
        }
        // "code:" alone, or without code folders: what to do instead of results.
        if code, !model.hasCode || text.isEmpty {
            results = .empty
            selection = nil
            phase = model.hasCode ? .codeHint : .codeOff
            resizeWindow()
            return
        }
        if !code, quickAnswer(typed, generation: current) {
            phase = .meaning
            resizeWindow()
            if answer?.value != nil { onFinalResults?() }
            return
        }
        // Start the index read while the main actor ranks apps and lays out shortcuts.
        let keywordSearch = Task.detached(priority: .userInitiated) { [engine] in
            await engine.search(text, vector: nil, prefixLast: true, code: code)
        }
        apps = code ? [] : shortcuts(typed)
        // Expand immediately for actionable shortcuts. Otherwise let show() size the
        // panel with the first results instead of laying out an empty list first.
        if phase != .empty || !apps.isEmpty { phase = .words }
        if !apps.isEmpty {
            results = results.withApps(apps, names: names)
            selection = rowIDs.first
            resizeWindow()
        }
        if !code { findNames(typed, generation: current) }
        // Publish keywords independently so a warm encoder can run during the
        // index read. Await this task before publishing any final results.
        let publishedWords = Task {
            let words = await keywordSearch.value
            if current == generation { show(words, query: text, phase: .words) }
            return words.isEmpty
        }
        meaningTask = Task {
            guard !Task.isCancelled, current == generation else { return }
            // Short prefixes and partially typed calculations are often quick actions.
            let tentative = typed.count < 3 || typed.first?.isNumber == true
            let pause: Duration = tentative ? Self.typingPause : .milliseconds(20)
            try? await Task.sleep(until: edited + pause, clock: .continuous)
            guard !Task.isCancelled, current == generation else { return }
            // On login an app title can arrive before the first scan has published any names.
            // Give it the same bounded grace period as app matches when the index has no hits.
            var waitForApp = !apps.isEmpty
            if !code && AppLauncher.shared.discoveringApps {
                let noWords = await publishedWords.value
                guard !Task.isCancelled, current == generation else { return }
                waitForApp = !apps.isEmpty || (noWords && AppLauncher.shared.discoveringApps)
            }
            if waitForApp {
                _ = await publishedWords.value
                try? await Task.sleep(until: edited + .milliseconds(735), clock: .continuous)
                guard !Task.isCancelled, current == generation else { return }
            }
            if !code && (apps.first?.settingsLink != nil || apps.contains(where: {
                $0.name.caseInsensitiveCompare(typed) == .orderedSame
            })) {
                phase = .meaning
                onFinalResults?()
                return
            }
            let embedStarted = Date()
            let vector = await engine.embedQuery(text, code: code)
            let embedded = Date()
            _ = await publishedWords.value
            guard !Task.isCancelled, current == generation else { return }
            let searchStarted = Date()
            let hits = await engine.search(text, vector: vector, prefixLast: false, code: code)
            let searched = Date()
            guard !Task.isCancelled, current == generation else { return }
            show(hits, query: text, phase: vector == nil ? .wordsOnly : .meaning)
            let shown = Date(), keystroke = typedAt
            log("search \"\(typed)\": \(vector == nil ? "words only" : "meaning") \(hits.count) hits "
                + "(\(results.strongRows.count) strong) · embed \(ms(since: embedStarted, until: embedded)) · "
                + "search \(ms(since: searchStarted, until: searched)) · shown \(ms(since: keystroke, until: shown)) after "
                + "the last keystroke")
            DispatchQueue.main.async {
                // The next turn of the main loop: the list and the preview pane have been laid out and drawn.
                log("search \"\(typed)\": drawn by \(ms(since: keystroke)) after the last keystroke")
            }
            onFinalResults?()
        }
    }

    private func show(_ hits: [SearchHit], query: String, phase: SearchPhase) {
        // Code is one group: it gets the room of all of them.
        results = ResultSet(hits, query: query, rowsPerGroup: isCode ? Self.rowsPerGroup * 3 : Self.rowsPerGroup)
            .withApps(apps, names: names)
        if !navigated { showWeaker = false }
        // Follow the top hit until you pick something with the arrow keys.
        if !navigated || !rowIDs.contains(where: { $0 == selection }) {
            selection = rowIDs.first
        }
        self.phase = phase
        if onFinalResults != nil {
            log("benchmark: \(phase) \(hits.count) hits in \(ms(since: typedAt))")
        }
        resizeWindow()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
    }

    private func quickAnswer(_ text: String, generation current: Int) -> Bool {
        if let result = QuickTools.calculate(text) {
            answer = QuickAnswer(value: QuickTools.number(result), detail: "Calculator")
        } else if let conversion = QuickTools.convert(text) {
            switch conversion {
            case .result(let value):
                answer = QuickAnswer(value: value, detail: "Unit conversion")
            case .currency(let amount, let from, let to):
                answer = QuickAnswer(value: nil, detail: "Looking up rates…")
                meaningTask = Task {
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                    let result = await CurrencyRates.answer(amount, from, to)
                    guard !Task.isCancelled, current == generation else { return }
                    answer = result
                    onFinalResults?()
                }
            }
        } else { return false }
        return true
    }

    private func stopNames() {
        lookup.stop()
        partialLookup.stop()
        engine.stopWatchingNames()
        recent = []
        exact = []
        partial = []
    }

    private func findNames(_ typed: String, generation current: Int) {
        guard !typed.isEmpty, typed.count <= 255, AppSettings.searchNames else {
            if !names.isEmpty {
                names = []
                refreshLocal()
            }
            return
        }
        nameTask = Task {
            try? await Task.sleep(for: .milliseconds(135))
            guard !Task.isCancelled, current == generation else { return }
            let match = FilenameMatches(typed)
            engine.watchNames(match) { [weak self] paths in
                guard let self, self.generation == current else { return }
                self.recent = paths
                self.mergeNames(match)
            }
            lookup.start(match, partial: false) { [weak self] paths in
                guard let self, self.generation == current else { return }
                self.exact = paths
                self.mergeNames(match)
            }
            partialLookup.start(match, partial: true) { [weak self] paths in
                guard let self, self.generation == current else { return }
                self.partial = paths
                self.mergeNames(match)
            }
        }
    }

    private func mergeNames(_ match: FilenameMatches) {
        let paths = Array(match.ranked(recent + exact + partial).prefix(24))
        guard paths != names.map(\.id) else { return }
        names = paths.map { ResultRow(local: URL(fileURLWithPath: $0, isDirectory: false)) }
        refreshLocal()
    }

    private func shortcuts(_ typed: String) -> [ResultRow] {
        var rows = AppLauncher.shared.matches(typed)
        if let pane = SettingsLinks.match(QuickTools.variants(typed)) { rows.insert(pane, at: 0) }
        return rows
    }

    private func appsChanged() {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !isCode, answer == nil else { return }
        apps = shortcuts(typed)
        refreshLocal()
    }

    private func refreshLocal() {
        results = results.withApps(apps, names: names)
        if !navigated || !rowIDs.contains(where: { $0 == selection }) { selection = rowIDs.first }
        if !results.isEmpty, phase == .empty {
            phase = .words
            resizeWindow()
        }
    }

    func toggleWeaker() {
        showWeaker.toggle()
        selection = Self.weakerToggle
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.owns(event) else { return event }
            return self.handle(event) ? nil : event
        }
        // A click back in the search field: Space types again (after a click on a result, it previewed).
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self, let window, event.window === window else { return event }
            if event.type == .leftMouseDown, let field,
               field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { navigated = false }
            return window.handlePanelDrag(event, field: field) ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        // Another of the app's windows came forward (⌘, or ⌘N while the panel was up): the panel steps away, like
        // Spotlight, rather than float over it and take its keys.
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window, window !== self.window, !(window is QLPreviewPanel) else { return }
                if Date().timeIntervalSince(self.shownAt) < 0.5 {
                    // Activating the app can hand the key to its last window just after the panel opened: take it back.
                    self.window?.makeKey()
                } else {
                    self.hide()
                }
            }
        }
    }

    private func removeKeyMonitor() {
        for monitor in [keyMonitor, mouseMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        mouseMonitor = nil
        for observer in [resignObserver, keyWindowObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        resignObserver = nil
        keyWindowObserver = nil
    }

    /// Keys typed in the panel, or in Quick Look while the panel is the one showing it.
    private func owns(_ event: NSEvent) -> Bool {
        if event.window === window { return true }
        guard QLPreviewPanel.sharedPreviewPanelExists(), let preview = QLPreviewPanel.shared() else { return false }
        return event.window === preview && preview.dataSource === window
    }

    /// True when the key was handled here (it then doesn't reach the search field).
    private func handle(_ event: NSEvent) -> Bool {
        // An input method is composing (Japanese, Chinese…): ↩, the arrows and Esc are its keys until it's done.
        if (field?.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        switch event.keyCode {
        case 53:  // Esc
            if previewing { QLPreviewPanel.shared().orderOut(nil) } else { dismiss() }
            return true
        case 125, 126:  // ↓ ↑
            guard modifiers.isEmpty else { return false }
            moveSelection(by: event.keyCode == 125 ? 1 : -1)
            navigated = true
            return true
        case 36, 76:  // ↩, enter
            if selection == Self.weakerToggle, modifiers.isEmpty {
                toggleWeaker()
            } else if modifiers == .command {
                revealSelected()
            } else if modifiers.isEmpty {
                openSelected()
            } else {
                return false
            }
            return true
        case 49 where modifiers.isEmpty && (navigated || previewing) && selection != nil:  // Space
            if selection == Self.weakerToggle { toggleWeaker() } else { toggleQuickLook() }
            return true
        case 16 where modifiers == .command:  // ⌘Y
            toggleQuickLook()
            return true
        case 31 where modifiers == .command:  // ⌘O: the same search in the window, for a bigger look
            openInWindow()
            return true
        case 8 where modifiers == .command:
            // ⌘C copies the selected file, except right after you selected some of the query text (the panel opens
            // with the last query selected, and arrowing to a result means you want the file).
            let textSelected = (field?.currentEditor()?.selectedRange.length ?? 0) > 0
            if textSelected, !navigated { return false }
            copySelected()
            return true
        default:
            return false
        }
    }

    func moveSelection(by step: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        let index = selection.flatMap { ids.firstIndex(of: $0) } ?? -1
        selection = ids[max(0, min(ids.count - 1, index + step))]
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
    }

    func select(_ row: ResultRow) {
        selection = row.id
        navigated = true
    }

    // MARK: Actions

    /// ↩: the file in its app, at the page or moment that matched when the app can be told where.
    func openSelected() {
        if answer?.value != nil { copySelected(); hide(); return }
        guard let row = selectedRow else { return }
        if let link = row.settingsLink {
            if !Opener.dryRun && !NSWorkspace.shared.open(link) { NSWorkspace.shared.open(row.url) }
        } else if row.isLocalName {
            if !Opener.dryRun { NSWorkspace.shared.open(row.url) }
        } else { engine.open(row) }
        hide()
    }

    func revealSelected() {
        guard let row = selectedRow else { return }
        NSWorkspace.shared.activateFileViewerSelecting([row.url])
        hide()
    }

    func copySelected() {
        if let value = answer?.value {
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
            flash("Copied " + value)
            return
        }
        guard let row = selectedRow else { return }
        pasteboard.clearContents()
        // As a file, like ⌘C in Finder: paste into a folder, a chat or a mail.
        pasteboard.writeObjects([row.url as NSURL])
        flash("Copied \(row.name)")
    }

    /// The search window, with this query (and only one kind, if given): for a bigger look.
    func openInWindow(_ kind: ResultGroupKind? = nil) {
        let text = query
        hide()
        app.showSearchWindow(query: text, kind: kind)
    }

    /// No folders yet: hide, and open where they're chosen.
    func chooseFolders() {
        hide()
        app.chooseFolders()
    }

    /// "code:" without code search: hide, and open where code folders are chosen.
    func setUpCodeSearch() {
        hide()
        app.chooseCodeFolders()
    }

    /// An example from the code hint, as if typed.
    func tryExample(_ text: String) {
        query = text
    }

    /// Esc: hide, and give the keyboard back to the app you came from (at once: the fade doesn't hold it).
    private func dismiss() {
        // Hiding the app gives the keyboard back at once; the panel is left out of it so that it can still fade. So are
        // the app's windows: brought back by the panel's next activation, they'd take macOS to their Space.
        window?.canHide = false
        let windows = NSApp.windows.filter { $0 !== window && $0.canHide && $0.isVisible }
        windows.forEach { $0.canHide = false }
        hide()
        NSApp.hide(nil)
        windows.forEach { $0.canHide = true }
    }

    private func flash(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            note = nil
        }
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if selectedRow != nil {
            updateQuickLook()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Quick Look shows the selected result at its page or moment.
    private func updateQuickLook() {
        window?.previewURL = selectedRow?.url
        QLPreviewPanel.shared().reloadData()
        QuickLookMoment.show(selectedRow, in: QLPreviewPanel.shared())
    }

    // MARK: Window

    private func makeWindow() -> SearchPanelWindow {
        let window = SearchPanelWindow()
        let hosting = NSHostingView(rootView: SearchPanelView(controller: self))
        hosting.sizingOptions = []
        window.contentView = Self.background(containing: hosting)
        self.window = window
        return window
    }

    private var desiredHeight: CGFloat {
        if answer != nil { return 190 }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.fieldHeight : Self.expandedHeight
    }

    /// Keep the preferred top edge, shifting up only while the results need room.
    private func resizeWindow() {
        guard let window else { return }
        // Resize outside the SwiftUI update, using the latest query if it changed again.
        DispatchQueue.main.async { [weak self] in
            guard let self, abs(window.frame.height - self.desiredHeight) > 0.5 else { return }
            window.place(height: self.desiredHeight, on: window.screen)
        }
    }

    /// Glass (or vibrancy before macOS 26) behind the SwiftUI content. The content sits beside the glass rather than
    /// inside it, since NSGlassEffectView resizes its contentView itself.
    private static func background(containing content: NSView) -> NSView {
        let radius: CGFloat = 18
        #if canImport(AppKit, _version: 2600)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            return containerView(glass, content)
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        return containerView(effect, content)
    }

    private static func containerView(_ backdrop: NSView, _ content: NSView) -> NSView {
        let container = NSView()
        for view in [backdrop, content] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        return container
    }

    /// Draws the panel into a PNG (see `Snapshot`); the glass doesn't draw that way, so it's on the window color.
    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url, cornerRadius: 18)
    }
}

/// The floating panel. Unlike most floating panels it becomes key, because you type into it.
final class SearchPanelWindow: NSPanel, QLPreviewPanelDataSource {
    /// What Space / ⌘Y previews.
    var previewURL: URL?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: SearchPanelController.width,
                                       height: SearchPanelController.fieldHeight),
                   styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false   // the controller hides it, and also tidies up
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static var pointerScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private var drag: (start: NSPoint, origin: NSPoint)?
    private var moved = false

    private static func positionKey(_ screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return "panelPosition." + (number?.stringValue ?? "main")
    }

    func place(height: CGFloat, on screen: NSScreen?) {
        guard let screen = screen ?? Self.pointerScreen else { return }
        let area = screen.visibleFrame
        let saved = AppSettings.defaults.dictionary(forKey: Self.positionKey(screen))
        let left = (saved?["left"] as? Double) ?? (area.width - SearchPanelController.width) / 2
        let down = (saved?["down"] as? Double) ?? area.height * 0.16
        let origin = NSPoint(x: area.minX + left, y: area.maxY - down - height)
        let size = NSSize(width: SearchPanelController.width, height: height)
        setFrame(Self.fitted(origin, size: size, in: area), display: true)
    }

    private static func fitted(_ origin: NSPoint, size: NSSize, in area: NSRect) -> NSRect {
        let x = max(area.minX, min(origin.x, area.maxX - size.width))
        let y = min(area.maxY - size.height, max(area.minY, origin.y))
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    func cancelPanelDrag() {
        drag = nil
        moved = false
    }

    /// Only claim drags that start in the header. Let the field editor handle
    /// selections and marked text, and leave file drags to the results list.
    func handlePanelDrag(_ event: NSEvent, field: NSTextField?) -> Bool {
        let point = event.locationInWindow
        let mouse = convertPoint(toScreen: point)
        if event.type == .leftMouseDown {
            cancelPanelDrag()
            guard point.y >= frame.height - SearchPanelController.fieldHeight else { return false }
            if let field, field.bounds.contains(field.convert(point, from: nil)),
               !field.stringValue.isEmpty || (field.currentEditor() as? NSTextView)?.hasMarkedText() == true {
                return false
            }
            if event.clickCount == 2, point.x < 52, let screen {
                AppSettings.defaults.removeObject(forKey: Self.positionKey(screen))
                place(height: frame.height, on: screen)
                return true
            }
            drag = (mouse, frame.origin)
            return true
        }
        guard let drag else { return false }
        if event.type == .leftMouseUp {
            defer { cancelPanelDrag() }
            if moved, let screen {
                let area = screen.visibleFrame
                let position = ["left": frame.minX - area.minX, "down": area.maxY - frame.maxY]
                AppSettings.defaults.set(position, forKey: Self.positionKey(screen))
            }
            if let field, field.currentEditor() == nil { makeFirstResponder(field) }
            return true
        }
        let dx = mouse.x - drag.start.x, dy = mouse.y - drag.start.y
        guard moved || hypot(dx, dy) >= 3 else { return true }
        moved = true
        let origin = NSPoint(x: drag.origin.x + dx, y: drag.origin.y + dy)
        if let target = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? screen {
            setFrameOrigin(Self.fitted(origin, size: frame.size, in: target.visibleFrame).origin)
        }
        return true
    }

    // Quick Look asks the responder chain who controls it; the panel does. (These come from a nonisolated NSObject
    // category; Quick Look calls them on the main thread.)
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            // Above the floating search panel.
            panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}
