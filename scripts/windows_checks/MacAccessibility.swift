// Den echten SwiftUI-Baum von außen prüfen. Nur die eigens gestartete
// Referenz-App ansprechen. Kein Fokuswechsel und keine globalen Tastendrücke.
import AppKit
import ApplicationServices

func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value as? T
}

func descendants(_ element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 24 else { return [] }
    let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
    return [element] + children.flatMap { descendants($0, depth: depth + 1) }
}

func bounds(_ node: AXUIElement) -> CGRect? {
    guard let p: AXValue = attribute(node, kAXPositionAttribute),
        let s: AXValue = attribute(node, kAXSizeAttribute) else { return nil }
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p, .cgPoint, &position), AXValueGetValue(s, .cgSize, &size) else { return nil }
    return CGRect(origin: position, size: size)
}

func fail(_ message: String) -> Never {
    print("AX: \(message)")
    exit(1)
}

guard let pid = Int32(CommandLine.arguments[1]), AXIsProcessTrusted(),
    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "org.poormanstext.ui-reference"
else { fail("Reference application or accessibility access missing") }
let variant = CommandLine.arguments[2]
let app = AXUIElementCreateApplication(pid)
let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
guard let window = windows.first, let frame = bounds(window) else { fail("No window for \(variant)") }
let all = descendants(window)
let ids: [String] = all.compactMap { attribute($0, kAXIdentifierAttribute) }
let roles: [String] = all.compactMap { attribute($0, kAXRoleAttribute) }
guard roles.count >= 3 else { fail("Empty AX hierarchy in \(variant)") }
var required = [String]()
if variant.hasSuffix("-start") || variant.hasSuffix("-minimum") {
    required = ["selectionChoose", "clipboardPaste", "manageProfiles", "conversionOptions"]
}
if variant.hasSuffix("-documents") || variant.hasSuffix("-wide") { required = ["batchSearch"] }
if ["pages", "selection", "sheets", "slides", "notes", "book", "large"].contains(where: { variant.hasSuffix("-" + $0) }) {
    required = ["selectionAll", "selectionConvert", "selectionPositions"]
}
for id in required {
    guard let element = all.first(where: { attribute($0, kAXIdentifierAttribute) == id }),
        let rect = bounds(element), !rect.isEmpty, frame.insetBy(dx: -1, dy: -1).contains(rect)
    else { fail("Missing or clipped \(id) in \(variant), window \(frame), IDs \(ids), roles \(roles.prefix(18))") }
    if id == "conversionOptions" {
        guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { fail("Options press failed") }
        var visible = false
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.05)
            let current = descendants(window)
            let titles: [String] = current.flatMap { element -> [String] in
                [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(element, $0) }
            }
            if titles.contains("Conversion Options") || titles.contains("Konvertierungsoptionen") {
                visible = true
                break
            }
        }
        guard visible else { fail("Options screen did not appear in \(variant)") }
    }
}
print("\(variant) AX \(roles.count) elements, \(required.count) controls checked")
