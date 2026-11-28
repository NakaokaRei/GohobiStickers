import XCTest

final class GohobiStickersUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCanOpenStampAndGoalEditors() throws {
        let app = makeApp()
        app.launch()

        XCTAssertTrue(
            app.descendants(matching: .any)["total-stamp-header"]
                .waitForExistence(timeout: 5)
        )

        app.buttons["next-stamp-node"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["stamp-editor-screen"]
                .waitForExistence(timeout: 5)
        )
        app.buttons["stamp-editor-cancel-button"].tap()

        app.buttons["goal-settings-button"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["goal-settings-screen"]
                .waitForExistence(timeout: 5)
        )
    }

    @MainActor
    func testCanOpenRoadSharingFromSelectedRoad() {
        let app = makeApp()
        app.launch()
        app.buttons["road-share-button"].tap()
        XCTAssertTrue(app.buttons["road-share-create"].waitForExistence(timeout: 5))
        let readOnly = app.buttons["road-access-readOnly"]
        let editable = app.buttons["road-access-readWrite"]
        XCTAssertTrue(editable.isSelected)
        let frame = readOnly.frame
        readOnly.tap()
        XCTAssertTrue(readOnly.isSelected)
        XCTAssertEqual(readOnly.frame, frame)
        editable.tap()
        XCTAssertTrue(editable.isSelected)
        XCTAssertEqual(readOnly.frame, frame)
    }

    @MainActor
    func testJoiningRoadShowsLoadingThenOpensSharedRoad() {
        let app = makeApp()
        app.launchArguments += ["--ui-testing-join-road", "-AppleLanguages", "(ja)"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["joining-road-screen"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["road-picker-button"].exists)
        saveScreenshot(named: "joining-road", in: app)

        let picker = app.buttons["road-picker-button"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        XCTAssertTrue(picker.label.contains("おさんぽロード"))
        app.buttons["road-share-button"].tap()
        XCTAssertTrue(app.images["ロードに参加するQRコード"].waitForExistence(timeout: 5))
        saveScreenshot(named: "sharing-road-qr", in: app)
    }

    @MainActor
    func testSwipeRoadDeletionCanBeCancelledThenConfirmed() {
        let app = makeApp()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        app.buttons["road-picker-button"].tap()
        app.buttons["road-picker-settings-button"].tap()
        app.buttons["road-settings-add-button"].tap()
        let field = app.textFields["road-editor-name-field"]
        field.tap()
        field.typeText("Walk")
        app.buttons["road-editor-save-button"].tap()

        let row = app.cells.containing(.staticText, identifier: "Walk").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(row.exists)
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "road-row-")).count, 1)
    }

    @MainActor
    func testSwipeGoalDeletionCanBeUndone() {
        let app = makeApp()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        app.buttons["goal-settings-button"].tap()
        let goal = app.cells.containing(.staticText, identifier: "Cake").firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
        goal.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(goal.waitForNonExistence(timeout: 5))
        app.buttons["Undo"].tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCanAddAndSwitchRewardRoads() throws {
        let app = makeApp()
        app.launch()

        let roadPicker = app.buttons["road-picker-button"]
        XCTAssertTrue(roadPicker.waitForExistence(timeout: 5))
        roadPicker.tap()

        let addRoadButton = app.buttons["road-picker-add-button"]
        XCTAssertTrue(addRoadButton.waitForExistence(timeout: 5))
        addRoadButton.tap()

        let nameField = app.textFields["road-editor-name-field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("運動ロード")
        app.buttons["road-editor-save-button"].tap()

        XCTAssertTrue(roadPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(roadPicker.label.contains("運動ロード"))
        XCTAssertTrue(app.buttons["next-stamp-node"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testWidgetDeepLinkOpensANewStampEditorOnLaunch() throws {
        let app = makeApp()
        app.launchArguments.append("--open-stamp-editor")
        app.launch()

        XCTAssertTrue(
            app.descendants(matching: .any)["stamp-editor-screen"]
                .waitForExistence(timeout: 5)
        )
        XCTAssertTrue(app.buttons["stamp-editor-save-button"].exists)
    }

    @MainActor
    func testLongPressingCompletedNodeShowsStampDetails() throws {
        let app = makeApp()
        app.launch()

        let nextNode = app.buttons["next-stamp-node"]
        XCTAssertTrue(nextNode.waitForExistence(timeout: 5))
        nextNode.tap()

        let saveButton = app.buttons["stamp-editor-save-button"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        saveButton.tap()

        let firstStamp = app.buttons["stamp-node-1"]
        XCTAssertTrue(firstStamp.waitForExistence(timeout: 5))
        saveScreenshot(named: "01-stamp-road", in: app)
        firstStamp.press(forDuration: 1.2)

        XCTAssertTrue(
            app.buttons["stamp-node-quick-look-edit-button"]
                .waitForExistence(timeout: 5)
        )
        saveScreenshot(named: "02-enlarged-stamp-preview", in: app)
        app.buttons["stamp-node-quick-look-edit-button"].tap()
        XCTAssertTrue(app.buttons["stamp-editor-save-button"].waitForExistence(timeout: 5))
        saveScreenshot(named: "03-replaced-stamp-picker", in: app)
    }

    @MainActor
    func testPhotoAndCameraActionsUseMatchingRows() {
        let app = makeApp()
        app.launchArguments += ["-AppleLanguages", "(ja)"]
        app.launch()
        app.buttons["next-stamp-node"].tap()
        let photos = app.buttons["stamp-image-picker-button"]
        let camera = app.buttons["stamp-camera-button"]
        let editor = app.scrollViews["stamp-editor-screen"]
        for _ in 0..<3 where !camera.isHittable {
            editor.swipeUp()
        }
        XCTAssertTrue(photos.isHittable)
        XCTAssertTrue(camera.isHittable)
        XCTAssertEqual(photos.frame.minX, camera.frame.minX, accuracy: 1)
        XCTAssertEqual(photos.frame.width, camera.frame.width, accuracy: 1)
        XCTAssertEqual(photos.frame.height, camera.frame.height, accuracy: 1)
        saveScreenshot(named: "stamp-attachment-actions", in: app)
    }

    @MainActor
    func testAttachedImageAppearsInBadgePreviewAndEditor() throws {
        let app = makeApp()
        app.launchArguments.append("--ui-testing-image-stamp")
        app.launch()

        let firstStamp = app.buttons["stamp-node-1"]
        XCTAssertTrue(firstStamp.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["stamp-image-badge-1"].exists)
        firstStamp.press(forDuration: 1.2)

        let editButton = app.buttons["stamp-node-quick-look-edit-button"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 5))
        saveScreenshot(named: "04-stamp-preview-with-photo", in: app)
        editButton.tap()

        let imagePreview = app.buttons["stamp-image-preview"]
        XCTAssertTrue(imagePreview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stamp-image-picker-button"].exists)
        XCTAssertTrue(app.buttons["stamp-image-remove-button"].exists)
        XCTAssertTrue(app.buttons["stamp-camera-button"].exists)

        imagePreview.tap()
        let viewerCloseButton = app.buttons["stamp-image-viewer-close-button"]
        XCTAssertTrue(viewerCloseButton.waitForExistence(timeout: 5))
        app.buttons["stamp-image-save-to-photos"].tap()
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if prompt.waitForExistence(timeout: 2) {
            let allow = prompt.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@ OR label CONTAINS %@ AND NOT label CONTAINS %@",
                                                            "Allow", "許可", "しない")).firstMatch
            XCTAssertTrue(allow.exists)
            allow.tap()
        }
        XCTAssertTrue(app.buttons["stamp-image-saved-to-photos"].waitForExistence(timeout: 8))
        viewerCloseButton.tap()
        XCTAssertTrue(imagePreview.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCurrentPositionButtonJumpsToNextStamp() throws {
        let app = makeApp()
        app.launchArguments.append("--ui-testing-long-route")
        app.launch()

        let currentPositionButton = app.buttons["current-position-button"]
        XCTAssertTrue(currentPositionButton.waitForExistence(timeout: 5))
        XCTAssertTrue(currentPositionButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        // XCTest can choose the accessibility frame's corner, outside the capsule.
        // Tap its center so the event lands inside the visible button.
        currentPositionButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let nextStampNode = app.buttons["next-stamp-node"]
        XCTAssertTrue(nextStampNode.waitForExistence(timeout: 5))
        let becameHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: nextStampNode
        )
        XCTAssertEqual(XCTWaiter.wait(for: [becameHittable], timeout: 5), .completed)

        let buttonDisappeared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: currentPositionButton
        )
        XCTAssertEqual(XCTWaiter.wait(for: [buttonDisappeared], timeout: 5), .completed)
    }

    @MainActor
    func testCanPreviewGoalCardFromCelebrationAndGoalBadge() throws {
        let app = makeApp()
        app.launchArguments += ["-AppleLanguages", "(ja)"]
        app.launch()
        saveScreenshot(named: "companions-01-road", in: app)

        for _ in 0..<5 {
            let nextNode = app.buttons["next-stamp-node"]
            XCTAssertTrue(nextNode.waitForExistence(timeout: 5))
            nextNode.tap()

            let saveButton = app.buttons["stamp-editor-save-button"]
            XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
            saveButton.tap()
        }

        let celebrationShareButton = app.buttons["celebration-share-button"]
        XCTAssertTrue(celebrationShareButton.waitForExistence(timeout: 5))
        saveScreenshot(named: "companions-02-celebration", in: app)
        celebrationShareButton.tap()
        assertSharePreview(in: app)
        saveScreenshot(named: "companions-03-card", in: app)
        app.swipeUp()
        saveScreenshot(named: "ribbon-04-card-date", in: app)
        app.buttons["goal-share-close-button"].tap()

        let celebrationDismissButton = app.buttons["celebration-dismiss-button"]
        XCTAssertTrue(celebrationDismissButton.waitForExistence(timeout: 5))
        celebrationDismissButton.tap()

        let goalShareButton = app.buttons["goal-share-button-5"]
        for _ in 0..<4 {
            if goalShareButton.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(goalShareButton.waitForExistence(timeout: 5))
        XCTAssertTrue(goalShareButton.isHittable)
        goalShareButton.tap()
        assertSharePreview(in: app)
    }

    @MainActor
    func testAchievedGoalIsLargerAndCanShare() throws {
        let app = makeApp()
        app.launchArguments += ["--ui-testing-goal-badges", "-AppleLanguages", "(ja)"]
        app.launch()

        let achieved = app.otherElements["goal-badge-1"]
        let upcoming = app.otherElements["goal-badge-2"]
        XCTAssertTrue(achieved.waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(upcoming.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(achieved.frame.width, upcoming.frame.width)
        XCTAssertGreaterThan(achieved.frame.height, upcoming.frame.height)
        saveScreenshot(named: "05-achieved-and-upcoming-goals", in: app)
        app.buttons["goal-share-button-1"].tap()
        assertSharePreview(in: app)
    }

    @MainActor
    func testLongGoalAtAccessibilityTextSize() throws {
        let app = makeApp()
        app.launchArguments += [
            "--ui-testing-goal-badges", "--ui-testing-long-reward",
            "-AppleLanguages", "(ja)",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()
        let share = app.buttons["goal-share-button-1"]
        for _ in 0..<6 {
            if share.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(share.isHittable)
        saveScreenshot(named: "06-long-goal-accessibility-text", in: app)
        share.tap()
        assertSharePreview(in: app)
        saveScreenshot(named: "ribbon-05-long-reward", in: app)
    }

    @MainActor
    func testLaunchPerformance() throws {
        let app = makeApp()
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            app.launch()
        }
    }

    @MainActor
    private func saveScreenshot(named name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-testing")
        return app
    }

    @MainActor
    private func assertSharePreview(in app: XCUIApplication) {
        XCTAssertTrue(
            app.descendants(matching: .any)["goal-share-preview-screen"]
                .waitForExistence(timeout: 5)
        )
        XCTAssertTrue(
            app.buttons["goal-share-action-button"]
                .waitForExistence(timeout: 5)
        )
    }
}
