import SwiftUI

struct TrustCertificateView: View {
    let challenge: TrustChallenge
    let decision: (Bool) -> Void
    @State private var hasVerifiedFingerprint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: isChange ? "xmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(isChange ? .red : .orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isChange ? "Warning: This Server's Certificate Has Changed" : "Verify This Server Certificate")
                        .font(.title2.weight(.semibold))
                    Text(isChange
                         ? "It is not the certificate you approved before, and macOS could not validate it."
                         : "macOS could not validate the certificate using its normal trust chain.")
                        .foregroundStyle(.secondary)
                }
            }

            if isChange {
                Text("Someone may be intercepting this connection to steal your password. This also happens when Proxmox renews or replaces its certificate. If you did not expect a change, cancel and find out why before connecting.")
                    .fontWeight(.medium)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Compare the SHA-256 fingerprint below with the one shown by `pvenode cert info` on the server's own console. Use the pveproxy-ssl.pem entry if there is one, otherwise pve-ssl.pem. The Proxmox web interface lists the same certificates under your node → System → Certificates, but a browser on this network could be intercepted too.")
                .fixedSize(horizontal: false, vertical: true)

            if !challenge.issues.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("macOS validation issues")
                        .font(.callout.weight(.semibold))
                    ForEach(challenge.issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(.orange)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Server", value: challenge.endpoint)
                if let previousFingerprint = challenge.previousFingerprint {
                    fingerprintRow("Previously approved SHA-256", previousFingerprint)
                }
                fingerprintRow(isChange ? "New certificate SHA-256" : "Certificate SHA-256", challenge.fingerprint)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))

            Toggle(isOn: $hasVerifiedFingerprint) {
                Text(isChange
                     ? "I know why the certificate changed, and I have independently verified the new SHA-256 fingerprint."
                     : "I have independently verified this exact SHA-256 fingerprint using a trusted source.")
                    .fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)

            Label("Your approval is remembered for this exact host, port, and certificate. You will be warned if the certificate changes. To undo it, use Forget in Settings.", systemImage: "checkmark.seal")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { decision(false) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isChange {
                    // Deliberately not the default action: Return must not
                    // replace a certificate that was approved before.
                    Button("Replace Trusted Certificate", role: .destructive) { decision(true) }
                        .disabled(!hasVerifiedFingerprint)
                } else {
                    Button("Trust This Certificate") { decision(true) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!hasVerifiedFingerprint)
                }
            }
        }
        .padding(26)
        .frame(width: 590)
    }

    private var isChange: Bool { challenge.isCertificateChange }

    private func fingerprintRow(_ title: String, _ fingerprint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(fingerprint)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
