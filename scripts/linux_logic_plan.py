"""What scripts/linux_logic_tests.py changes or leaves out to compile wooloo's logic on Linux, and why.

Every source and test that is not named here, and imports nothing in FRAMEWORKS, is compiled as it is in the checkout.
An entry that no longer matches the sources stops the run: update it, or delete it when it is not needed any more.
"""
from collections import namedtuple


Patch = namedtuple("Patch", "file old new count", defaults=(1,))

# Modules a compiled source may import: Linux's own, and the stand-ins in scripts/linux-logic.
AVAILABLE = {"Foundation", "Dispatch", "CoreFoundation", "Glibc", "Darwin", "os", "CryptoKit"}
# Modules without an equivalent on Linux. What imports one is left out, unless a patch below removes the import.
FRAMEWORKS = {
    "AppKit", "ApplicationServices", "BeautifulMermaid", "Carbon", "CodeEditLanguages", "CodeEditSourceEditor",
    "CodeEditTextView", "Combine", "CoreGraphics", "CoreImage", "CoreServices", "CoreText", "IOKit",
    "ImageIO", "Markdown", "MarkdownView", "PDFKit", "QuartzCore", "Security", "Sparkle", "SwiftTreeSitter", "SwiftUI",
    "UniformTypeIdentifiers", "UserNotifications", "Vision", "WebKit", "WoolooTerminalEngine", "notify",
}

APP_PATCHES = [
    # The terminal engine is a binary for Apple's platforms. The tests that need it are in TESTS_EXCLUDED.
    Patch("CrewLauncherRestart.swift", "import WoolooTerminalEngine\n", ""),
    Patch("CrewLauncherRestart.swift", """
        guard cols > 0, rows > 0, let terminal = try? VTTerminal(cols: cols, rows: rows, scrollbackBytes: 0) else { return false }
        terminal.write(paint)
        guard let frame = terminal.frame(), let cursor = frame.cursor else { return false }
        let cells = (0..<frame.rowCount).map { row in
            (frame.rows[row] ?? []).map { PromptDraft.Cell(text: $0.text, faint: $0.style.contains(.faint)) }
        }
        return PromptDraft.holdsOnlySuggestion(cells, cursorColumn: cursor.x, cursorRow: cursor.y)
""", """
        fatalError("Linux has no terminal engine: leave this test out in scripts/linux_logic_plan.py")
"""),
    Patch("ListeningPorts.swift", "SOCK_STREAM", "Int32(SOCK_STREAM.rawValue)"),
    Patch("ListeningPorts.swift", "        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)\n", ""),
    Patch("WoolooCrew.swift", "import SwiftUI\n", ""),
    # The store needs Combine and the terminal; the other initializer stays.
    Patch("WorkspaceFiles.swift", """    @MainActor
    init(store: HerdrStore) {
        destinationID = store.contextID
        let selectedID = store.selectedWorkspaceID
        workspaceID = selectedID
        location = store.session.flatMap { model in
            selectedID.flatMap {
                WorkspaceFiles.location(in: model, spaceID: $0, session: store.sessionName, machine: store.machine)
            }
        }
    }
""", ""),
    # Glibc's names and types.
    Patch("WorkspaceFiles.swift", "status.st_ctimespec", "status.st_ctim"),
    Patch("WorkspaceFiles+Listing.swift", "type == DT_UNKNOWN", "type == Int32(DT_UNKNOWN)"),
    Patch("WorkspaceFiles+Listing.swift", "type = DT_REG", "type = Int32(DT_REG)"),
    Patch("WorkspaceFiles+Listing.swift", "type = DT_LNK", "type = Int32(DT_LNK)"),
    Patch("WorkspaceFiles+Listing.swift", "type = DT_DIR", "type = Int32(DT_DIR)"),
    Patch("WorkspaceFiles+Listing.swift", "case DT_REG, DT_LNK: .file", "case Int32(DT_REG), Int32(DT_LNK): .file"),
    Patch("WorkspaceFiles+Listing.swift", "case DT_DIR: .folder", "case Int32(DT_DIR): .folder"),
    # Found by its place, as on a Mac: a test that changes PATH would otherwise decide it for the whole process.
    Patch("WorkspaceFiles+Git.swift", '["/opt/homebrew/bin/git", ', '["/usr/bin/git", "/opt/homebrew/bin/git", '),
    # On a Mac this one is Apple's shim, which the app avoids; on Linux it is Git.
    Patch("WorkspaceFiles+Git.swift", """
            $0.hasPrefix("/") && URL(fileURLWithPath: $0).resolvingSymlinksInPath().path != "/usr/bin/git"
                && FileManager""", """
            $0.hasPrefix("/")
                && FileManager"""),
    # Linux cannot refuse SIGPIPE for one descriptor, so the whole process does.
    Patch("WorkspaceFiles+Transport.swift", "fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0",
          "ignoreSIGPIPE()"),
]

# Sources that import only what Linux has, but need something that is left out.
APP_EXCLUDED = {
    "EditorReviewCommands.swift": "uses ReviewCommandTarget (CommandPalette.swift)",
    "EditorWorktree.swift": "uses WorkspaceFileWatcher, which is FSEvents",
    "HerdrAgentView.swift": "uses HerdrSurface (HerdrSurface.swift)",
    "HerdrConfig.swift": "uses HerdrSocket (HerdrConnection.swift)",
    "HerdrCoreInstall.swift": "uses HerdrRemoteBridge",
    "HerdrCoreSupport.swift": "uses HerdrRemoteBridge",
    "HerdrRemoteBridge.swift": "uses Darwin's socket options",
    "HerdrRemoteConfig.swift": "uses HerdrRemoteBridge",
    "HostDetail.swift": "uses HostStats and WoolooTheme",
    "MobileSSHAccess.swift": "uses the models of RemoteAccess.swift",
    "ReviewLiveUpdates.swift": "uses WorkspaceFileWatcher, which is FSEvents",
    "ReviewNoteDelivery.swift": "uses AgentProvider (AgentQuota.swift) and TerminalPasteOutcome",
    "ReviewSession+WorkTreeNotes.swift": "uses ReviewSession (ReviewSurfaceView.swift)",
    "TUISessionBackend.swift": "uses HerdrSocket (HerdrConnection.swift)",
    "TerminalSurfaceConnection.swift": "uses HerdrSurface (HerdrSurface.swift)",
    "WorkspaceBranchPicker.swift": "uses the matcher of QuickOpen.swift",
    "WorkspaceDocumentStore.swift": "uses WorkspaceDocument and the previews' models",
}
# Top-level declarations taken from sources that cannot be compiled whole, by how their first line starts.
APP_EXTRACTED = {
    "CrewBoardView.swift": ["struct CrewBoard"],
    "EditorGitBlame.swift": ["struct EditorGitBlame"],
    "EditorLineChanges.swift": ["enum EditorLineChanges"],
    "HerdrConfig.swift": ["struct HerdrConfigEdit", "struct HerdrConfigDocument", "struct HerdrTomlOutline"],
    "HerdrConnection.swift": ["enum HerdrSnapshotOrder"],
    "HerdrConnections.swift": ["enum HerdrSessionName", "struct HerdrLocalSession"],
    "HerdrRuntime.swift": ["enum HerdrRuntimePaths", "enum HerdrRuntimeError"],
    "HerdrSurface.swift": ["struct HerdrPaneScrollback"],
    "ReviewFileList.swift": ["enum ReviewFileListLayout", "struct ReviewPosition"],
    "WorkspaceBrowserView.swift": ["struct WorkspaceTreeNode", "struct WorkspaceTree", "struct WorkspaceTreeRow",
                                   "final class WorkspaceTreeBuilderNode"],
    "WorkspaceExplorerModel.swift": ["struct WorkspaceTrashedItem"],
}
TEST_EXTRACTED = {
    "FakeHerdrServer.swift": ["func fakeSnapshot"],
    "QuickOpenTests.swift": ["final class Locked"],
}
TEST_PATCHES = [
    # Linux's `stat -f` prints the free space of the disk, which any other test changes.
    Patch("WorkspaceFilesReviewTests.swift", "stat -f '%m %N' .git/index 2>/dev/null || stat -c", "stat -c"),
    # An unoptimized Linux build needs more stack for the levels the limit allows than the app's workers have.
    Patch("CrewBoardTests.swift", "thread.stackSize = 512 * 1024", "thread.stackSize = 4096 * 1024"),
    # For the Docker tests, which skip themselves unless scripts/core-docker-codex.sh runs them.
    Patch("CoreConnectionTests.swift",
          "CoreSessionBackend(target: try HerdrCoreSupport.target(session: machine.session, machine: machine))",
          """throw XCTSkip("HerdrCoreSupport is not compiled on Linux")"""),
    # Linux's Foundation reads no xz: the tests of the recorded histories skip themselves.
    Patch("CoreFindWideningTests.swift",
          "try JSONDecoder().decode([Recording].self, from: (Data(contentsOf: file) as NSData).decompressed(using: .lzma) as Data)",
          """try { throw XCTSkip("\\(file.lastPathComponent) can't be read on Linux") }()"""),
    Patch("ListeningPortsTests.swift", "SOCK_STREAM", "Int32(SOCK_STREAM.rawValue)"),
    Patch("ListeningPortsTests.swift", "        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)\n", ""),
    # What the document store's tests share, which are in TESTS_EXCLUDED.
    Patch("WorkspaceFilesRemoteTests.swift", """    @MainActor
    private func openTab(_ path: String, at location: WorkspaceFileLocation, space: String? = nil) async throws -> WorkspaceDocument {
        let contents = try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.read(path, at: location) }
        var document = WorkspaceDocument(space: space, location: location, path: path, kind: .file)
        document.text = contents.text
        document.savedText = contents.text
        document.version = contents.version
        document.isLoading = false
        return document
    }
""", ""),
]
TEST_FILES_EXCLUDED = {
    "WorkspaceFilesBenchmarks.swift": "measures the app; scripts/workspace-bench.sh runs it",
    **dict.fromkeys((
        "HerdrSurfaceStreamTests.swift", "ReferenceSurfaceDecoder.swift", "SurfaceDecodingTests.swift",
        "SurfaceFixtures.swift", "SurfaceLayersTests.swift",
    ), "tests the terminal surface (HerdrSurface.swift)"),
    **dict.fromkeys((
        "EditorNextFileTests.swift", "ReviewActionsFlowTests.swift",
        "ReviewEntryFlowTests.swift", "ReviewLiveUpdatesTests.swift", "ReviewNoteDeliveryTests.swift",
        "ReviewNoteStoreTests.swift", "ReviewSurfaceTests.swift", "ReviewWorkTreeNotesTests.swift",
    ), "tests the Review Changes models, which need Combine"),
    **dict.fromkeys((
        "ContentPanelsTests.swift", "CrewSetupModelTests.swift", "EditorHostActionsTests.swift",
        "EditorReviewCommandsTests.swift", "EditorReviewEntryMacTests.swift",
        "TerminalShortcutRoutingTests.swift",
    ), "tests the windows, their views or their commands"),
    **dict.fromkeys((
        "FakeHerdrServer.swift", "HerdrCoreInstallTests.swift", "HerdrRemoteBridgeTests.swift",
        "HerdrRuntimeTests.swift", "TUISessionBackendTests.swift", "HerdrSocketTests.swift",
    ), "tests Herdr's runtime, bridge or socket"),
    **dict.fromkeys((
        "EditorWorktreeTests.swift", "ReviewOutsideFolderTests.swift",
    ), "tests EditorWorktree, which uses FSEvents"),
    **dict.fromkeys((
        "CrewPlacementModelTests.swift", "CrewRevokeModelTests.swift",
        "WorkspaceGitBarTests.swift", "WorkspaceRepositoryModelTests.swift",
        "WorkspaceSearchModelTests.swift",
    ), "tests a model that is in a view's source"),
    **dict.fromkeys((
        "HangWatchdogTests.swift", "HostStatsTests.swift",
    ), "tests HangWatchdog or HostStats, which use Darwin's process information"),
}
# Tests taken out of a source that is compiled.
TESTS_EXCLUDED = {
    **dict.fromkeys((
        "ListeningPortsTests/testScriptFindsAListenerStartedInAPane",
    ), "runs macOS's /usr/bin/nc"),
    **dict.fromkeys((
        "WorkspaceFilesIntegrationTests/testBackgroundProcessDoesNotHoldTheResult",
    ), "Linux's Process reports an exit only when the program's own children have ended too"),
    **dict.fromkeys((
        "WorkspaceFilesIntegrationTests/testSaveIntoAReadOnlyFolderNamesTheFile",
        "WorkspaceGitParsingTests/testHistoryRelativeDateGetterUsesTheCurrentTime",
        "WorkspaceGitParsingTests/testHistoryRelativeDatesAreEnglishAndMeasuredFromNow",
    ), "compares text that Apple's Foundation writes"),
    **dict.fromkeys((
        "WorkspaceFileOperationHelperTests/testFileShortcutsMatchTheirKeysOnly",
        "WorkspaceHerdrCommandTests/testChangeKindsAndGitActionsHaveLabels",
    ), "needs AppKit"),
    **dict.fromkeys((
        "CoreStructureTests/testCrewBoardWatchesAtomicReplacementsAndKeepsLastValidRead",
        "CoreStructureTests/testCrewColdCoverageRevalidatesAndWarmContinuousReturnDoesNot",
        "CoreStructureTests/testCrewInspectColdCoverageClosesManifestRace",
        "CoreStructureTests/testCrewReturningAcrossDistinctRootsKeepsContinuousCoverage",
        "CoreStructureTests/testCrewVisibleRosterAndBoardBurstLaunchesNeitherOperation",
        "CoreStructureTests/testSwitchingCrewBoardsDiscardsAnOlderRead",
        "CrewBoardTests/testBoardModelTracksRefreshingAndInvalidPath",
    ), "needs CrewBoardModel (CrewBoardView.swift)"),
    **dict.fromkeys((
        "CoreStructureTests/testSkillDiffLinesCarryTheirKindForColouring",
        "CoreStructureTests/testSkillReviewShowsBothRemovedAndAddedLines",
    ), "needs CrewSpaceView, a view"),
    **dict.fromkeys((
        "ParsedDiffTests/testAGapOffersTheStepsItsPlaceAllows",
        "ParsedDiffTests/testStaleWholeFileIsIgnored",
        "ParsedDiffTests/testTheRawHeaderIndexHoldsEveryHunksHeader",
        "ParsedDiffTests/testWholeFileAddsGapsAroundHunks",
    ), "needs DiffTableView or ParsedDiff+Syntax.swift"),
    **dict.fromkeys((
        "EditorBracketHighlightTests/testEightSelectionsAreOutlinedAndNineAreNot",
    ), "needs EditorBracketHighlight, which uses the editor's package"),
    **dict.fromkeys((
        "WoolooSessionTests/testSpokenStateAndAlertCounts",
    ), "needs HerdrAttentionBadge, a view"),
    **dict.fromkeys((
        "CoreConnectionTests/testHerdrCoreLayoutStoreSettingDefaultsToSharedAndPersistsChoice",
    ), "needs HerdrCoreSupport, which uses HerdrRemoteBridge"),
    **dict.fromkeys((
        "WoolooHostProfilesTests/testCoreSSHArgumentsUseTheCompressedHerdrConnection",
        "WoolooHostProfilesTests/testCoreTargetsValidateSessions",
        "WoolooHostProfilesTests/testSettingsLiveInWoolooWithoutAHerdrTUI",
    ), "needs HerdrRemoteBridge, HerdrCoreSupport or HerdrConfigFile"),
    **dict.fromkeys((
        "PersistedKeyGoldenTests/testCollapsedConnectionsAreSavedAsOneSortedField",
        "PersistedKeyGoldenTests/testCoreWindowConnectionsAreScopedAndSavedWithTheirBackend",
        "PersistedKeyGoldenTests/testDocumentSessionKeys",
        "PersistedKeyGoldenTests/testLocalStoreContextIDIsTheSessionName",
        "PersistedKeyGoldenTests/testSavedWindowStateDecodes",
        "PersistedKeyGoldenTests/testWindowConnectionIDs",
        "PersistedKeyGoldenTests/testWindowStateEncodesToTheSavedFormat",
    ), "needs HerdrStore, the window connections or the saved session"),
    **dict.fromkeys((
        "WorkspaceFilesRemoteTests/testRemoteImagePreviewDecodesBinaryBytesAndRejectsEscapingPaths",
        "WorkspaceFilesRemoteTests/testRemotePDFReadsBinaryBytesWithSpaceBoundariesAndSizeLimits",
    ), "needs PDFKit or ImageIO"),
    **dict.fromkeys((
        "DiffRefreshTests/testSidesMergedIntoAFileThatChangedMeanwhileAreDropped",
    ), "needs ParsedDiff+Syntax.swift, which uses the editor's package"),
    **dict.fromkeys((
        "AgentAttentionTests/testTheBellTheGroupAndTheKeyCountTheSameAgents",
    ), "needs SpaceAttention, a view"),
    **dict.fromkeys((
        "SpacePortTagTests/testOnePortNamesItselfAndSeveralAreCounted",
        "SpacePortTagTests/testTagShowsTheForwardThatNeedsAttentionMost",
    ), "needs SpacePortTags, a view"),
    **dict.fromkeys((
        "HerdrSnapshotTests/testAgentStateMarksAndColorsMatchTheStatusStrings",
        "HerdrSnapshotTests/testAgentStatusMarksFollowHerdrDots",
    ), "needs WoolooTheme"),
    **dict.fromkeys((
        "WorkspaceFilesRemoteTests/testGitHubReadsUseTheRemoteCLIAndExplicitRepository",
    ), "needs WorkspaceGitHub"),
    **dict.fromkeys((
        "WorkspaceFilesRemoteTests/testRemoteWorkspaceSymbolIndexerContainsSymlinksHandlesDashNamesAndReportsTruncation",
    ), "needs WorkspaceSymbolIndexer, which uses Tree-sitter"),
    **dict.fromkeys((
        "BlockingWorkLoadTests/testSlowGitBarLoadsLeaveCooperativeThreadsTheMainActorAndOtherMachinesFree",
        "WorkspaceFilesIntegrationTests/testPushInsteadOfDisablesSyncAndInvalidatesAnExistingAction",
    ), "needs the Git bar's model"),
    **dict.fromkeys((
        "EditorHelpTests/testEveryTokenNamesACommandThatHasAKey",
        "EditorHelpTests/testTheBannerOpensTheHelpAtKeepMineAndAKeylessCommandReadsAsItsTitle",
        "EditorHelpTests/testTheEditorHelpCommandIsAHelpItemTitledAsTheSheetAndThePointerNamesIt",
        "EditorHelpTests/testTheEditorHelpIsUnavailableWhileAnotherSheetIsShown",
        "EditorHelpTests/testTheKeysOfTheIssueAreAllTold",
        "EditorHelpTests/testWhatTheTextSaysOfReviewNamesOnlyReviewCommands",
    ), "needs the app's commands or the help's view"),
    **dict.fromkeys((
        "CoreConnectionTests/testDockerMoveTabAndOpenRemotePreview",
        "WorkspaceFilesRemoteTests/testALinkedFolderOpenedAsAFileShowsAsAFolder",
        "WorkspaceFilesRemoteTests/testCancellingRemotePollWaitsForTheInFlightCheckAndReload",
        "WorkspaceFilesRemoteTests/testDirtyFilesAndBackupsStayScopedToTheirOriginalSSHTarget",
        "WorkspaceFilesRemoteTests/testOpenRemoteFilesFollowTheDiskWhileTheAppIsActive",
        "WorkspaceFilesRemoteTests/testRemoteComparisonCapturesDiskAndRejectsEscapingLinks",
        "WorkspaceFilesRemoteTests/testRemoteDocumentsFollowTheirFiles",
        "WorkspaceFilesRemoteTests/testRemotePollKeepsCheckingOtherTabsDuringASlowReload",
        "WorkspaceFilesRemoteTests/testSlowMachineDoesNotDelayLocalChecks",
        "WorkspaceFilesRemoteTests/testTabsOfHiddenSpacesAreCheckedLessOften",
        "WorkspaceFilesRemoteTests/testThePollBacksOffFromAnUnreachableLocation",
    ), "needs the store of open documents"),
    **dict.fromkeys((
        "CoreConnectionTests/testARefusedDividerDragSaysWhyAndShowsTheStoredRatioAgain",
        "CrewLauncherRestartTests/testADraftOnTheScreenRefusesAndAScreenItCannotReadRefuses",
        "CrewRestartTests/testOnlyAFaintTextWithTheCursorAtItsStartIsASuggestion",
        "CrewLauncherRestartTests/testASuggestionInThePromptDoesNotStopARestartAndTheSameWordsTypedDo",
        "CrewLauncherMachineTests/testARoleWithSomethingTypedInItsPromptIsNotReplaced",
        "CrewLauncherMachineTests/testAnEditAboutARoleThatIsDoneWithDoesNotStopTheOther",
        "CrewLauncherRevokeTests/testACancelledExitOnAMachineIsToldForWhatTheScreenProves",
        "CrewLauncherRevokeTests/testASuggestionDoesNotHoldBackTheReplacementOfARole",
        "CrewLauncherRevokeTests/testARoleOnAMachineIsLeftAloneBeforeExit",
        "CrewLauncherRevokeTests/testASuggestionOnAMachineIsNoDraftBeforeExitNorAfterACancelledOne",
    ), "needs the terminal engine"),
    **dict.fromkeys((
        "BlockingWorkTests/testWorkerRunsCallsInOrderOnItsQueue",
    ), "reads a queue's label with a function Linux's Dispatch lacks"),
}
