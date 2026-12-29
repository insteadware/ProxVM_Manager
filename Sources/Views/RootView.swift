import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content
            .background(Color(nsColor: .windowBackgroundColor))
            .sheet(item: Bindable(model).trustChallenge) { challenge in
                TrustCertificateView(challenge: challenge) { approved in
                    model.resolveTrustChallenge(approved: approved)
                }
                .environment(model)
                .interactiveDismissDisabled()
            }
            .sheet(item: Bindable(model).sshDraft) { draft in
                SSHConnectionView(initialDraft: draft)
                    .environment(model)
            }
            .confirmationDialog(
                "Confirm VM Action",
                isPresented: Binding(
                    get: { model.actionRequest != nil },
                    set: { if !$0 { model.actionRequest = nil } }
                ),
                presenting: model.actionRequest
            ) { request in
                ForEach(VMAction.allCases) { action in
                    if action == request.action {
                        Button(role: action == .stop ? .destructive : nil) {
                            model.confirmRequestedAction()
                        } label: {
                            Text(request.action.title)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    model.actionRequest = nil
                }
            } message: { request in
                Text(request.action.confirmationMessage(for: request.vm))
            }
            .alert(
                "ProxVM Manager",
                isPresented: Binding(
                    get: { model.errorMessage != nil },
                    set: { if !$0 { model.errorMessage = nil } }
                )
            ) {
                Button("OK") { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .disconnected, .connecting:
            ConnectionView()
        case .connected:
            InventoryView()
        }
    }
}
