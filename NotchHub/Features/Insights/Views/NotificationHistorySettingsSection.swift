import SwiftUI

/// Switch for the "Bildirimler" tab's history; turning it off erases what was kept.
struct NotificationHistorySettingsSection: View {
    @Bindable var history: NotificationHistoryStore

    var body: some View {
        Section("Bildirim geçmişi") {
            Toggle("Bildirim geçmişini sakla", isOn: $history.isEnabled)
            Button("Geçmişi temizle", role: .destructive) { history.clear() }
                .disabled(history.entries.isEmpty)
            Text("Çentikte gösterilen bildirimler bu Mac'te şifrelenmemiş bir dosyada 7 gün saklanır (en fazla 500). İçeriği gizli uygulamaların metni kaydedilmez. Kapatınca mevcut geçmiş silinir.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
