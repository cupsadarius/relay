import XCTest

@testable import Relay

final class RexFocusResolverTests: XCTestCase {
    func testProducingBlockFocusedWhileRexIsFrontmostIsFocused() async {
        let resolver = RexFocusResolver(rex: StubRexQuery(focusedBlockID: "block:a"))
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .focused)
    }

    func testAnotherFocusedBlockIsNotFocused() async {
        let resolver = RexFocusResolver(rex: StubRexQuery(focusedBlockID: "block:b"))
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .notFocused)
    }

    func testRexNotFrontmostIsNotFocused() async {
        let resolver = RexFocusResolver(rex: StubRexQuery(focusedBlockID: "block:a"))
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.apple.Safari"))

        XCTAssertEqual(decision.state, .notFocused)
    }

    func testFailedQueryIsUnknown() async {
        let resolver = RexFocusResolver(rex: StubRexQuery(focusedBlockID: nil))
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .unknown)
    }

    func testOnlyRexSessionsAreSupportedAndGenericTerminalSkipsThem() {
        let session = makeRexSession(block: "block:a")

        XCTAssertTrue(RexFocusResolver(rex: StubRexQuery(focusedBlockID: nil)).supports(session))
        XCTAssertFalse(GenericTerminalFocusResolver().supports(session))
    }

    func testFocusedBlockComesFromTheActiveWindow() throws {
        let json = """
            {"label":"relay","active_window_id":"window:2","windows":[
              {"window_id":"window:1","focused_block_id":"block:1"},
              {"window_id":"window:2","focused_block_id":"block:2"}]}
            """

        let view = try RexClient.sessionView(from: Data(json.utf8))

        XCTAssertEqual(view, RexSessionView(label: "relay", focusedBlockID: "block:2"))
    }

    func testClientAsksForTheSessionThatHoldsTheBlock() async throws {
        let runner = RecordingRunner()
        let client = RexClient(executable: URL(fileURLWithPath: "/usr/local/bin/rex"), runner: runner)

        _ = try await client.sessionView(server: "unix:///tmp/rex.sock", block: "block:a")

        XCTAssertEqual(
            runner.arguments,
            ["-S", "unix:///tmp/rex.sock", "--autostart=false", "--timeout", "1s", "api", "call", "-s", "block:a", "session.view"]
        )
    }

    func testRexWindowShowingAnotherSessionIsNotFocused() async {
        let resolver = RexFocusResolver(
            rex: StubRexQuery(focusedBlockID: "block:a", label: "relay"),
            focusedWindowTitle: { _ in "Review PR - inquest-pr-4361" }
        )
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .notFocused)
    }

    func testRexWindowShowingThisSessionChecksTheFocusedBlock() async {
        let resolver = RexFocusResolver(
            rex: StubRexQuery(focusedBlockID: "block:a", label: "relay"),
            focusedWindowTitle: { _ in "Fix the pill - relay" }
        )
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .focused)
    }

    func testLabelMustMatchTheWholeTitleSuffix() async {
        let resolver = RexFocusResolver(
            rex: StubRexQuery(focusedBlockID: "block:a", label: "reading"),
            focusedWindowTitle: { _ in "Tables - tts-table-reading" }
        )
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .notFocused)
    }

    func testUnreadableWindowTitleFallsBackToTheFocusedBlock() async {
        let resolver = RexFocusResolver(
            rex: StubRexQuery(focusedBlockID: "block:a", label: "relay"),
            focusedWindowTitle: { _ in nil }
        )
        let session = makeRexSession(block: "block:a")

        let decision = await resolver.resolve(session: session, context: rexContext(session, bundleID: "com.superlogical.rex"))

        XCTAssertEqual(decision.state, .focused)
    }
}

private struct StubRexQuery: RexQuerying {
    struct Failure: Error {}
    /// `nil` makes the query throw.
    let focusedBlockID: String?
    var label: String?

    func sessionView(server: String?, block: String) async throws -> RexSessionView {
        guard let focusedBlockID else { throw Failure() }
        return RexSessionView(label: label, focusedBlockID: focusedBlockID)
    }
}

private final class RecordingRunner: ProcessRunning, @unchecked Sendable {
    var arguments: [String] = []
    func run(executable: URL, arguments: [String], timeout: TimeInterval, maxOutputBytes: Int) throws -> ProcessResult {
        self.arguments = arguments
        return ProcessResult(stdout: Data(#"{"label":"relay","active_window_id":"window:1","windows":[]}"#.utf8), terminationStatus: 0)
    }
}

private func rexContext(_ session: AgentSession, bundleID: String) -> FocusContext {
    FocusContext(
        frontmostApplication: .init(pid: 20, bundleIdentifier: bundleID),
        sessions: [session],
        processSnapshot: nil
    )
}

private func makeRexSession(block: String) -> AgentSession {
    let event = AgentResponseEvent(
        provider: .claudeCode, providerSessionID: "a",
        text: "done", cwd: "/tmp/repo", parentPID: 900,
        environment: ["REX_SERVER": "unix:///tmp/rex.sock", "REX_BLOCK": block],
        capturedAt: Date()
    )
    return AgentSession(
        id: .init(provider: .claudeCode, providerSessionID: "a"), cwd: event.cwd,
        terminalContext: TerminalContext(event: event), processAncestry: [],
        latestResponse: event, lastActivityAt: event.capturedAt
    )
}
