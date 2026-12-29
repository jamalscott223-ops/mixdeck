import SwiftUI
import UniformTypeIdentifiers

/// "Mixdeck" in the share menu. It saves the link; the app opens the import when it is next in front.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor in
            let link = await findLink()
            let saved = link.map(SharedInbox.put) ?? false
            show(link == nil ? .noLink : saved ? .saved : .failed)
        }
    }

    private func findLink() async -> String? {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, url.scheme?.hasPrefix("http") == true { return url.absoluteString }
        }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String, text.contains("http") { return text }
        }
        return nil
    }

    private func show(_ state: ShareResult.State) {
        let host = UIHostingController(rootView: ShareResult(state: state) { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

struct ShareResult: View {
    enum State { case saved, failed, noLink }
    let state: State
    let done: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(state == .saved ? "Ready to import" : state == .failed ? "Couldn’t pass the link on" : "No link found",
                  systemImage: state == .saved ? "checkmark.circle" : "exclamationmark.triangle")
        } description: {
            Text(state == .saved ? "Open Mixdeck to review the songs." : "In the other app, choose Copy link. Then open Mixdeck and paste it.")
        } actions: {
            Button("Done", action: done).buttonStyle(.borderedProminent)
        }
    }
}
