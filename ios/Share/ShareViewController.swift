import SwiftUI
import UniformTypeIdentifiers

/// "Mixdeck" in the share menu. It saves the link; the app opens the import when it is next in front.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        Task { @MainActor in
            guard let link = await findLink() else { return show(.noLink) }
            show(SharedInbox.put(link) ? .saved : .failed)
        }
    }

    private func findLink() async -> String? {
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            guard let item = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) else { continue }
            if let url = item as? URL, url.scheme?.hasPrefix("http") == true { return url.absoluteString }
        }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            guard let item = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) else { continue }
            if let text = item as? String, text.contains("http") { return text }
        }
        return nil
    }

    private func show(_ state: ShareResult.Outcome) {
        let host = UIHostingController(rootView: ShareResult(outcome: state) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
    }
}

struct ShareResult: View {
    enum Outcome { case saved, failed, noLink }
    let outcome: Outcome
    let done: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: outcome == .saved ? "checkmark.circle" : "exclamationmark.triangle")
        } description: {
            Text(detail)
        } actions: {
            Button("Done", action: done).buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private var title: String {
        switch outcome {
        case .saved: "Link saved"
        case .failed: "Couldn’t pass the link on"
        case .noLink: "No link found"
        }
    }
    private var detail: String {
        switch outcome {
        case .saved: "Open Mixdeck and it will read the playlist for you."
        case .failed: "In the other app, choose Copy Link. Then open Mixdeck, tap Import Playlist and paste it."
        case .noLink: "Open the playlist first, then share it. You can also copy its link and paste it in Mixdeck."
        }
    }
}
