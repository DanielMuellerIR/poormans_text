#!/usr/bin/env swift
import CryptoKit
import Foundation
import Security

// Der private Schlüssel verlässt den lokalen Schlüsselbund nur zum Signieren
// im Arbeitsspeicher. Ein fehlender Schlüssel darf nie unbemerkt ersetzt werden.
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.poormans-text.windows-update",
    kSecAttrAccount as String: "p256-v1",
]
func signingKey(create: Bool) throws -> P256.Signing.PrivateKey {
    var item: CFTypeRef?
    var lookup = query
    lookup[kSecReturnData as String] = true
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecItemNotFound && create {
        let key = P256.Signing.PrivateKey()
        var insert = query
        insert[kSecValueData as String] = key.rawRepresentation
        let result = SecItemAdd(insert as CFDictionary, nil)
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        return key
    }
    guard status == errSecSuccess, let bytes = item as? Data else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return try P256.Signing.PrivateKey(rawRepresentation: bytes)
}

struct Package: Encodable {
    let size: Int
    let sha256: String
    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.starts(with: [0x4d, 0x5a]), data.count <= 1024 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        size = data.count
        sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
struct Manifest: Encodable {
    let schema = "org.poormans-text.windows.1"
    let version: String
    let x64, arm64: Package
}
struct Envelope: Encodable {
    let payload, signature: Data
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--init"] {
        print(try signingKey(create: true).publicKey.derRepresentation.base64EncodedString())
        return
    }
    guard args.count == 2, args[0].range(of: #"\A(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}\z"#, options: .regularExpression) != nil else {
        fputs("Usage: swift scripts/sign_windows_update.swift --init | VERSION PACKAGE_DIRECTORY\n", stderr)
        exit(64)
    }
    let key = try signingKey(create: false)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("windows/App/WindowsUpdate.cs"), encoding: .utf8)
    guard source.contains("\"" + key.publicKey.derRepresentation.base64EncodedString() + "\"") else {
        fputs("Der Schlüssel stimmt nicht mit dem der Windows-App überein.\n", stderr)
        exit(1)
    }
    let folder = URL(fileURLWithPath: args[1], isDirectory: true)
    func package(_ arch: String) throws -> Package {
        try Package(folder.appendingPathComponent("Poor-Mans-Text-\(args[0])-windows-\(arch)-Setup.exe"))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let payload = try encoder.encode(Manifest(version: args[0], x64: package("x64"), arm64: package("arm64")))
    let signature = try key.signature(for: payload).rawRepresentation
    try encoder.encode(Envelope(payload: payload, signature: signature))
        .write(to: folder.appendingPathComponent("windows-update.json"), options: .withoutOverwriting)
}
do { try run() } catch {
    fputs("Windows-Signatur fehlgeschlagen: \(error.localizedDescription)\n", stderr)
    exit(1)
}
