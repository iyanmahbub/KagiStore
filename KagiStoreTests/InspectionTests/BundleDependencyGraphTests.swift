//
//  BundleDependencyGraphTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The nested-bundle tree: what the graph reports for valid layouts, and the
/// three structural problems signing and installation actually refuse.
///
/// Fixtures are synthetic. Identifiers use the `com.example.*` space so nothing
/// here depends on a real package, account, or device.
final class BundleDependencyGraphTests: XCTestCase {
    private let app = "com.example.host"

    private func graph(
        extensions: [AppBundleInfo.Extension] = [],
        frameworks: [String] = [],
        dynamicLibraries: [String] = []
    ) -> BundleDependencyGraph {
        BundleDependencyGraph.build(
            applicationIdentifier: app,
            applicationName: "Host",
            extensions: extensions,
            frameworks: frameworks,
            dynamicLibraries: dynamicLibraries)
    }

    private func finding(
        _ graph: BundleDependencyGraph,
        id: String
    ) -> BundleDependencyGraph.Finding? {
        graph.findings.first { $0.id == id }
    }

    // MARK: - Shape

    func testApplicationOnlyPackageIsUnblocked() {
        let graph = self.graph()
        XCTAssertEqual(graph.nodes.count, 1)
        XCTAssertEqual(graph.nodes.first?.role, .application)
        XCTAssertEqual(graph.nodes.first?.depth, 0)
        XCTAssertTrue(graph.findings.isEmpty)
        XCTAssertFalse(graph.isBlocked)
    }

    func testDirectExtensionIsProvisionedAndSitsOneLevelDown() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: "1.0", relativePath: "PlugIns/Widget.appex")
        ])
        let widget = graph.nodes.first { $0.role == .appExtension }
        XCTAssertEqual(widget?.parentID, app)
        XCTAssertEqual(widget?.depth, 1)
        XCTAssertEqual(graph.provisionedBundles.map(\.identifier).first, app)
        XCTAssertTrue(graph.findings.isEmpty)
    }

    func testExtensionPathThatEndsInAppIsANestedApplication() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.watchkitapp", name: "Watch",
                versionString: nil, relativePath: "Watch/Watch.app")
        ])
        XCTAssertEqual(graph.nodes.last { $0.role != .framework }?.role, .nestedApplication)
    }

    func testFrameworksAndLibrariesAreNotSeparatelyProvisioned() {
        let graph = self.graph(
            frameworks: ["PromiseKit.framework"],
            dynamicLibraries: ["libhook.dylib"])
        XCTAssertEqual(graph.provisionedBundles.count, 1)
        XCTAssertEqual(Set(graph.nodes.map(\.role)), [.application, .framework, .dynamicLibrary])
        XCTAssertFalse(graph.isBlocked)
    }

    func testRepeatedLibraryEntriesCollapse() {
        let graph = self.graph(dynamicLibraries: ["libhook.dylib", "libhook.dylib"])
        XCTAssertEqual(graph.nodes.filter { $0.role == .dynamicLibrary }.count, 1)
    }

    func testChildrenAreOrderedByPath() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.share", name: "Share",
                versionString: nil, relativePath: "PlugIns/Share.appex"),
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex"),
        ])
        XCTAssertEqual(
            graph.children(of: app).map(\.name), ["Share", "Widget"])
    }

    // MARK: - Duplicate identifiers

    func testTwoBundlesWithOneIdentifierBlockSigning() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex"),
            .init(
                bundleIdentifier: "com.example.host.widget", name: "WidgetCopy",
                versionString: nil, relativePath: "PlugIns/WidgetCopy.appex"),
        ])
        XCTAssertTrue(graph.isBlocked)
        let finding = finding(graph, id: "duplicate-identifier:com.example.host.widget")
        XCTAssertEqual(finding?.severity, .blocking)
        XCTAssertEqual(finding?.bundleIdentifiers, ["com.example.host.widget"])
    }

    // MARK: - Host prefix

    func testExtensionOutsideTheHostPrefixIsAWarningNotABlock() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "org.other.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex")
        ])
        XCTAssertFalse(graph.isBlocked)
        let finding = finding(graph, id: "host-prefix:org.other.widget")
        XCTAssertEqual(finding?.severity, .warning)
        XCTAssertTrue(finding?.message.contains(self.app) == true)
    }

    func testPrefixMatchRequiresTheDotBoundary() {
        // "com.example.hostile" has the app identifier as a string prefix but
        // is not a bundle nested in it.
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.hostile.widget", name: "Other",
                versionString: nil, relativePath: "PlugIns/Other.appex")
        ])
        XCTAssertNotNil(finding(graph, id: "host-prefix:com.example.hostile.widget"))
    }

    // MARK: - Nesting

    func testExtensionInsideAnExtensionBlocks() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex"),
            .init(
                bundleIdentifier: "com.example.host.widget.inner", name: "Inner",
                versionString: nil, relativePath: "PlugIns/Widget.appex/Inner.appex"),
        ])
        XCTAssertTrue(graph.isBlocked)
        let finding = finding(graph, id: "nested-extension:com.example.host.widget.inner")
        XCTAssertEqual(finding?.severity, .blocking)
        XCTAssertEqual(
            finding?.bundleIdentifiers,
            ["com.example.host.widget", "com.example.host.widget.inner"])
        let inner = graph.nodes.first { $0.name == "Inner" }
        XCTAssertEqual(inner?.depth, 2)
        XCTAssertEqual(inner?.parentID, "com.example.host.widget")
    }

    func testSiblingDirectoriesWithAClashingPrefixDoNotNest() {
        // "PlugIns/AB.appex" is not inside "PlugIns/A.appex", even though the
        // path starts with the same characters.
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.a", name: "A",
                versionString: nil, relativePath: "PlugIns/A.appex"),
            .init(
                bundleIdentifier: "com.example.host.ab", name: "AB",
                versionString: nil, relativePath: "PlugIns/AB.appex"),
        ])
        XCTAssertEqual(
            graph.nodes.first { $0.name == "AB" }?.parentID, app)
        XCTAssertFalse(graph.isBlocked)
    }

    func testWatchLayoutNestsItsExtensionUnderTheWatchApplication() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.watchkitapp", name: "Watch",
                versionString: nil, relativePath: "Watch/Watch.app"),
            .init(
                bundleIdentifier: "com.example.host.watchkitapp.extension", name: "WatchExtension",
                versionString: nil, relativePath: "Watch/Watch.app/PlugIns/WatchExtension.appex"),
        ])
        let extensionNode = graph.nodes.first { $0.name == "WatchExtension" }
        XCTAssertEqual(extensionNode?.parentID, "com.example.host.watchkitapp")
        XCTAssertEqual(extensionNode?.depth, 2)
        // A watch extension is nested inside a watch *app*, not inside another
        // extension, so this layout is valid.
        XCTAssertFalse(graph.isBlocked)
    }

    // MARK: - Unknown placement

    func testEntryWithoutAPathIsNotedRatherThanGuessed() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: nil)
        ])
        let finding = finding(graph, id: "placement-unknown:com.example.host.widget")
        XCTAssertEqual(finding?.severity, .note)
        XCTAssertFalse(graph.isBlocked)
        XCTAssertEqual(graph.nodes.first { $0.role == .appExtension }?.depth, 1)
    }

    // MARK: - Determinism

    func testFindingsAreOrderedBySeverityThenIdentifier() {
        let graph = self.graph(extensions: [
            .init(
                bundleIdentifier: "org.other.widget", name: "Outside",
                versionString: nil, relativePath: "PlugIns/Outside.appex"),
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex"),
            .init(
                bundleIdentifier: "com.example.host.widget", name: "WidgetCopy",
                versionString: nil, relativePath: "PlugIns/WidgetCopy.appex"),
        ])
        XCTAssertEqual(graph.findings.first?.severity, .blocking)
        let severities = graph.findings.map(\.severity)
        XCTAssertEqual(severities, severities.sorted())
    }

    func testSameInputProducesTheSameGraph() {
        let extensions: [AppBundleInfo.Extension] = [
            .init(
                bundleIdentifier: "com.example.host.widget", name: "Widget",
                versionString: nil, relativePath: "PlugIns/Widget.appex")
        ]
        XCTAssertEqual(graph(extensions: extensions), graph(extensions: extensions))
    }
}
