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
    /// Gives up after a while, because a frozen page never answers.
    private func ask(_ web: WKWebView, _ name: String, _ text: String, wait: Double = 12) async {
        let t0 = Date()
        let done = XCTestExpectation()
        Task { await js(web, name, text); done.fulfill() }
        let result = await XCTWaiter.fulfillment(of: [done], timeout: wait)
        if result != .completed { print("PROBE \(name): NO ANSWER after \(Int(Date().timeIntervalSince(t0))) s") }
    }
    private func away(_ name: String, wire: String, overlap: Bool) async throws {
        KeepAwake.prepare()
        let web = try await view()
        let st = "({t:+v.currentTime.toFixed(1),p:v.paused,m:v.muted,ctx:ctx&&ctx.state,l4:an&&lev(440),l8:an&&lev(880),h:document.hidden})"
        await ask(web, "\(name) start", "navigator.audioSession.type='\(wire.isEmpty ? "auto" : "playback")';await run('A',`v.src='http://localhost:8099/a.mp4';\(wire)await v.play()`);await nap(2);return await run('A','return \(st)')", wait: 40)
        let awake = KeepAwake(); awake.start()
        UIApplication.shared.perform(Selector(("suspend")))
        for _ in 0..<60 where UIApplication.shared.applicationState != .background { try await Task.sleep(for: .seconds(0.5)) }
        print("PROBE \(name) state \(UIApplication.shared.applicationState.rawValue)")
        // What the app does: start the song again a few times, because iOS pauses it on the way out.
        for i in 0..<8 {
            try await Task.sleep(for: .seconds(1))
            await ask(web, "\(name) away \(i)", "return await run('A','var b=\(st);if(v.paused)v.play().catch(e=>log.push(String(e)));return [b,log]')", wait: 6)
        }
        if overlap {
            await ask(web, "\(name) B starts muted", "await run('B',`v.src='http://localhost:8099/b.mp4';wire();v.muted=true;await v.play()`);await nap(2);return [await run('A','return \(st)'),await run('B','return \(st)')]")
            await ask(web, "\(name) B unmuted", "await run('B','v.muted=false');await nap(2);return [await run('A','return \(st)'),await run('B','return \(st)')]")
            await ask(web, "\(name) A stops", "await run('A','v.pause()');await nap(3);return await run('B','return \(st)')")
        }
        try await Task.sleep(for: .seconds(45))
        await ask(web, "\(name) 45 s later", "return [await run('A','return \(st)'),await run('B','return \(st)')]")
        awake.stop()
    }
    func testTrials() async throws {
        KeepAwake.prepare()
        let web = try await view()
        for i in 1...4 { await ask(web, "trial \(i)", "return await trial(\(i))", wait: 60) }
        let awake = KeepAwake(); awake.start()
        UIApplication.shared.perform(Selector(("suspend")))
        for _ in 0..<60 where UIApplication.shared.applicationState != .background { try await Task.sleep(for: .seconds(0.5)) }
        try await Task.sleep(for: .seconds(6))
        for i in 1...4 { await ask(web, "away trial \(i)", "return await trial(\(i))", wait: 60) }
        awake.stop()
    }

    // MARK: SoundCloud's widget

    private func soundCloud(_ mode: String) async throws -> WKWebView {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://localhost:8099/hook.js")!)
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(source: String(decoding: data, as: UTF8.self).replacingOccurrences(of: "%MODE%", with: mode), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: CGRect(x: 0, y: 100, width: 356, height: 300), configuration: config)
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(web)
        web.load(URLRequest(url: URL(string: "http://localhost:8099/sc.html")!))
        for _ in 0..<40 {
            try await Task.sleep(for: .seconds(1.5))
            if (try? await web.callAsyncJavaScript("return typeof SC + typeof open_", contentWorld: .page) as? String) == "objectfunction" || (try? await web.callAsyncJavaScript("return typeof SC + typeof open_", contentWorld: .page) as? String) == "functionfunction" { break }
        }
        return web
    }
    func testSoundCloud() async throws {
        KeepAwake.prepare()
        for mode in ["wired", "plain"] {
            let web = try await soundCloud(mode)
            await ask(web, "\(mode) page", "navigator.audioSession.type='playback';return [typeof SC,navigator.userAgent]")
            for song in ["marshmellomusic/alone", "billieeilish/ocean-eyes", "travisscott-2/sicko-mode"] {
                await ask(web, "\(mode) \(song)", "var r=await open_('A','https://soundcloud.com/\(song)');W.A.play();await nap(12);return [r,await ask('A')]", wait: 60)
            }
            await ask(web, "\(mode) jump", "await open_('A','https://soundcloud.com/marshmellomusic/alone');W.A.play();await nap(8);W.A.seekTo(60000);await nap(6);return await ask('A',{rate:1.04,volume:0.3,gain:0.5})", wait: 60)
            await ask(web, "\(mode) after changes", "await nap(3);return await ask('A')", wait: 20)
            await ask(web, "\(mode) second", "await open_('B','https://soundcloud.com/billieeilish/ocean-eyes');W.B.play();await nap(10);return [await ask('A'),await ask('B')]", wait: 60)
            await ask(web, "\(mode) first again", "W.A.play();await nap(4);return [await ask('A'),await ask('B')]", wait: 30)
            await ask(web, "\(mode) first stops", "W.A.pause();W.B.play();await nap(4);return await ask('B')", wait: 30)
            let awake = KeepAwake(); awake.start()
            UIApplication.shared.perform(Selector(("suspend")))
            for _ in 0..<60 where UIApplication.shared.applicationState != .background { try await Task.sleep(for: .seconds(0.5)) }
            for i in 0..<4 { await ask(web, "\(mode) away \(i)", "await nap(2);var r=await ask('B');if(r&&r.el&&r.el.paused)W.B.play();return r", wait: 20) }
            try await Task.sleep(for: .seconds(20))
            await ask(web, "\(mode) away later", "return await ask('B')", wait: 20)
            awake.stop()
            web.removeFromSuperview()
        }
    }
}
