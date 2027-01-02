import Foundation
import XCTest

final class ReleaseWorkflowTests: XCTestCase {
    func testUniversalCodeDirectoryComparisonChecksBothArchitectures() throws {
        let helper = workflowURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/code_directory_hash.sh")
        let script = #"""
        set -euo pipefail
        source "$1"
        codesign() {
            case "$3:$5" in
                x86_64:different) echo 'CDHash=different' >&2 ;;
                x86_64:missing) echo 'no hash' >&2 ;;
                x86_64:failure) return 42 ;;
                *) echo 'CDHash=same' >&2 ;;
            esac
        }
        expected="$(code_directory_hash original)"
        actual="$(code_directory_hash "$2")"
        [ "$actual" = "$expected" ]
        """#
        for (target, status) in [("original", Int32(0)), ("different", 1), ("missing", 65), ("failure", 42)] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", script, "test", helper.path, target]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, status, target)
        }
    }

    func testVerifyDMGChecksumChecksOnlyTheDistPair() throws {
        let repoRoot = workflowURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let verifyRelease = try String(
            contentsOf: repoRoot.appendingPathComponent("scripts/verify_release.sh"), encoding: .utf8)
        XCTAssertTrue(verifyRelease.contains(#"source "$script_directory/verify_checksum.sh""#))
        XCTAssertTrue(verifyRelease.contains(#"verify_dmg_checksum "$dmg" "$checksum""#))

        let helper = repoRoot.appendingPathComponent("scripts/verify_checksum.sh")
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerifyChecksum-\(UUID().uuidString)")
        let dist = sandbox.appendingPathComponent("dist")
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let name = "Poor-Mans-Text-0.41.36.dmg"
        let distDMG = dist.appendingPathComponent(name)
        let distChecksum = dist.appendingPathComponent(name + ".sha256")
        try Data("published dmg payload".utf8).write(to: distDMG)

        func run(_ command: String) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", command, "test", helper.path, sandbox.path, distDMG.path, distChecksum.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        // 1. Nur das Paar in dist/ existiert (Arbeitsverzeichnis ist das Repo-Root).
        XCTAssertEqual(try run(#"(cd "$(dirname "$3")" && shasum -a 256 "$(basename "$3")" > "$(basename "$4")")"#), 0)
        let verifyScript = #"set -euo pipefail; source "$1"; cd "$2"; verify_dmg_checksum "$3" "$4""#
        XCTAssertEqual(try run(verifyScript), 0)

        // 2. Ein abweichendes Paar im Repo-Root darf das gültige Paar in dist/ nicht verfälschen.
        let rootDMG = sandbox.appendingPathComponent(name)
        let rootChecksum = sandbox.appendingPathComponent(name + ".sha256")
        try Data("stale root payload".utf8).write(to: rootDMG)
        try Data((String(repeating: "0", count: 64) + "  \(name)\n").utf8).write(to: rootChecksum)
        XCTAssertEqual(try run(verifyScript), 0)

        // 3. Ein beschädigtes Paar in dist/ muss scheitern, selbst wenn im Repo-Root ein gültiges Paar liegt.
        XCTAssertEqual(try run(#"(cd "$2" && shasum -a 256 "$(basename "$3")" > "$(basename "$4")")"#), 0)
        try Data("tampered dist payload".utf8).write(to: distDMG)
        XCTAssertNotEqual(try run(verifyScript), 0)

        // 4. Ein Dateiname mit angehängtem Suffix (Leerzeichen) darf die Namensprüfung nicht täuschen.
        let decoyDMG = dist.appendingPathComponent(name + " alt")
        try Data("decoy payload".utf8).write(to: decoyDMG)
        XCTAssertEqual(
            try run(#"(cd "$(dirname "$3")" && shasum -a 256 "$(basename "$3") alt" > "$(basename "$4")")"#),
            0)
        XCTAssertEqual(try run(verifyScript), 65)
    }

    func testAppcastUsesTheRequestedTagAndResolvesPackagesBeforeSecretInjection() throws {
        let workflow = try String(contentsOf: workflowURL, encoding: .utf8)
        let checkout = try XCTUnwrap(workflow.range(of: "- name: Check out source"))
        let resolve = try XCTUnwrap(workflow.range(of: "- name: Resolve pinned Sparkle package"))
        let signing = try XCTUnwrap(workflow.range(of: "- name: Generate signed appcast"))
        let upload = try XCTUnwrap(workflow.range(of: "- name: Upload Pages artifact"))
        let checkoutBlock = workflow[checkout.lowerBound..<resolve.lowerBound]
        let signingBlock = workflow[signing.lowerBound..<upload.lowerBound]

        XCTAssertTrue(checkoutBlock.contains("ref: ${{ env.RELEASE_TAG }}"))
        XCTAssertTrue(checkoutBlock.contains(#"git rev-parse "$RELEASE_TAG^{commit}""#))
        XCTAssertLessThan(resolve.lowerBound, signing.lowerBound)
        XCTAssertTrue(workflow[resolve.lowerBound..<signing.lowerBound].contains("swift package resolve"))
        XCTAssertFalse(signingBlock.contains("swift package resolve"))
        XCTAssertTrue(signingBlock.contains("sparkle_private_key=\"$SPARKLE_PRIVATE_KEY\""))
        XCTAssertTrue(signingBlock.contains("unset SPARKLE_PRIVATE_KEY"))
        XCTAssertTrue(signingBlock.contains(#"printf '%s' "$sparkle_private_key" | "$tool""#))
        XCTAssertFalse(signingBlock.contains(#"printf '%s' "$SPARKLE_PRIVATE_KEY""#))
    }

    private var workflowURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".github/workflows/publish-appcast.yml")
    }
}
