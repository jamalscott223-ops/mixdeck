import WebKit
import XCTest
@testable import Mixdeck

@MainActor
final class ProbeTests: XCTestCase {
    private func view() async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(source: "window.had=[typeof ManagedMediaSource,typeof MediaSource];try{delete window.ManagedMediaSource;Object.defineProperty(window,'ManagedMediaSource',{value:undefined})}catch(e){window.had.push(String(e))}", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: CGRect(x: 0, y: 100, width: 356, height: 300), configuration: config)
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(web)
        web.load(URLRequest(url: URL(string: "http://localhost:8099/main.html")!))
        for _ in 0..<40 {
            try await Task.sleep(for: .seconds(1.5))
            let ok = try? await web.callAsyncJavaScript("if (typeof run !== 'function') return 'no'; return String(await Promise.race([run('A','return typeof st').then(a => run('B','return typeof st').then(b => a + b)), nap(4)]))", contentWorld: .page) as? String
            if ok == "functionfunction" { break }
        }
        return web
    }
    private func js(_ web: WKWebView, _ name: String, _ text: String) async {
        var out = "nothing"
        do { out = String(describing: try await web.callAsyncJavaScript("return JSON.stringify(await (async()=>{\(text)})())", contentWorld: .page) ?? "nil") } catch { out = "ERROR \(error)" }
        print("PROBE \(name): \(out)")
    }
    func testProbe() async throws {
        KeepAwake.prepare()
        let one = try await view()
        await js(one, "mms", "return await run('A','return [had,typeof ManagedMediaSource]')")
        await js(one, "session", "navigator.audioSession.type='playback';return [navigator.audioSession.type,await run('A','return navigator.audioSession.type'),await run('B','return navigator.audioSession.type')]")
        let set = "v.src='http://localhost:8099/%.mp4';wire();"
        await js(one, "A alone", "await run('A',`\(set.replacingOccurrences(of: "%", with: "a"))await v.play()`);await nap(3);return await run('A','return st()')")
        await js(one, "A gain .1", "return await run('A','g.gain.value=.1;return g.gain.value')")
        let b = "v.src='http://localhost:8099/b.mp4';wire();v.muted=true;await v.play()"
        await js(one, "1 B starts muted", "await run('B',`\(b)`);await nap(3);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "2 B unmuted, A never muted", "await run('B','v.muted=false');await nap(3);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "3 A muted", "await run('A','v.muted=true');await nap(2);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "4 A paused, then started muted", "await run('A','v.pause()');await nap(1);await run('A','await v.play()');await nap(2);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "5 A unmuted", "await run('A','v.muted=false');await nap(2);return [await run('A','return st()'),await run('B','return st()')]")
        let awake = KeepAwake(); awake.start()
        await js(one, "6 B stopped", "await run('B','v.pause();v.currentTime=0;v.muted=true');return 1")
        UIApplication.shared.perform(Selector(("suspend")))
        try? await Task.sleep(for: .seconds(4))
        await js(one, "7 away", "return [document.hidden,await run('A','return st()')]")
        await js(one, "8 away, A play", "await run('A','await v.play()');await nap(4);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "9 away, B starts muted", "await run('B','await v.play()');await nap(3);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "10 away, B unmuted", "await run('B','v.muted=false');await nap(3);return [await run('A','return st()'),await run('B','return st()')]")
        await js(one, "11 away, A stops", "await run('A','v.pause()');await nap(5);return [await run('A','return st()'),await run('B','return st()')]")
        try? await Task.sleep(for: .seconds(40))
        await js(one, "12 away, 40 s later", "return [document.hidden,await run('B','return st()')]")
        awake.stop()
    }
}
