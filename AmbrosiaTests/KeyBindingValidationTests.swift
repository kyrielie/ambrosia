import XCTest
@testable import Ambrosia

// Covers `validate(_:for:against:)` in KeyBinding.swift. That function's own
// doc comment claims it is "Pure, UI/NSEvent-free so it's unit-testable
// alongside LibraryVisibilityPolicyTests" -- this file is what backs that
// claim up. No fixture needed: KeyBinding/ModifierKey/ValidationResult have
// no actor or AppKit dependency (KeyBinding.swift imports AppKit only for
// NSEvent.ModifierFlags on the unrelated `keyEquivalentModifierMask`
// property, which these tests don't touch).
@MainActor
final class KeyBindingValidationTests: XCTestCase {

    // MARK: - Reserved combinations

    func test_reservedCommandC_isRejected() {
        let binding = KeyBinding(character: "c", modifiers: [.command])
        let result = validate(binding, for: .addAnnotation, against: [:])
        guard case .reservedBySystem(let combo) = result else {
            return XCTFail("expected .reservedBySystem, got \(result)")
        }
        XCTAssertEqual(combo, "⌘C")
    }

    func test_reservedShiftCommandZ_isRejected() {
        let binding = KeyBinding(character: "z", modifiers: [.command, .shift])
        XCTAssertFalse(validate(binding, for: .toggleFindBar, against: [:]).isValid)
    }

    func test_reservedCommandComma_isRejectedEvenThoughNotARebindableAction() {
        // Cmd+, is wired to Preferences in AmbrosiaApp.swift, not to any
        // RebindableAction -- it must still be rejected here, or a user could
        // silently steal it by rebinding an action onto it.
        let binding = KeyBinding(character: ",", modifiers: [.command])
        XCTAssertFalse(validate(binding, for: .showTOCSidebar, against: [:]).isValid)
    }

    func test_reservedCommandWAndQ_areRejected() {
        let bindingW = KeyBinding(character: "w", modifiers: [.command])
        XCTAssertFalse(validate(bindingW, for: .likeCurrentWork, against: [:]).isValid)

        let bindingQ = KeyBinding(character: "q", modifiers: [.command])
        XCTAssertFalse(validate(bindingQ, for: .readLaterCurrentWork, against: [:]).isValid)
    }

    func test_defaultBindings_allValidAndDoNotCollide() {
        let defaults = ReaderPreferences.defaultKeyBindingsForReset
        for (action, binding) in defaults {
            let result = validate(binding, for: action, against: defaults)
            XCTAssertTrue(result.isValid, "Action \(action) binding \(binding.displayString) was invalid: \(result)")
        }
    }

    // MARK: - Collisions with an existing binding

    func test_collisionWithDifferentAction_isRejected() {
        let existing: [RebindableAction: KeyBinding] = [
            .toggleReadingMode: KeyBinding(character: "d", modifiers: [.command])
        ]
        let attempted = KeyBinding(character: "d", modifiers: [.command])
        let result = validate(attempted, for: .addAnnotation, against: existing)
        guard case .collidesWith(let action) = result else {
            return XCTFail("expected .collidesWith, got \(result)")
        }
        XCTAssertEqual(action, .toggleReadingMode)
    }

    func test_sameBindingOnSameAction_isValid() {
        // Re-validating an action's own current binding (e.g. opening the
        // Shortcuts tab without changing anything) must not flag itself as
        // a collision with itself.
        let existing: [RebindableAction: KeyBinding] = [
            .addAnnotation: KeyBinding(character: "n", modifiers: [.command, .shift])
        ]
        let result = validate(
            KeyBinding(character: "n", modifiers: [.command, .shift]),
            for: .addAnnotation,
            against: existing
        )
        XCTAssertTrue(result.isValid)
    }

    func test_noReservedOrCollision_isValid() {
        let result = validate(
            KeyBinding(character: "k", modifiers: [.control, .option]),
            for: .findNext,
            against: [:]
        )
        XCTAssertTrue(result.isValid)
        XCTAssertNil(result.rejectionMessage)
    }

    // MARK: - displayString

    func test_displayString_ordersModifiersControlOptionShiftCommand() {
        let binding = KeyBinding(character: "m", modifiers: [.command, .shift, .option, .control])
        XCTAssertEqual(binding.displayString, "⌃⌥⇧⌘M")
    }

    func test_displayString_uppercasesCharacter() {
        let binding = KeyBinding(character: "f", modifiers: [.command])
        XCTAssertEqual(binding.displayString, "⌘F")
    }

    // MARK: - Scoped collisions & expanded menu actions

    func test_allRebindableActions_haveDefaultBindings() {
        let defaults = ReaderPreferences.defaultKeyBindingsForReset
        for action in RebindableAction.allCases {
            XCTAssertNotNil(defaults[action], "Missing default binding for \(action)")
        }
    }

    func test_readerAndLibraryScopedActions_mayShareSameShortcut() {
        let existing: [RebindableAction: KeyBinding] = [
            .toggleReadingMode: KeyBinding(character: "m", modifiers: [.command, .shift])
        ]
        let result = validate(
            KeyBinding(character: "m", modifiers: [.command, .shift]),
            for: .libraryMarkAsRead,
            against: existing
        )
        XCTAssertTrue(result.isValid)
    }

    func test_globalAction_collidesWithReaderAndLibraryActions() {
        let existing: [RebindableAction: KeyBinding] = [
            .openActivity: KeyBinding(character: "y", modifiers: [.command])
        ]
        let readerResult = validate(
            KeyBinding(character: "y", modifiers: [.command]),
            for: .toggleReadingMode,
            against: existing
        )
        guard case .collidesWith(let collidingAction) = readerResult else {
            return XCTFail("expected .collidesWith, got \(readerResult)")
        }
        XCTAssertEqual(collidingAction, .openActivity)
    }

    func test_command3_isNotReserved() {
        let binding = KeyBinding(character: "3", modifiers: [.command])
        XCTAssertTrue(validate(binding, for: .openCollections, against: [:]).isValid)
    }

    func test_displayString_formatsSpecialKeys() {
        let deleteBinding = KeyBinding(character: "\u{8}", modifiers: [.command, .option])
        XCTAssertEqual(deleteBinding.displayString, "⌥⌘⌫")

        let leftArrow = KeyBinding(character: "\u{f702}", modifiers: [.command, .control])
        XCTAssertEqual(leftArrow.displayString, "⌃⌘←")

        let rightArrow = KeyBinding(character: "\u{f703}", modifiers: [.command])
        XCTAssertEqual(rightArrow.displayString, "⌘→")
    }

    func test_duplicateMenuItemTitles_areDisambiguatedByTopMenu() {
        XCTAssertEqual(RebindableAction.readerNextPage.menuTitle, "Reader")
        XCTAssertEqual(RebindableAction.libraryNextPage.menuTitle, "View")
        XCTAssertEqual(RebindableAction.readerNextPage.menuItemTitles, ["Next Page"])
        XCTAssertEqual(RebindableAction.libraryNextPage.menuItemTitles, ["Next Page"])
    }
}
