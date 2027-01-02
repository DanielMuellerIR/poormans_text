import XCTest
@testable import PoorMansTextAppSupport
import PoorMansTextCore

@MainActor
final class AppProfileManagementTests: XCTestCase {
    private func fixture() throws -> (URL, UserDefaults, ConversionProfileStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ProfileManagement-\(UUID())")
        let suite = "ProfileManagement-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try FileManager.default.removeItem(at: root)
        }
        return (root, defaults, .init(directory: root.appendingPathComponent("profiles")))
    }

    func testRestoringOneUnsavedValueKeepsOtherChangesAndBinding() throws {
        let (root, defaults, store) = try fixture()
        let pdf = try PDFAnnotationFixture.make(in: root)
        let saved = try ConversionProfile(
            name: "Review",
            options: .init(frontmatter: true, ocrLanguages: ["de", "en"], pdfPages: IndexSelection("2")),
            boundSource: pdf
        )
        try store.save(saved)
        let app = AppModel(defaults: defaults, profileStore: store)
        try app.selectProfile(named: saved.name)
        app.settings.values.frontmatter = false
        app.settings.values.ocrLanguageCodes = "fr"
        let destination = root.appendingPathComponent("destination")
        app.settings.values.destinationFolder = destination
        let differences = AppProfileOption.all.filter {
            $0.differs(saved.options, ConversionProfileOptions(app.conversionOptions))
        }
        XCTAssertEqual(differences.map(\.id), ["Add YAML frontmatter", "OCR Languages"])
        let languages = try XCTUnwrap(differences.last)
        try app.restoreProfileValue(languages)
        XCTAssertEqual(app.conversionOptions.ocrLanguages, ["de", "en"])
        XCTAssertFalse(app.settings.values.frontmatter)
        XCTAssertEqual(app.settings.values.destinationFolder, destination)
        XCTAssertTrue(app.hasUnsavedProfileChanges)
        XCTAssertEqual(app.selectedProfile?.documentBinding, saved.documentBinding)
        XCTAssertEqual(try store.load(named: saved.name), saved)

        var changed = saved
        changed.options.ocrLanguages = ["fr"]
        try store.update(changed, replacing: saved)
        XCTAssertThrowsError(try app.restoreProfileValue(languages))
        XCTAssertEqual(app.conversionOptions.ocrLanguages, ["de", "en"])
    }

    func testPortableExportAndImportPreserveBindingAndRequireExplicitLocalPaths() throws {
        let (root, defaults, store) = try fixture()
        let pdf = try PDFAnnotationFixture.make(in: root)
        let source = try ConversionProfile(
            name: "External",
            options: .init(
                pandocExecutable: root.appendingPathComponent("pandoc"), pdfPages: IndexSelection("2")),
            boundSource: pdf, outputDirectory: root.appendingPathComponent("exports"), allowLocalTargets: true
        )
        try store.save(source, allowLocalTargets: true)
        let app = AppModel(defaults: defaults, profileStore: store)
        let portableURL = root.appendingPathComponent("portable.json")
        let localURL = root.appendingPathComponent("local.json")
        try app.exportProfile(source, to: portableURL)
        try app.exportProfile(source, to: localURL, includeLocalTargets: true)
        let portable = try ConversionProfileStore.readProfile(at: portableURL)
        let local = try ConversionProfileStore.readProfile(at: localURL)
        XCTAssertNil(portable.localTargets)
        XCTAssertEqual(portable.documentBinding, source.documentBinding)
        XCTAssertEqual(local, source)
        XCTAssertThrowsError(try app.exportProfile(source, to: portableURL, includeLocalTargets: true))
        XCTAssertEqual(try ConversionProfileStore.readProfile(at: portableURL), portable)

        var imported = local
        imported.name = "Imported"
        try app.importProfile(imported)
        let stored = try store.load(named: imported.name)
        XCTAssertNil(stored.localTargets)
        XCTAssertEqual(stored.documentBinding, source.documentBinding)
        XCTAssertNil(app.selectedProfileName)
        XCTAssertThrowsError(try app.importProfile(imported, includeLocalTargets: true))
        XCTAssertEqual(try store.load(named: imported.name), stored)

        imported.name = "Imported local"
        try app.importProfile(imported, includeLocalTargets: true)
        XCTAssertEqual(try store.load(named: imported.name), imported)
        XCTAssertThrowsError(try app.selectProfile(named: imported.name))
    }
}
