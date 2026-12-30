// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import NaturalLanguage
import WebKit

/// The calls the bridge answers from macOS itself, with no browser code.
extension ExtensionHostBridge {
    func system(_ method: String, _ params: [String: Any], _ context: WKWebExtensionContext) async throws -> Any {
        let key = ObjectIdentifier(context)
        switch method {
        // MARK: offscreen
        case "offscreen.hasDocument":
            try requirePermission("offscreen", in: context)
            return offscreenDocuments[key] != nil

        case "offscreen.createDocument":
            try requirePermission("offscreen", in: context)
            guard let raw = params["url"] as? String, !raw.isEmpty else {
                throw ExtensionHostError.invalidArguments("offscreen.createDocument() requires a url.")
            }
            guard offscreenDocuments[key] == nil else {
                throw ExtensionHostError.failed("Only a single offscreen document may be created.")
            }
            guard let configuration = context.webViewConfiguration else {
                throw ExtensionHostError.failed("The extension’s web view configuration isn’t available.")
            }
            let url = raw.contains("://") ? URL(string: raw) : context.baseURL.appending(path: ExtensionCompatibility.normalized(raw))
            guard let url, url.absoluteString.hasPrefix(context.baseURL.absoluteString) else {
                throw ExtensionHostError.invalidArguments("offscreen.createDocument() requires a page of the extension.")
            }
            // Chrome resolves createDocument once the document has loaded, so its listeners are in place for the
            // messages that usually follow.
            let webView = WKWebView(frame: .zero, configuration: configuration)
            let loader = PageLoad()
            webView.navigationDelegate = loader
            offscreenDocuments[key] = OffscreenDocument(webView: webView, url: url)
            webView.load(URLRequest(url: url))
            try await loader.finished()
            webView.navigationDelegate = nil
            return NSNull()

        case "offscreen.closeDocument":
            try requirePermission("offscreen", in: context)
            guard offscreenDocuments.removeValue(forKey: key) != nil else {
                throw ExtensionHostError.notFound("No current offscreen document.")
            }
            return NSNull()

        // MARK: runtime.getContexts (the contexts WebKit doesn't report)
        case "runtime.getContexts":
            let types = Set(params["contextTypes"] as? [String] ?? [])
            let origin = context.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var contexts: [[String: Any]] = []
            if types.isEmpty || types.contains("OFFSCREEN_DOCUMENT"), let document = offscreenDocuments[key] {
                contexts.append(["contextType": "OFFSCREEN_DOCUMENT", "contextId": "offscreen-\(key)", "documentId": "offscreen-\(key)",
                                 "documentOrigin": origin, "documentUrl": document.url.absoluteString, "incognito": false,
                                 "tabId": -1, "windowId": -1, "frameId": 0])
            }
            if types.isEmpty || types.contains("BACKGROUND"), context.webExtension.hasBackgroundContent {
                contexts.append(["contextType": "BACKGROUND", "contextId": "background-\(key)", "incognito": false,
                                 "tabId": -1, "windowId": -1, "frameId": -1])
            }
            return contexts

        // MARK: i18n
        case "i18n.detectLanguage":
            return Language.detect(params["text"] as? String ?? "")

        // MARK: idle
        case "idle.queryState":
            try requirePermission("idle", in: context)
            let threshold = max(15, params["detectionIntervalInSeconds"] as? Int ?? 60)
            let anyInput = CGEventType(rawValue: ~0) ?? .mouseMoved
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            return idle >= Double(threshold) ? "idle" : "active"

        // MARK: power
        case "power.requestKeepAwake":
            try requirePermission("power", in: context)
            try requestPowerAssertion(for: key, display: params["level"] as? String == "display")
            return NSNull()

        case "power.releaseKeepAwake":
            try requirePermission("power", in: context)
            releasePowerAssertion(for: key)
            return NSNull()

        // MARK: system
        case "system.cpu.getInfo":
            try requirePermission("system.cpu", in: context)
            return SystemInfo.cpu()
        case "system.memory.getInfo":
            try requirePermission("system.memory", in: context)
            return SystemInfo.memory()
        case "system.display.getInfo":
            try requirePermission("system.display", in: context)
            return SystemInfo.displays()
        case "system.storage.getInfo":
            try requirePermission("system.storage", in: context)
            return SystemInfo.storage()

        // MARK: tts
        case "tts.speak":
            try requirePermission("tts", in: context)
            return try speech.speak(params["utterance"] as? String ?? "", enqueue: params["enqueue"] as? Bool ?? false,
                                    voiceName: params["voiceName"] as? String, language: params["lang"] as? String,
                                    rate: params["rate"] as? Double, pitch: params["pitch"] as? Double,
                                    volume: params["volume"] as? Double, owner: key)
        case "tts.finished":
            try requirePermission("tts", in: context)
            return await speech.finished(params["id"] as? Int ?? -1)
        case "tts.stop":
            try requirePermission("tts", in: context)
            speech.stop(owner: key)
            return NSNull()
        case "tts.pause":
            try requirePermission("tts", in: context)
            speech.pause()
            return NSNull()
        case "tts.resume":
            try requirePermission("tts", in: context)
            speech.resume()
            return NSNull()
        case "tts.isSpeaking":
            try requirePermission("tts", in: context)
            return speech.isSpeaking
        case "tts.getVoices":
            try requirePermission("tts", in: context)
            return Speech.voices()

        // MARK: fontSettings
        case "fontSettings.getFontList":
            try requirePermission("fontSettings", in: context)
            return NSFontManager.shared.availableFontFamilies.map { ["fontId": $0, "displayName": $0] }

        // MARK: EyeDropper
        case "eyeDropper.open":
            // The sampler can't be cancelled from code; an aborted open ignores the answer.
            let color: NSColor? = await withCheckedContinuation { continuation in
                NSColorSampler().show { continuation.resume(returning: $0) }
            }
            guard let rgb = color?.usingColorSpace(.sRGB) else { return NSNull() }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                .map { String(format: "%02x", min(255, max(0, Int(($0 * 255).rounded())))) }
            return "#" + channels.joined()

        default:
            throw ExtensionHostError.unsupported(method)
        }
    }

    // MARK: Power assertions

    func requestPowerAssertion(for key: ObjectIdentifier, display: Bool) throws {
        releasePowerAssertion(for: key)
        var assertion: IOPMAssertionID = 0
        let type = (display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        let result = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "A web extension asked to keep the Mac awake" as CFString, &assertion)
        guard result == kIOReturnSuccess else {
            throw ExtensionHostError.failed("macOS refused to keep the Mac awake (IOKit error \(result)).")
        }
        powerAssertions[key] = assertion
    }

    func releasePowerAssertion(for key: ObjectIdentifier) {
        if let assertion = powerAssertions.removeValue(forKey: key) { IOPMAssertionRelease(assertion) }
    }
}

/// Language detection for `i18n.detectLanguage` and `WKWebExtensionTab.detectWebpageLocale`.
public enum Language {
    /// Chrome's answer to `i18n.detectLanguage(text)`: up to three languages with percentages, and whether the
    /// top one is reliable.
    public static func detect(_ text: String) -> [String: Any] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3).sorted { $0.value > $1.value }
        return [
            "isReliable": (hypotheses.first?.value ?? 0) >= 0.5,
            "languages": hypotheses.map { ["language": $0.key.rawValue, "percentage": Int(($0.value * 100).rounded())] },
        ]
    }

    /// The language of the page in `webView`, as Chrome's `tabs.detectLanguage` finds it: the document's declared
    /// language, else the language of its text. Nil when neither is known. Use it to implement
    /// `WKWebExtensionTab.detectWebpageLocale(for:completionHandler:)`.
    @MainActor public static func ofPage(in webView: WKWebView) async throws -> Locale? {
        let script = """
            const lang = (document.documentElement.lang || document.querySelector('meta[http-equiv="content-language" i]')?.content || '').trim();
            return { lang, text: lang ? '' : (document.body?.innerText ?? '').slice(0, 4000) };
            """
        guard let page = try await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? [String: Any] else { return nil }
        if let lang = page["lang"] as? String, !lang.isEmpty {
            return Locale(identifier: lang.split(separator: ",").first.map(String.init) ?? lang)
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(page["text"] as? String ?? "")
        guard let language = recognizer.dominantLanguage, (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.5 else { return nil }
        return Locale(identifier: language.rawValue)
    }
}

/// What `system.cpu`, `system.memory`, `system.display` and `system.storage` report.
enum SystemInfo {
    static func cpu() -> [String: Any] {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var brand = [UInt8](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
        let model = String(decoding: brand.prefix { $0 != 0 }, as: UTF8.self)
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let processors = (0..<ProcessInfo.processInfo.processorCount).map { _ in
            ["usage": ["user": 0, "kernel": 0, "idle": 0, "total": 0]]
        }
        return ["numOfProcessors": processors.count, "archName": architecture, "modelName": model.isEmpty ? "Apple" : model,
                "features": [String](), "processors": processors, "temperatures": [Double]()]
    }

    static func memory() -> [String: Any] {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let pageSize = UInt64(sysconf(_SC_PAGESIZE))
        let available = result == KERN_SUCCESS
            ? (UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)) * pageSize : total / 2
        return ["capacity": total, "availableCapacity": min(available, total)]
    }

    @MainActor static func displays() -> [[String: Any]] {
        let primary = NSScreen.screens.first
        return NSScreen.screens.enumerated().map { index, screen in
            let frame = screen.frame
            let visible = screen.visibleFrame
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return [
                "id": "\(number == 0 ? UInt32(index) : number)", "name": screen.localizedName, "isPrimary": screen === primary,
                "isInternal": number != 0 && CGDisplayIsBuiltin(number) != 0, "isEnabled": true, "isUnified": false,
                "dpiX": Double(72 * screen.backingScaleFactor), "dpiY": Double(72 * screen.backingScaleFactor), "rotation": 0,
                "bounds": ["left": Int(frame.minX), "top": Int(frame.minY), "width": Int(frame.width), "height": Int(frame.height)],
                "workArea": ["left": Int(visible.minX), "top": Int(visible.minY), "width": Int(visible.width), "height": Int(visible.height)],
                "overscan": ["left": 0, "top": 0, "right": 0, "bottom": 0],
                "displayZoomFactor": 1, "modes": [[String: Any]](), "hasTouchSupport": false, "hasAccelerometerSupport": false,
            ]
        }
    }

    static func storage() -> [[String: Any]] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeIsRemovableKey, .volumeUUIDStringKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return ["id": values.volumeUUIDString ?? url.path, "name": values.volumeName ?? url.lastPathComponent,
                    "type": values.volumeIsRemovable == true ? "removable" : "fixed", "capacity": values.volumeTotalCapacity ?? 0]
        }
    }
}

/// Waits for a web view's first navigation to finish.
@MainActor
final class PageLoad: NSObject, WKNavigationDelegate {
    private var outcome: Result<Void, any Error>?
    private var waiter: CheckedContinuation<Void, any Error>?

    func finished() async throws {
        if let outcome { return try outcome.get() }
        try await withCheckedThrowingContinuation { waiter = $0 }
    }

    private func finish(_ result: Result<Void, any Error>) {
        guard outcome == nil else { return }
        outcome = result
        waiter?.resume(with: result)
        waiter = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(error))
    }
}
