// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
import WebKit
@testable import Ambrosia

@Suite("ReaderWebViewBridge")
@MainActor
struct ReaderWebViewBridgeTests {

    @Test("classifyLink routes file, AO3, ambrosia book, external, and disabled links accurately")
    func linkPolicyClassification() throws {
        let fileURL = try #require(URL(string: "file:///tmp/work/ch2.xhtml#sec1"))
        let ao3URL = try #require(URL(string: "https://archiveofourown.org/works/12345"))
        let webURL = try #require(URL(string: "https://example.com/notes"))
        let bookURL = try #require(URL(string: "ambrosia://book/42"))
        let mailURL = try #require(URL(string: "mailto:author@example.com"))

        #expect(ReaderWebViewBridge.classifyLink(url: fileURL, allowLinkClicks: false, forceExternal: false) == .cancel)
        #expect(ReaderWebViewBridge.classifyLink(url: fileURL, allowLinkClicks: true, forceExternal: false) == .internalLink(fileURL))
        #expect(ReaderWebViewBridge.classifyLink(
            url: ao3URL,
            allowLinkClicks: true,
            forceExternal: false,
            isAO3WorkURL: { _ in true }
        ) == .ao3Link(ao3URL))
        #expect(ReaderWebViewBridge.classifyLink(
            url: ao3URL,
            allowLinkClicks: true,
            forceExternal: true,
            isAO3WorkURL: { _ in true }
        ) == .externalOpen(ao3URL))
        #expect(ReaderWebViewBridge.classifyLink(url: webURL, allowLinkClicks: true, forceExternal: false) == .externalOpen(webURL))
        #expect(ReaderWebViewBridge.classifyLink(url: bookURL, allowLinkClicks: true, forceExternal: false) == .ambrosiaBook(42))
        #expect(ReaderWebViewBridge.classifyLink(url: mailURL, allowLinkClicks: true, forceExternal: false) == .externalOpen(mailURL))
    }

    @Test("parseScriptMessage decodes positionUpdate, pageAction, and ignores unknown names")
    func scriptMessageDecoding() {
        let posEvent = ReaderWebViewBridge.parseScriptMessage(
            name: "positionUpdate",
            body: #"{"column":3,"totalColumns":12,"spineIndex":2,"fraction":0.5,"percent":0.25}"#
        )
        #expect(posEvent == .positionUpdate(column: 3, totalColumns: 12, spineIndex: 2, fraction: 0.5, percent: 0.25))

        let nextEvent = ReaderWebViewBridge.parseScriptMessage(
            name: "pageAction",
            body: #"{"action":"nextSpineItem"}"#
        )
        #expect(nextEvent == .nextSpineItem)

        let prevEvent = ReaderWebViewBridge.parseScriptMessage(
            name: "pageAction",
            body: #"{"action":"prevSpineItem"}"#
        )
        #expect(prevEvent == .prevSpineItem)

        let unknownEvent = ReaderWebViewBridge.parseScriptMessage(name: "unknownChannel", body: "x")
        #expect(unknownEvent == .ignored)
    }

    @Test("isAllowedNonLinkNavigation permits about:blank and extracted base URLs only")
    func nonLinkNavigationAllowlist() throws {
        let baseURL = try #require(URL(string: "file:///tmp/ambrosia-images/work-1"))
        let insideURL = try #require(URL(string: "file:///tmp/ambrosia-images/work-1/cover.png"))
        let outsideURL = try #require(URL(string: "file:///etc/passwd"))
        let aboutBlank = try #require(URL(string: "about:blank"))

        #expect(ReaderWebViewBridge.isAllowedNonLinkNavigation(type: .other, url: aboutBlank, allowedBaseURLs: [baseURL]))
        #expect(ReaderWebViewBridge.isAllowedNonLinkNavigation(type: .other, url: insideURL, allowedBaseURLs: [baseURL]))
        #expect(!ReaderWebViewBridge.isAllowedNonLinkNavigation(type: .other, url: outsideURL, allowedBaseURLs: [baseURL]))
        #expect(!ReaderWebViewBridge.isAllowedNonLinkNavigation(type: .reload, url: insideURL, allowedBaseURLs: [baseURL]))
    }

    @Test("jsStringLiteral escapes quotes and backslashes cleanly")
    func jsStringEscaping() {
        #expect(ReaderWebViewBridge.jsStringLiteral(#"a"b\c"#) == #""a\"b\\c""#)
    }

    @Test("ReaderWebViewDelegateProxy filters NSURLErrorCancelled and forwards real failures")
    func delegateProxyFailureFiltering() {
        var receivedErrors: [NSError] = []
        let callbacks = ReaderWebViewBridgeCallbacks(
            isTornDown: { false },
            onDidFinish: {},
            onNavigateInternalLink: { _ in },
            onRouteAO3Link: { _ in },
            onOpenAmbrosiaBookID: { _ in },
            onPositionUpdate: { _, _, _, _, _ in },
            onNextSpineItem: {},
            onPrevSpineItem: {},
            onHighlightAdded: { _, _, _ in },
            onHighlightTapped: { _, _, _ in }
        )
        let proxy = ReaderWebViewDelegateProxy(
            callbacks: callbacks,
            allowedBaseURLs: { [] },
            allowLinkClicks: { true },
            onDidFail: { error in receivedErrors.append(error as NSError) }
        )

        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let realFailure = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotOpenFile)
        proxy.handleFailure(cancelled)
        proxy.handleFailure(realFailure)

        #expect(ReaderWebViewDelegateProxy.shouldIgnoreNavigationFailure(cancelled))
        #expect(!ReaderWebViewDelegateProxy.shouldIgnoreNavigationFailure(realFailure))
        #expect(receivedErrors.count == 1)
        #expect(receivedErrors.first?.code == NSURLErrorCannotOpenFile)
    }
}
