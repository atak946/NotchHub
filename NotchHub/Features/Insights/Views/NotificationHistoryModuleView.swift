import SwiftUI

/// "Bildirimler" tab: mirrored notifications, newest first; a row expands in place to its full text.
struct NotificationHistoryModuleView: View {
    let history: NotificationHistoryStore?
    let isMirrorRunning: Bool
    let onOpen: (String) -> Void

    @State private var expandedID: UUID?

    var body: some View {
        Group {
            if let history, !history.entries.isEmpty {
                list(history)
            } else {
                emptyState
            }
        }
        .onAppear { history?.prune() }
    }

    private func list(_ history: NotificationHistoryStore) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Son 7 gün · \(history.entries.count) bildirim")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Tümünü temizle") { history.clear() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(history.entries) { entry in
                        NotificationHistoryRow(
                            entry: entry,
                            isExpanded: expandedID == entry.id,
                            onToggle: { toggle(entry.id) },
                            onOpen: { onOpen(entry.app) },
                            onDelete: { history.remove(id: entry.id) }
                        )
                    }
                }
            }
        }
    }

    private func toggle(_ id: UUID) {
        withAnimation(.snappy(duration: 0.2)) {
            expandedID = expandedID == id ? nil : id
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "bell")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
            Text(emptyTitle)
                .font(.system(size: 13, weight: .semibold))
            Text(emptyCaption)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isHistoryOn: Bool { history?.isEnabled ?? false }

    private var emptyTitle: LocalizedStringKey {
        isHistoryOn ? "Henüz bildirim yok" : "Bildirim geçmişi kapalı"
    }

    private var emptyCaption: LocalizedStringKey {
        guard isHistoryOn else { return "Ayarlar › Bildirimler'den açabilirsin." }
        return isMirrorRunning
            ? "Çentikte gösterilen bildirimler 7 gün burada kalır."
            : "Bildirim yansıtma ve Durum modülü açık olmalı."
    }
}

private struct NotificationHistoryRow: View {
    private static let iconSize: CGFloat = 22

    let entry: NotificationHistoryEntry
    let isExpanded: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggle) { summary }
                .buttonStyle(.plain)
            if isExpanded { details }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(isExpanded ? 0.8 : 0.4), in: .rect(cornerRadius: 8))
    }

    private var summary: some View {
        HStack(spacing: 8) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if !isExpanded { preview }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if entry.appName != entry.title {
                Text(entry.appName)
                    .lineLimit(1)
            }
            Text(entry.date, format: Self.timeFormat(for: entry.date))
                .monospacedDigit()
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .contentShape(.rect)
    }

    @ViewBuilder
    private var preview: some View {
        if entry.isContentHidden {
            Label("İçerik gizlendi", systemImage: "eye.slash")
                .font(.system(size: 11).italic())
        } else if let text = entry.text {
            Text(text.replacing("\n", with: " "))
                .font(.system(size: 11))
                .lineLimit(1)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entry.isContentHidden {
                Text("Bu uygulamanın içeriği gizli olduğu için metin saklanmadı.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if let text = entry.text {
                Text(text)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                if entry.canOpen { Button("Aç", action: onOpen) }
                Button("Sil", role: .destructive, action: onDelete)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let image = AppIconResolver.shared.icon(bundleID: entry.bundleID, appName: entry.appName) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: Self.iconSize, height: Self.iconSize)
        } else {
            Image(systemName: "bell")
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
    }

    /// Time alone for today, day and time for older entries.
    private static func timeFormat(for date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute()
            : .dateTime.day().month(.abbreviated).hour().minute()
    }
}
