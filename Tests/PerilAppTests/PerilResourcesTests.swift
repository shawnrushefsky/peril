import Foundation
import XCTest
@testable import PerilApp

final class PerilResourcesTests: XCTestCase {
    func testFindsAssetsInPackagedAppAndHandlesMissingAssets() throws {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let swiftPackage = resources.appendingPathComponent("Peril_PerilApp.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: swiftPackage, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.peril.test.\(UUID())", "CFBundlePackageType": "APPL"],
            format: .xml, options: 0
        )
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: app))

        let font = swiftPackage.appendingPathComponent("Fraunces.ttf")
        try Data([0x00, 0x01, 0x00, 0x00]).write(to: font)
        let icon = resources.appendingPathComponent("AppIcon.icns")
        try Data([0x69]).write(to: icon)

        let foundFont = PerilResources.url(forResource: "Fraunces", withExtension: "ttf", in: bundle)
        XCTAssertEqual(foundFont?.resolvingSymlinksInPath(), font.resolvingSymlinksInPath())
        let foundIcon = PerilResources.url(forResource: "AppIcon", withExtension: "icns", in: bundle)
        XCTAssertEqual(foundIcon?.resolvingSymlinksInPath(), icon.resolvingSymlinksInPath())
        XCTAssertNil(PerilResources.url(forResource: "Missing", withExtension: "ttf", in: bundle))
    }

    func testFindsResourcesBesideNativeSwiftPMTestBundle() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let testBundle = directory.appendingPathComponent("PerilPackageTests.xctest", isDirectory: true)
        let resources = directory.appendingPathComponent("Peril_PerilApp.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: testBundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let font = resources.appendingPathComponent("Fraunces.ttf")
        try Data([0x00, 0x01, 0x00, 0x00]).write(to: font)

        let bundle = try XCTUnwrap(Bundle(url: testBundle))
        let foundFont = PerilResources.url(forResource: "Fraunces", withExtension: "ttf", in: bundle)
        XCTAssertEqual(foundFont?.resolvingSymlinksInPath(), font.resolvingSymlinksInPath())
    }

    func testSpeechStartupRequiresUsageDescriptionAndAllowsSmokeTestOptOut() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (index, usage) in [nil, "  ", "Transcribe player responses on the Mac"].enumerated() {
            let app = directory.appendingPathComponent("Peril\(index).app")
            let contents = app.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info = ["CFBundleIdentifier": "com.peril.test.\(UUID())", "CFBundlePackageType": "APPL"]
            info["NSSpeechRecognitionUsageDescription"] = usage
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
            let bundle = try XCTUnwrap(Bundle(url: app))
            XCTAssertEqual(STTService.shouldPromptForSpeechAtLaunch(in: bundle, arguments: []), index == 2)
            XCTAssertFalse(STTService.shouldPromptForSpeechAtLaunch(in: bundle,
                                                                   arguments: ["--skip-startup-speech-permission"]))
        }
    }
}
