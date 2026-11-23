import Observation
import SwiftUI
import UIKit

/// Presents a session full screen from UIKit, so the session's controller can ask for pointer lock
/// (`prefersPointerLocked`): a captured mouse then drives the Mac's pointer with raw movement.
struct SessionPresenter: UIViewControllerRepresentable {
    @Binding var session: SessionModel?

    final class Coordinator {
        weak var current: SessionHostController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        let current = coordinator.current
        if let model = session {
            guard current?.model !== model else { return }
            model.onClose = { session = nil }
            let host = SessionHostController(model: model)
            coordinator.current = host
            DispatchQueue.main.async {
                if let current {
                    current.model.disconnect()
                    current.dismiss(animated: false) { anchor.present(host, animated: true) }
                } else {
                    anchor.present(host, animated: true)
                }
            }
        } else if let current {
            coordinator.current = nil
            current.dismiss(animated: true)
        }
    }
}

final class SessionHostController: UIHostingController<AnyView> {
    let model: SessionModel
    private var watcher: Task<Void, Never>?
    private var lockObserver: NSObjectProtocol?
    private var sceneObservers: [NSObjectProtocol] = []

    init(model: SessionModel) {
        self.model = model
        super.init(rootView: AnyView(SessionView(model: model)))
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var prefersPointerLocked: Bool { model.wantsPointerCapture }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        watcher = Task { [weak self, model] in
            for await _ in Observations({ model.wantsPointerCapture }) {
                self?.setNeedsUpdateOfPrefersPointerLocked()
            }
        }
        lockObserver = NotificationCenter.default.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncLock() }
        }
        syncLock()
        let center = NotificationCenter.default
        sceneObservers = [
            center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: view.window?.windowScene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.sceneChanged(.background) }
            },
            center.addObserver(forName: UIScene.didActivateNotification, object: view.window?.windowScene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.sceneChanged(.active) }
            },
        ]
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        watcher?.cancel()
        if let lockObserver { NotificationCenter.default.removeObserver(lockObserver) }
        sceneObservers.forEach(NotificationCenter.default.removeObserver)
        sceneObservers = []
    }

    private func syncLock() {
        model.pointerLocked = view.window?.windowScene?.pointerLockState?.isLocked ?? false
    }
}
