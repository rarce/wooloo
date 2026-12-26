import AppKit
import Combine
import SwiftUI

// Review notes in the review tab (epic #385, issue #393): what the session does with them (start a note, find its
// lines in the diff shown, resolve them against their own scope, send), and their views: the composer and the tray.

/// What a review's notes need from the window: the target's inputs read now, and the paste that shows the terminal
/// first. `ContentCommands` builds it, so the session knows nothing of Herdr, the crew or the clipboard.
struct ReviewNoteSendContext {
    struct Reading {
        var inputs: ReviewNoteTargets.Inputs?
        /// The worktree as the review names it: its role or branch.
        var label: String
    }

    /// Changes when the window's connection or Space does, so a session keeps the right one.
    var identity = ""
    var read: @MainActor () async -> Reading
    /// Shows the terminal, then pastes (`ReviewNoteDelivery`); the clipboard has the text when it is not pasted.
    var deliver: @MainActor (_ message: String, _ agent: HerdrAgent.Identity?) async -> ReviewNoteDelivery.Outcome
    var copy: @MainActor (String) -> Void
    /// The inputs with the parts the store holds (its snapshot and focus history) read again, with no I/O: what the
    /// open tray uses between full reads, which run git, the manifest and `terminal.list`.
    var refreshLive: @MainActor (ReviewNoteTargets.Inputs) -> ReviewNoteTargets.Inputs = { $0 }
    /// Fires (debounced) when the window's Herdr state changes, for the tray's target line while it is open.
    var changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()
}

/// A note being written: its lines are quoted already, and the text is what the person types.
struct ReviewNoteDraft: Identifiable {
    let id = UUID()
    let note: ReviewNote
}

/// What the tray says of a note.
struct ReviewNoteDisplay: Equatable {
    var place: String
    var state: String?
    var located: ReviewNotePlace?
    /// For a note on a file that is found in it: the 1-based number of its first line in the saved file (#449).
    var fileLine: Int?
}

extension ReviewSession {
    // MARK: Starting a note

    /// Whether Add Note applies to `target` now (design 7).
    func canAddNote(for target: DiffTarget) -> DiffActionAvailability {
        noteActions.availability(of: .addNote, for: target)
    }

    /// What #392 composes into the review's `DiffActions`: it depends on the options only, which is the cache key of
    /// the composition.
    var noteActions: ReviewNoteActions {
        ReviewNoteActions(options: options) { [weak self] target in self?.beginNote(for: target) }
    }

    /// Opens the composer for `target`, with its quotation taken now. Does nothing when Add Note is not available.
    func beginNote(for target: DiffTarget) {
        guard canAddNote(for: target).isAvailable else { return }
        let made: ReviewNote?
        switch target {
        case .lines(let ids): made = ReviewNoteAnchors.make(lines: ids, text: "", scope: scope, in: diff)
        case .hunk(let id): made = ReviewNoteAnchors.make(hunk: id, text: "", scope: scope, in: diff)
        case .file: made = nil
        }
        guard let made else { return }
        composerError = nil
        composer = ReviewNoteDraft(note: made)
    }

    /// The lines the table has selected, which the command (⌥⌘N) notes.
    var selectedNoteTarget: DiffTarget {
        .lines(controller.selection.selectedLines(in: DiffLineIndex(diff)))
    }

    func addNote(_ draft: ReviewNoteDraft, text: String) {
        var note = draft.note
        note.text = text
        // Refused (the inbox is full, say): the composer stays open with its text, and says why.
        do {
            try notes.add(note)
            noteStatus = nil
            composerError = nil
            composer = nil
        } catch {
            composerError = (error as? ReviewNoteList.Refusal)?.message ?? error.localizedDescription
        }
    }

    // MARK: The notes in the diff shown

    /// What the diff shown says about each note, only for notes of this scope and only while whitespace is not
    /// ignored (design 2); a note is pending until its file's patch is read.
    func refreshNoteResolutions(_ list: [ReviewNote]? = nil) {
        let list = list ?? notes.notes
        var next: [UUID: ReviewNoteResolution] = [:]
        // Notes of a diff are judged by the diff shown, of their own scope, and not while whitespace is ignored.
        if !options.ignoresWhitespace {
            let here = list.filter { $0.anchoring == .diff && $0.scope == scope }
            let loaded = ReviewNoteAnchors.settledPaths(Set(here.map(\.path)), listIsComplete: !isLoading && error == nil,
                                                        isListed: { state.entry($0) != nil }, isLoaded: { state.load($0) == .loaded })
            for note in here { next[note.id] = ReviewNoteAnchors.resolve(note, in: diff, loadedPaths: loaded) }
        }
        // Notes on the file are judged by the file's text, in every scope.
        for note in list where note.anchoring == .workTree {
            next[note.id] = ReviewNoteWorkTree.resolve(note, file: workTreeFiles.file(for: note.path))
        }
        if next != noteResolutions {
            noteResolutions = next
            refreshDecorations()
        }
    }

    /// What the tray shows of `note`.
    func display(of note: ReviewNote) -> ReviewNoteDisplay {
        let place = ReviewNoteFormat.place(of: note, start: (note.start.side, note.start.line), end: (note.end.side, note.end.line))
        if note.anchoring == .workTree { return workTreeDisplay(of: note, place: place) }
        guard note.scope == scope else {
            return ReviewNoteDisplay(place: place, state: "Written in \(note.scope.title)", located: nil)
        }
        switch noteResolutions[note.id] {
        case .located(let start, let end)?:
            return ReviewNoteDisplay(place: ReviewNoteFormat.place(of: note, start: (start.side, start.line), end: (end.side, end.line)),
                                     state: nil, located: start)
        case .outdated?: return ReviewNoteDisplay(place: place, state: "Not in this diff", located: nil)
        case .pending?: return ReviewNoteDisplay(place: place, state: "Loading…", located: nil)
        case .unchecked?, .inFile?, nil: return ReviewNoteDisplay(place: place, state: nil, located: nil)
        }
    }

    /// A note on the file names no scope and is not judged by the diff: it is in the file, wherever it is now.
    private func workTreeDisplay(of note: ReviewNote, place: String) -> ReviewNoteDisplay {
        switch noteResolutions[note.id] {
        case .inFile(let start, let end)?:
            return ReviewNoteDisplay(place: ReviewNoteFormat.place(of: note, start: (.new, start), end: (.new, end)),
                                     state: Self.inFileState, located: nil, fileLine: start)
        case .outdated?: return ReviewNoteDisplay(place: place, state: "Not in the file", located: nil)
        case .pending?: return ReviewNoteDisplay(place: place, state: "Loading…", located: nil)
        // A file that is not read (binary, over the limit, unreadable) is neither found nor outdated: no state.
        case .unchecked?, .located?, nil: return ReviewNoteDisplay(place: place, state: nil, located: nil)
        }
    }

    static let inFileState = "In the file"

    /// Opens the editor on a note on a file at its line. The window lands on the line where the note's mark is when
    /// the file is open with unsaved edits.
    func goToLine(_ note: ReviewNote) {
        guard let line = display(of: note).fileLine else { return }
        openFileAtLine(note.path, line)
    }

    func reveal(_ note: ReviewNote) {
        guard let place = display(of: note).located else { return }
        requestReveal(path: note.path, line: place.line)
    }

    // MARK: Resolving at send time

    /// Each note against a diff of its own scope, read now (design 6): one listing per scope and the patches of the
    /// noted paths with the default options. A scope that cannot be read leaves its notes unchecked, and a note
    /// whose file the scope no longer lists is not in its diff any more.
    func resolveForSend(_ batch: [ReviewNote]) async -> [UUID: ReviewNoteResolution] {
        var result: [UUID: ReviewNoteResolution] = [:]
        let location = location
        // Notes on the file are resolved against the file below; only notes of a diff go through a scope.
        let ofDiffs = batch.filter { $0.anchoring == .diff }
        for scope in Set(ofDiffs.map(\.scope)) {
            let here = ofDiffs.filter { $0.scope == scope }
            guard case .success(let read) = await self.read(scope: scope, cache: ReviewHashCache()) else {
                for note in here { result[note.id] = .unchecked }
                continue
            }
            let paths = Set(here.map(\.path))
            let files = read.listing.entries.filter { paths.contains($0.path) }
            let patches = (try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                try WorkspaceFiles.reviewPatches(files, scope: scope, revision: read.revision, options: DiffOptions(), at: location)
            }) ?? [:]
            var text = ""
            for file in files {
                if case .success(let patch)? = patches[file.path] { text += patch.hasSuffix("\n") ? patch : patch + "\n" }
            }
            let parsed = ParsedDiff(text)
            for note in here {
                if !files.contains(where: { $0.path == note.path }) { result[note.id] = .outdated; continue }
                guard case .success? = patches[note.path] else { result[note.id] = .unchecked; continue }
                let resolved = ReviewNoteAnchors.resolve(note, in: parsed, loadedPaths: [note.path])
                result[note.id] = resolved == .pending ? .unchecked : resolved
            }
        }
        let onFile = batch.filter { $0.anchoring == .workTree }
        if !onFile.isEmpty {
            // The file as it is now, hashed first, never the cache: the message says what is true when it is made.
            let asks = ReviewNoteWorkTree.paths(of: onFile).map { (path: $0, hash: String?.none) }
            let repository = repository
            let found = (try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                WorkspaceFiles.reviewWorkTreeFiles(asks, repository: repository, at: location)
            }) ?? [:]
            for note in onFile {
                let resolved = ReviewNoteWorkTree.resolve(note, file: found[note.path]?.file ?? .unreadable)
                result[note.id] = resolved
            }
        }
        return result
    }

    // MARK: Sending

    /// The window's Herdr changes, for the tray's target line while it is open.
    var noteChanges: AnyPublisher<Void, Never> { noteContext?.changes ?? Empty().eraseToAnyPublisher() }

    /// Looks at the window again for who a send would go to; the tray shows it. A full look reads the window's
    /// worktrees, the crew and its terminals (it runs on open and on Send); the others only re-read the store's
    /// snapshot and focus history into the inputs the last full one had.
    func refreshNoteTarget(full: Bool = true) async {
        guard let noteContext else { noteTarget = nil; noteCandidates = []; return }
        let found: ReviewNoteTargets.Inputs?
        if full || cachedNoteInputs == nil {
            found = await noteContext.read().inputs
            cachedNoteInputs = found
        } else {
            found = cachedNoteInputs.map(noteContext.refreshLive)
            cachedNoteInputs = found
        }
        guard let inputs = found else { noteTarget = nil; noteCandidates = []; return }
        noteCandidates = ReviewNoteTargets.candidates(inputs)
        if let chosenPane, let picked = noteCandidates.first(where: { $0.paneID == chosenPane }) {
            noteTarget = picked
        } else {
            chosenPane = nil
            noteTarget = ReviewNoteTargets.choose(inputs)
        }
        shownNoteAgents.show(noteTarget?.agent, live: Set(noteCandidates.map(\.paneID)))
    }

    /// The person picks who the next send goes to; nil leaves it to the rules.
    func chooseNoteTarget(_ paneID: String?) async {
        chosenPane = paneID
        shownNoteAgents.forget()
        await refreshNoteTarget(full: false)
    }

    /// Resolves the chosen notes (all by default) in their own scopes, builds the message and pastes it into the
    /// agent's input after showing the terminal. One at a time: nothing else changes the notes meanwhile, and exactly
    /// the notes of the message leave the inbox when it is pasted.
    func sendNotes(ids: Set<UUID>? = nil) async {
        guard let noteContext, !notes.isSending else { return }
        // The button names who it sends to: look again first, and when that changed, say so and send nothing, so
        // the notes never go to an agent the person did not see named.
        let shown = noteTarget?.paneID
        await refreshNoteTarget()
        guard noteTarget?.paneID == shown else {
            shownNoteAgents.told(of: noteTarget?.agent)
            noteStatus = noteTarget.map { "The target changed to \($0.shortName); press Send again" }
                ?? "The agent is gone: there is no one to send to. Use Copy."
            return
        }
        guard let target = noteTarget, let agent = target.agent else {
            noteStatus = "There is no agent here: use Copy."
            return
        }
        // The button may read the same, and an open tray has already refreshed to the new agent.
        if shownNoteAgents.isReplaced(by: agent) {
            shownNoteAgents.told(of: agent)
            noteStatus = "\(target.shortName) is another agent now, in the same pane; press Send again"
            return
        }
        guard let batch = notes.beginSend(ids: ids) else { return }
        noteStatus = nil
        let resolutions = await resolveForSend(batch)
        let reading = await noteContext.read()
        let message = ReviewNoteFormat.message(for: batch, worktree: reading.label, resolutions: resolutions)
        // The agent may still be replaced during these waits: the delivery compares it again until it pastes.
        var outcome = await noteContext.deliver(message, agent)
        if case .pasted = outcome {
            // Said with the name the button had.
            outcome = .pasted(agent: target.shortName)
            notes.finishSend(pasted: true)
            chosenPane = nil
            shownNoteAgents.forget()
        } else {
            notes.finishSend(pasted: false)
            // What the status says now: the next send is for the one that is there.
            if outcome == .clipboard(.agentReplaced) { shownNoteAgents.forget() }
        }
        noteStatus = outcome.message
        AccessibilityNotification.Announcement(outcome.message).post()
    }

    /// Puts the message on the clipboard and keeps every note; no terminal is touched.
    func copyNotes(ids: Set<UUID>? = nil) async {
        guard let noteContext, let batch = notes.beginSend(ids: ids) else { return }
        noteStatus = nil
        let resolutions = await resolveForSend(batch)
        let reading = await noteContext.read()
        let message = ReviewNoteFormat.message(for: batch, worktree: reading.label, resolutions: resolutions)
        noteContext.copy(ReviewNoteSanitizer.sanitize(message))
        notes.finishSend(pasted: false)
        noteStatus = batch.count == 1 ? "Copied the note to the clipboard" : "Copied \(batch.count) notes to the clipboard"
    }

    func restoreLastSentNotes() {
        do { try notes.restoreLastSent(); noteStatus = nil } catch { noteStatus = (error as? ReviewNoteList.Refusal)?.message }
    }

    func deleteNote(_ id: UUID) {
        do { try notes.remove(id) } catch { noteStatus = (error as? ReviewNoteList.Refusal)?.message }
    }

    func deleteAllNotes() {
        do { try notes.removeAll() } catch { noteStatus = (error as? ReviewNoteList.Refusal)?.message }
    }
}

// MARK: Views

/// The count button of the review header and the tray it opens.
struct ReviewNoteButton: View {
    @ObservedObject var session: ReviewSession
    @ObservedObject var notes: ReviewNoteInbox
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        // Always there, with its count (#417 N4): where notes are is not a secret kept until the first one.
        Button { session.notesShown.toggle() } label: {
            Label("\(notes.notes.count)", systemImage: "note.text")
        }
        .buttonStyle(.borderless)
        .help("Review Notes")
        .accessibilityLabel("Review notes, \(notes.notes.count)")
        .accessibilityIdentifier("review-notes-button")
        .popover(isPresented: $session.notesShown, arrowEdge: .bottom) {
            ReviewNoteTray(session: session, notes: notes)
        }
    }
}

struct ReviewNoteTray: View {
    @ObservedObject var session: ReviewSession
    @ObservedObject var notes: ReviewNoteInbox
    @State private var selection: Set<UUID> = []
    @State private var confirmsDeleteAll = false
    @Environment(\.woolooTypography) private var typography

    private var chosen: Set<UUID>? { selection.isEmpty ? nil : selection }
    private var busy: Bool { notes.isSending }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if notes.notes.isEmpty {
                Text("No notes").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
            } else {
                List(selection: $selection) {
                    ForEach(Array(notes.notes.enumerated()), id: \.element.id) { index, note in
                        row(note, number: index + 1).tag(note.id)
                    }
                }
                .listStyle(.plain)
                .frame(minHeight: 120, maxHeight: 300)
                .accessibilityIdentifier("review-notes-list")
            }
            targetLine
            if let status = session.noteStatus {
                Text(status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review-notes-status")
            }
            if let problem = notes.savingProblem {
                Text(problem).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review-notes-saving-problem")
            }
            buttons
        }
        .font(.system(size: typography.body))
        .padding(12)
        .frame(width: 440)
        .task {
            notes.retryLoad()
            await session.refreshNoteTarget()
        }
        .onChange(of: notes.notes.count) { _, _ in Task { await session.refreshNoteTarget(full: false) } }
        .onReceive(session.noteChanges) { Task { await session.refreshNoteTarget(full: false) } }
        .confirmationDialog("Delete all notes?", isPresented: $confirmsDeleteAll) {
            Button("Delete All", role: .destructive) { session.deleteAllNotes(); selection = [] }
        }
    }

    private func row(_ note: ReviewNote, number: Int) -> some View {
        let display = session.display(of: note)
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(note.path), \(display.place)").font(.system(size: typography.body - 1)).foregroundStyle(.secondary).lineLimit(1)
                Text(note.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? note.text)
                    .lineLimit(2)
                if let state = display.state { Text(state).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if display.fileLine != nil {
                Button { session.goToLine(note) } label: { Image(systemName: "text.line.first.and.arrowtriangle.forward") }
                    .buttonStyle(.borderless).help("Go to Line").accessibilityLabel("Go to Line")
            }
            if display.located != nil {
                Button { session.reveal(note) } label: { Image(systemName: "arrow.right.circle") }
                    .buttonStyle(.borderless).help("Show in the diff")
            }
            Button { session.deleteNote(note.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete Note").disabled(busy)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Note \(number), \(note.path), \(display.place)\(display.state.map { ", \($0)" } ?? ""). \(note.text)")
    }

    @ViewBuilder private var targetLine: some View {
        HStack(spacing: 6) {
            Text(targetText).foregroundStyle(.secondary).lineLimit(1).help(session.noteTarget?.name ?? "")
            Menu {
                Button("Default") { Task { await session.chooseNoteTarget(nil) } }
                ForEach(session.noteCandidates, id: \.paneID) { candidate in
                    Button(candidate.shortName + (candidate.isBlocked ? " (waiting for an answer)" : "")) {
                        Task { await session.chooseNoteTarget(candidate.paneID) }
                    }
                    .help(candidate.name)
                }
            } label: { Image(systemName: "person.crop.circle.badge.questionmark") }
                .menuStyle(.borderlessButton).fixedSize().help("Send to Another Agent")
                .disabled(session.noteCandidates.isEmpty || busy)
        }
        .accessibilityIdentifier("review-notes-target")
    }

    private var targetText: String { ReviewNoteTargets.line(for: session.noteTarget) }

    private var buttons: some View {
        HStack {
            Button("Send\(session.noteTarget.map { " to \($0.shortName)" } ?? "")") { Task { await session.sendNotes(ids: chosen) } }
                .keyboardShortcut(.return, modifiers: .command)
                .help(session.noteTarget?.name ?? "")
                .disabled(notes.notes.isEmpty || busy || session.noteTarget == nil)
                .accessibilityIdentifier("review-notes-send")
            Button("Copy") { Task { await session.copyNotes(ids: chosen) } }
                .disabled(notes.notes.isEmpty || busy)
            if !notes.lastSent.isEmpty {
                Button("Restore Last Sent") { session.restoreLastSentNotes() }.disabled(busy)
            }
            Spacer()
            Button("Delete All", role: .destructive) { confirmsDeleteAll = true }.disabled(notes.notes.isEmpty || busy)
        }
    }
}

/// The sheet where the person writes a note about the lines they picked.
struct ReviewNoteComposer: View {
    let draft: ReviewNoteDraft
    let place: String
    var error: String?
    /// The confirming button; "Copy" where the note is not stored (the editor, outside Git).
    var addTitle = "Add Note"
    var onAdd: (String) -> Void
    var onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(draft.note.path), \(place)").font(.system(size: typography.body)).foregroundStyle(theme.subtext).lineLimit(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(draft.note.quote.enumerated()), id: \.offset) { _, line in
                        Text(line.mark + line.text)
                            .font(.system(size: typography.body, design: .monospaced))
                            .foregroundStyle(line.mark == "+" ? theme.diffAdded : line.mark == "-" ? theme.diffRemoved : theme.subtext)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if draft.note.omittedQuoteLines > 0 {
                        Text("… \(draft.note.omittedQuoteLines) more lines").foregroundStyle(theme.subtext)
                    }
                }
                .textSelection(.enabled)
            }
            .frame(maxHeight: 140)
            .padding(6).background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Quoted lines")
            TextEditor(text: $text)
                .font(.system(size: typography.body))
                .frame(minHeight: 90)
                .focused($focused)
                .accessibilityLabel("Note")
                .accessibilityIdentifier("review-note-text")
                .onChange(of: text) { _, value in
                    // The cap is in bytes, as the inbox counts it.
                    var capped = value
                    while capped.utf8.count > ReviewNote.maximumTextBytes { capped.removeLast() }
                    if capped != value { text = capped }
                }
            if let error {
                Text(error).foregroundStyle(theme.errorText).font(.callout).accessibilityIdentifier("review-note-error")
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(addTitle) { onAdd(text) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("review-note-add")
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear { focused = true }
    }
}
