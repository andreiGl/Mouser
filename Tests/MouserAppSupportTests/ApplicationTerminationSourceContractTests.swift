import XCTest

final class ApplicationTerminationSourceContractTests: XCTestCase {
    func testDelegateForwardsApplicationShouldTerminateToControllerAndReturnsReply() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/MouserAppSupport/MouserAppSupport.swift"),
            encoding: .utf8
        )
        let expression = try NSRegularExpression(
            pattern: #"(?s)func applicationShouldTerminate\s*\([^)]*\)\s*->\s*NSApplication\.TerminateReply\s*\{(.*?)\n    \}"#
        )
        let match = expression.firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
        let body = try XCTUnwrap(
            match.flatMap { Range($0.range(at: 1), in: source).map { String(source[$0]) } },
            "The application delegate must implement applicationShouldTerminate."
        )

        let commentExpression = try NSRegularExpression(pattern: #"(?s)/\*.*?\*/|//[^\r\n]*"#)
        let activeBody = commentExpression.stringByReplacingMatches(
            in: body,
            options: [],
            range: NSRange(body.startIndex..., in: body),
            withTemplate: ""
        )

        XCTAssertTrue(
            activeBody.contains("return controller.applicationShouldTerminate()"),
            "The delegate must forward application termination to the controller and return its reply."
        )
    }
}
