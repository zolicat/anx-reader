import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()

// Exercise the same page and messages used by the Flutter reading surface.
let probe = #"""
window.qa = 'waiting'
let last, started = false
window.flutter_inappwebview = { async callHandler(name, data) {
    if (name === 'onRelocated') last = data
    if (name === 'onMetadata') {
        const pdf = JSON.parse(new URL(location.href).searchParams.get('url')).endsWith('.pdf')
        window.qa = data && (!pdf || data.cover?.startsWith('data:image/')) ? 'PASS metadata' : 'FAIL metadata'
        return
    }
    if (name !== 'onSetToc' || started) return
    started = true
    const settle = () => new Promise(resolve => setTimeout(resolve, 350))
    const pos = () => [reader.view.renderer.index, last?.chapterCurrentPage,
                       last?.cfi || reader.view.lastLocation?.cfi].join(':')
    try {
        await settle()
        if (JSON.parse(new URL(location.href).searchParams.get('url')).endsWith('.epub')) {
            // Simulate late-loading content after the visible page.
            const renderer = reader.view.renderer
            const doc = renderer.getContents()[0].doc
            const before = last.chapterTotalPages
            const original = last.cfi
            const tail = doc.createElement('section')
            tail.textContent = 'chapter '.repeat(2400)
            doc.body.append(tail)
            renderer.render()
            await settle()
            const total = renderer.pages - 2
            if (before === total || original !== reader.view.lastLocation.cfi ||
                last.chapterTotalPages !== total) {
                window.qa = 'FAIL reflow pages ' + [before, total, last.chapterTotalPages,
                    original === reader.view.lastLocation.cfi].join(' ')
                return
            }
        }
        const first = pos()
        await window.nextPage()
        await settle()
        const second = pos()
        await window.prevPage()
        await settle()
        if (first === second || pos() !== first) { window.qa = 'FAIL positions'; return }
        if (JSON.parse(new URL(location.href).searchParams.get('url')).endsWith('.epub')) {
            window.initTts()
            const end = reader.view.tts.end()
            if (!end || await window.ttsNext() !== '新章首句。' ||
                window.ttsCollectDetails(2, true)[0]?.text !== '新章首句。' ||
                await window.ttsNext() !== '新章末句。' ||
                await window.ttsNext() !== '' || await window.ttsPrev() !== '新章首句。' ||
                !(await window.ttsPrev()) || reader.view.renderer.getContents()[0].index !== 0) {
                window.qa = 'FAIL chapter transition'
                return
            }
        }
        window.qa = 'PASS forward/back'
    } catch { window.qa = 'FAIL turn' }
} }
"""#

Task { @MainActor in
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(WKUserScript(
        source: probe, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 740), configuration: config)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    if CommandLine.arguments.contains("--visible") {
        window.center()
        window.orderFrontRegardless()
    } else {
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderFront(nil)
    }
    let paths = CommandLine.arguments.dropFirst().filter { $0 != "--visible" }
    guard !paths.isEmpty else { exit(2) }
    for path in paths {
        guard let url = URL(string: path), url.host == "127.0.0.1", url.scheme == "http" else { exit(2) }
        let start = Date()
        _ = try? await view.evaluateJavaScript("window.qa='waiting'")
        view.load(URLRequest(url: url))
        var status = "timeout"
        for _ in 0..<96 {
            try? await Task.sleep(nanoseconds: 125000000)
            if !view.isLoading, let value = try? await view.evaluateJavaScript("window.qa") as? String,
               value != "waiting" {
                status = value
                break
            }
        }
        print(status, Int(1000 * Date().timeIntervalSince(start)), "ms")
        if !status.hasPrefix("PASS") { exit(1) }
    }
    exit(0)
}
app.run()
