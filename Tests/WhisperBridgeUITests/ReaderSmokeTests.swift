import XCTest

@MainActor
final class ReaderSmokeTests: XCTestCase {
    func testReaderLaunchesWithModelAndImportControls() {
        let app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["FirstRunGuide"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Choose Speech Model…"].exists || app.buttons["Import Audio…"].exists)
        XCTAssertTrue(app.buttons["ImportAudioButton"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["ModelsButton"].exists)
        XCTAssertTrue(app.buttons["RecordButton"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["AudioDropZone"].waitForExistence(timeout: 3))

        let fileMenu = app.menuBars.menuBarItems["File"]
        XCTAssertTrue(fileMenu.waitForExistence(timeout: 3))
        fileMenu.click()
        XCTAssertTrue(app.menuItems["New Window"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.menuItems["Open Project…"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.menuItems["Save Project"].exists)
        app.typeKey(.escape, modifierFlags: [])

        let diagnosticsMenu = app.menuBars.menuBarItems["Diagnostics"]
        XCTAssertTrue(diagnosticsMenu.waitForExistence(timeout: 3))
        diagnosticsMenu.click()
        XCTAssertTrue(app.menuItems["Export Diagnostics…"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])

        app.buttons["ImportAudioButton"].click()
        XCTAssertTrue(app.buttons["Choose Audio"].waitForExistence(timeout: 3))
        app.dialogs["open-panel"].buttons["CancelButton"].click()
    }

    func testTranscriptSearchNavigationFilterAndSortControls() {
        let app = XCUIApplication()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "--ui-test-reader"]
        app.launchEnvironment["WHISPERBRIDGE_DATA_DIR"] = root
            .appending(path: ".codex-artifacts/test-runtime/ui-reader", directoryHint: .isDirectory).path
        app.launch()

        let search = app.textFields["TranscriptSearchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(app.menuButtons["TranscriptSearchOptions"].exists)
        XCTAssertTrue(app.menuButtons["TranscriptFilterMenu"].exists)
        XCTAssertTrue(app.menuButtons["TranscriptSortMenu"].exists)

        search.click()
        search.typeText("\"alpha phrase\"")
        let status = app.staticTexts["TranscriptMatchStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForAccessibleText("1 of 2", on: status))
        XCTAssertTrue(waitUntilEnabled(app.buttons["NextTranscriptMatch"]))

        app.buttons["NextTranscriptMatch"].click()
        XCTAssertTrue(waitForAccessibleText("2 of 2", on: status))
        app.buttons["PreviousTranscriptMatch"].click()
        XCTAssertTrue(waitForAccessibleText("1 of 2", on: status))

        app.menuButtons["TranscriptFilterMenu"].click()
        XCTAssertTrue(app.menuItems["Favorites Only"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
        app.menuButtons["TranscriptSortMenu"].click()
        XCTAssertTrue(app.menuItems["Reset Sort"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testTranscriptMutationUndoRedoCommands() {
        let app = XCUIApplication()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "--ui-test-reader"]
        app.launchEnvironment["WHISPERBRIDGE_DATA_DIR"] = root
            .appending(path: ".codex-artifacts/test-runtime/ui-reader-undo", directoryHint: .isDirectory).path
        app.launch()

        let undo = app.buttons["UndoToolbarButton"]
        let redo = app.buttons["RedoToolbarButton"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertFalse(undo.isEnabled)

        let speakerDetection = app.switches["detect-speakers-toggle"]
        XCTAssertTrue(speakerDetection.waitForExistence(timeout: 3))
        let original = String(describing: speakerDetection.value)
        speakerDetection.click()
        XCTAssertTrue(waitUntilEnabled(undo))
        XCTAssertNotEqual(String(describing: speakerDetection.value), original)

        undo.click()
        XCTAssertEqual(String(describing: speakerDetection.value), original)
        XCTAssertTrue(waitUntilEnabled(redo))
        redo.click()
        XCTAssertNotEqual(String(describing: speakerDetection.value), original)

        let editMenu = app.menuBars.menuBarItems["Edit"]
        XCTAssertTrue(editMenu.waitForExistence(timeout: 3))
        editMenu.click()
        XCTAssertTrue(app.menuItems["Undo Change Speaker Detection"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testLibraryManagementControlsAndClosePrompt() {
        let app = XCUIApplication()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "--ui-test-reader"]
        app.launchEnvironment["WHISPERBRIDGE_DATA_DIR"] = root
            .appending(path: ".codex-artifacts/test-runtime/ui-reader-library", directoryHint: .isDirectory).path
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["LibraryViewPicker"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["LibraryFilterField"].exists)
        XCTAssertTrue(app.menuButtons["LibrarySortMenu"].exists)
        XCTAssertTrue(app.staticTexts["Search Fixture"].waitForExistence(timeout: 3))

        app.staticTexts["Search Fixture"].click()
        let actions = app.menuButtons["LibraryActionsMenu"]
        XCTAssertTrue(actions.waitForExistence(timeout: 3))
        actions.click()
        XCTAssertTrue(app.menuItems["Rename"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.menuItems["Duplicate"].exists)
        XCTAssertTrue(app.menuItems["Favorite / Unfavorite"].exists)
        XCTAssertTrue(app.menuItems["Move to Trash"].exists)
        app.typeKey(.escape, modifierFlags: [])

        let close = app.buttons["CloseLibraryEntry"]
        XCTAssertTrue(close.exists)
        close.click()
        XCTAssertTrue(waitUntilDisabled(app))
    }

    func testAudioStudioTimelineAndEditingControls() {
        let app = XCUIApplication()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "--ui-test-reader"]
        app.launchEnvironment["WHISPERBRIDGE_DATA_DIR"] = root
            .appending(path: ".codex-artifacts/test-runtime/ui-audio-studio", directoryHint: .isDirectory).path
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["AudioTimeline"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["AddAudioTrack"].exists)
        XCTAssertTrue(app.buttons["AddAudioToTimeline"].exists)
        XCTAssertTrue(app.buttons["SplitAudioClip"].isEnabled)
        XCTAssertTrue(app.sliders["TimelineZoom"].exists)
        XCTAssertTrue(app.buttons["ExportAudioMix"].exists)
        XCTAssertTrue(app.sliders["TrackVolume"].exists)
        XCTAssertTrue(app.sliders["TrackPan"].exists)
        XCTAssertTrue(app.sliders["ClipGain"].exists)
        XCTAssertTrue(app.sliders["ClipSpeed"].exists)
        XCTAssertTrue(app.sliders["ClipPitch"].exists)

        let audioMenu = app.menuBars.menuBarItems["Audio"]
        XCTAssertTrue(audioMenu.waitForExistence(timeout: 3))
        audioMenu.click()
        XCTAssertTrue(app.menuItems["Split Clip at Playhead"].exists)
        XCTAssertTrue(app.menuItems["Export Audio Mix…"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testPrivacyStorageExplainsLocalRetentionAndHostChatHistory() {
        let app = XCUIApplication()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "--ui-test-reader"]
        app.launchEnvironment["WHISPERBRIDGE_DATA_DIR"] = root
            .appending(path: "ui-reader-privacy", directoryHint: .isDirectory).path
        app.launch()

        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.click()
        let privacy = app.descendants(matching: .any)["PrivacyStorageMenuItem"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 3))
        privacy.click()

        XCTAssertTrue(app.descendants(matching: .any)["TrashRetentionPicker"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["LM Studio plugin"].exists)
        XCTAssertTrue(app.buttons["ReviewTranscriptTrash"].exists)
        XCTAssertTrue(app.buttons["OpenTranscriptLibraryFolder"].exists)
    }

    private func waitForAccessibleText(_ text: String, on element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "label == %@ OR value == %@", text, text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitUntilDisabled(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
