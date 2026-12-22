import Foundation
import XCTest
@testable import MacDuo

final class LocalizationTests: XCTestCase {
    private var resources: URL {
        URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MacDuo/Resources")
    }

    private func strings(_ language: String, table: String = "Localizable") throws -> [String:String] {
        let data = try Data(contentsOf:resources.appendingPathComponent("\(language).lproj/\(table).strings"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from:data,format:nil) as? [String:String])
    }

    func testTranslationsCoverEnglishKeysAndPreserveFormatArguments() throws {
        let english = try strings("en")
        let pattern = try NSRegularExpression(pattern:"%(?:[0-9]+\\$)?(?:[0-9]*\\.)?[0-9]*[@dfsu]")
        func placeholders(_ text: String) -> [String] {
            pattern.matches(in:text,range:NSRange(text.startIndex...,in:text)).map {
                String(text[Range($0.range,in:text)!])
            }
        }
        for language in ["en","zh-Hans","zh-Hant","ja"] {
            let translated = try strings(language)
            XCTAssertEqual(Set(translated.keys),Set(english.keys),language)
            for (key,value) in translated {
                XCTAssertFalse(value.isEmpty,"\(language): \(key)")
                XCTAssertEqual(placeholders(key),placeholders(value),"\(language): \(key)")
            }
            XCTAssertFalse(try XCTUnwrap(strings(language,table:"InfoPlist")["NSScreenCaptureUsageDescription"]).isEmpty)
        }
    }

    /// Every literal key the app passes to `L10n` must exist, so no English
    /// source key silently shows in a translated interface.
    func testEveryKeyUsedInTheAppIsTranslated() throws {
        let english = try strings("en")
        let sources = resources.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at:sources,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "swift" }
        let pattern = try NSRegularExpression(pattern:#"L10n\.(?:text|format)\("((?:[^"\\]|\\.)*)""#)
        var used = Set<String>()
        for file in files {
            let source = try String(contentsOf:file,encoding:.utf8)
            for match in pattern.matches(in:source,range:NSRange(source.startIndex...,in:source)) {
                let raw = String(source[Range(match.range(at:1),in:source)!])
                used.insert(raw.replacingOccurrences(of:"\\n",with:"\n").replacingOccurrences(of:"\\\"",with:"\""))
            }
        }
        XCTAssertGreaterThan(used.count,50)
        for key in used.sorted() where !key.contains("\\(") {
            XCTAssertNotNil(english[key],"Missing translation key: \(key)")
        }
    }

    func testResourceBundleAndSourceKeyFallback() {
        XCTAssertEqual(L10n.text("missing.translation.key"),"missing.translation.key")
        XCTAssertFalse(L10n.format("Lid %.0f°",42.0).contains("%"))
        XCTAssertTrue(L10n.format("Lid %.0f°",42.0).contains("42"))
        XCTAssertFalse(L10n.format("Capture stopped: %@","example").contains("%@"))
    }
}
