import SwiftUI

/// `Section("Menü Çubuğu")` for the settings Form.
struct MenuBarSettingsSection: View {
    @Bindable var container: MenuBarContainer
    let insights: Insights

    var body: some View {
        Section("Menü Çubuğu") {
            Toggle("Simgeleri kutuda topla", isOn: $container.isEnabled)
            Text("Menü çubuğuna bir ok ekler; solundaki simgeler gizlenir. Neyin gizleneceğini simgeleri ⌘ basılıyken ayracın soluna veya sağına sürükleyerek seç.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if container.isEnabled, !insights.isAccessibilityTrusted {
                LabeledContent("Simgeleri okumak ve açmak için Erişilebilirlik izni gerekir.") {
                    Button("Erişilebilirlik İzni Ver") { insights.requestAccessibilityAccess() }
                }
            }
            Toggle("Oka basınca simgeleri menü çubuğunda aç", isOn: $container.showsIconsInBar)
                .disabled(!container.isEnabled)
            Text("Gizli simgeler menü çubuğunda gerçek hâlleriyle açılır: değerleri canlıdır, tıklamalar doğrudan uygulamaya gider. İmleç çubuktan ayrılınca yeniden gizlenir. Sığmayanlar aşağı açılan kutuda listelenir. Kapalıyken tüm gizli simgeler kutuda görünür; macOS 27 gizli simgeleri çizmediği için kutudaki görüntüler son görüldükleri hâlde kalır.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Simgeleri çubuktaki gibi göster", isOn: $container.showsLiveIcons)
                .disabled(!container.isEnabled)
            if container.isEnabled, container.needsCaptureAccess {
                LabeledContent("Ekran Kaydı izni") {
                    HStack {
                        Button("İzin ver") { container.requestCaptureAccess() }
                        Button("Yeniden başlat") { AppRelauncher.relaunch() }
                    }
                }
            }
            Text("CPU/RAM değeri ve VPN işareti gibi canlı görünümler için Ekran Kaydı izni gerekir. Görüntüler simgeler menü çubuğunda göründüğünde alınır ve bu Mac'ten çıkmaz. İzin verdikten sonra NotchHub'ı yeniden aç.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
