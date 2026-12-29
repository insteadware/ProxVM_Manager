import SwiftUI

/// CPU, memory, and disk for each host, then its storage.
struct HostUsageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // A larger cluster scrolls, so the virtual machines keep their space.
        if model.hosts.count + (model.storages.count + 2) / 3 > 4 {
            ScrollView { content }
                .frame(height: 190)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.hosts) { host in
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label {
                            Text(host.name).font(.callout.weight(.semibold))
                        } icon: {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(host.isOnline ? .green : .secondary)
                        }
                        Text(host.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: host.hasUsage ? 170 : nil, alignment: .leading)

                    if host.hasUsage {
                        UsageMeter(title: "CPU", usage: host.cpu)
                        UsageMeter(title: "Memory", usage: host.memory)
                        UsageMeter(title: "System disk", usage: host.systemDisk)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }

            if !model.storages.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 3), alignment: .leading, spacing: 10) {
                    ForEach(model.storages) { storage in
                        UsageMeter(title: "\(storage.name) (\(storage.location))", usage: storage.usage)
                    }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }
}

private struct UsageMeter: View {
    let title: String
    let usage: ResourceUsage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                // Red here too: macOS draws every bar gray in an inactive window.
                Text(usage?.percentText ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(usage?.isNearlyFull == true ? .red : .primary)
            }
            .font(.caption.weight(.medium))
            ProgressView(value: usage?.fraction ?? 0)
                .progressViewStyle(.linear)
                .tint(usage?.isNearlyFull == true ? .red : .accentColor)
            Text(usage?.detail ?? "Not available")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(usage.map { "\($0.percentText), \($0.detail)" } ?? "Not available")
    }
}
