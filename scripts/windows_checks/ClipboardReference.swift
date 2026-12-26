import AppKit

// Reale Pasteboard-Darstellung von AppKit ohne Zugriff auf die Zwischenablage.
let text = NSMutableAttributedString(string: "Grüße aus Köln")
let attachment = NSTextAttachment()
let wrapper = FileWrapper(regularFileWithContents: Data("PMT_ATTACHMENT".utf8))
wrapper.preferredFilename = "probe.txt"
attachment.fileWrapper = wrapper
text.append(NSAttributedString(attachment: attachment))
let data = try text.data(
    from: NSRange(location: 0, length: text.length),
    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .withoutOverwriting)
