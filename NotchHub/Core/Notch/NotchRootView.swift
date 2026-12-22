import Foundation
import SwiftUI

struct NotchRootView: View {
    let model: NotchViewModel
    let alerts: NotchAlertCenter
    let displayID: CGDirectDisplayID
    @Environment(\.colorScheme) private var systemColorScheme

    private typealias Presentation = NotchPresentation

    private static let topRadius: [Presentation: CGFloat] = [
        .collapsed: 6, .hud: 6, .alert: 12, .expanded: 14, .cameraMirror: 12,
    ]
    private static let bottomRadius: [Presentation: CGFloat] = [
        .collapsed: 10, .hud: 10, .alert: 22, .expanded: 26, .cameraMirror: 24,
    ]
    private static let morphAnimation = Animation.spring(response: 0.42, dampingFraction: 0.72)
    /// The leading axis of the morph; the other axis follows a beat later.
    private static let morphLeadAnimation = Animation.spring(response: 0.38, dampingFraction: 0.78)
    private static let morphFollowAnimation = Animation.spring(response: 0.42, dampingFraction: 0.74)
    private static let morphStagger: Duration = .milliseconds(70)
    private static let reducedMotionAnimation = Animation.easeInOut(duration: 0.2)
    private static let contentPadding: CGFloat = 20
    private static let alertContentInset: CGFloat = 16
    private static let alertWingGap: CGFloat = 10
    private static let shadowRadius: CGFloat = 18
    private static let shadowOffset: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rendered shape size; trails `shapeSize` so width and height can morph one after the other.
    @State private var morphSize: CGSize?
    @State private var morphFollowTask: Task<Void, Never>?

    private var presentation: Presentation {
        .resolve(
            isCameraMirrorShown: model.services.cameraMirror.service.isShown(on: displayID),
            isExpanded: model.isExpanded,
            hasAlert: alerts.current != nil,
            hasHUD: model.services.hud.center.current != nil
        )
    }

    private var currentAlertRect: CGRect {
        alerts.isExpanded ? model.geometry.expandedAlertRect : model.geometry.alertRect
    }

    private var topRadius: CGFloat { Self.topRadius[presentation] ?? 6 }
    private var bottomRadius: CGFloat { Self.bottomRadius[presentation] ?? 10 }

    private var shapeSize: CGSize {
        let geometry = model.geometry
        switch presentation {
        case .expanded:
            return geometry.expandedRect.size
        case .alert:
            return currentAlertRect.size
        case .cameraMirror:
            return geometry.cameraMirrorRect.size
        case .collapsed, .hud:
            // The HUD floats as its own capsule below; the notch itself keeps its collapsed shape.
            let collapsed = geometry.collapsedRect(wingWidth: model.wingWidth)
            return CGSize(width: collapsed.width + topRadius * 2, height: collapsed.height)
        }
    }

    /// Alerts, the HUD and the mirror are part of the notch, so they stay black and dark in both themes.
    private var contentColorScheme: ColorScheme {
        let isNotchOverlay = presentation == .alert || presentation == .hud || presentation == .cameraMirror
        if isNotchOverlay || model.settings.theme == .dark { return .dark }
        return systemColorScheme
    }

    /// Collapsed state and alerts stay black to match the hardware notch.
    private var fillColor: Color {
        guard presentation == .expanded, contentColorScheme == .light else { return .black }
        return Color(white: 0.96)
    }

    var body: some View {
        let size = morphSize ?? shapeSize
        ZStack(alignment: .top) {
            NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
                .fill(fillColor)
                .shadow(
                    color: .black.opacity(presentation == .collapsed ? 0 : 0.45),
                    radius: Self.shadowRadius,
                    y: Self.shadowOffset
                )
                .background(alignment: .bottom) { alertBackdrop }
                .overlay(alignment: .top) { alertHairline }

            // Content is laid out at its final size; clip it to the morphing shape so nothing
            // (e.g. the alert countdown bar) pokes out while width and height animate in turn.
            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(NotchShape(topRadius: topRadius, bottomRadius: bottomRadius))
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .top) { hudPill }
        .overlay(alignment: .top) { trackTitlePill }
        .attentionShake(trigger: ShakeTrigger(
            count: model.attentionCount,
            alertID: reduceMotion ? nil : alerts.current?.id
        ))
        .environment(\.colorScheme, contentColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? Self.reducedMotionAnimation : Self.morphAnimation, value: presentation)
        .animation(Self.morphAnimation, value: model.wingWidth)
        .onAppear { morphSize = shapeSize }
        .onChange(of: shapeSize) { oldSize, newSize in
            morph(from: oldSize, to: newSize)
        }
    }

    /// Grows width first then height, and shrinks height first then width, like the Dynamic Island.
    private func morph(from oldSize: CGSize, to newSize: CGSize) {
        morphFollowTask?.cancel()
        guard !reduceMotion else {
            withAnimation(Self.reducedMotionAnimation) { morphSize = newSize }
            return
        }
        let current = morphSize ?? oldSize
        let isGrowing = newSize.height >= current.height
        let intermediate = isGrowing
            ? CGSize(width: newSize.width, height: current.height)
            : CGSize(width: current.width, height: newSize.height)
        withAnimation(Self.morphLeadAnimation) { morphSize = intermediate }
        // A separate update a beat later; the springs retarget smoothly instead of restarting.
        morphFollowTask = Task { @MainActor in
            try? await Task.sleep(for: Self.morphStagger)
            guard !Task.isCancelled else { return }
            withAnimation(Self.morphFollowAnimation) { morphSize = newSize }
        }
    }

    @ViewBuilder
    private var content: some View {
        let notchHeight = model.geometry.notchSize.height
        switch presentation {
        case .expanded:
            NotchContentView(model: model)
                .padding(.horizontal, topRadius + Self.contentPadding)
                .padding(.bottom, 18)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
        case .alert:
            if let alert = alerts.current {
                let alertSize = currentAlertRect.size
                NotchAlertView(alert: alert, center: alerts, layout: alertLayout(notchHeight: notchHeight)) {
                    openModule(for: alert)
                }
                .id(alert.id)
                // Fixed to the final size so the morph never re-lays out the content.
                .frame(width: alertSize.width, height: alertSize.height)
                .transition(.alertContent(reduceMotion: reduceMotion))
            }
        case .cameraMirror:
            CameraMirrorView(service: model.services.cameraMirror.service, notchHeight: notchHeight)
                .frame(width: model.geometry.cameraMirrorRect.width, height: model.geometry.cameraMirrorRect.height)
                .transition(.alertContent(reduceMotion: reduceMotion))
        case .collapsed, .hud:
            CompactWingsView(model: model)
                .padding(.horizontal, topRadius)
                .transition(.opacity)
        }
    }

    private var hudLayout: NotchHUDView.Layout {
        NotchHUDView.Layout(pillSize: model.geometry.hudBarRect.size)
    }

    /// The level capsule hanging under the notch; it grows out of the notch's bottom edge.
    @ViewBuilder
    private var hudPill: some View {
        if presentation == .hud, let reading = model.services.hud.center.current {
            NotchHUDHost(hud: model.services.hud, media: model.services.media, reading: reading, layout: hudLayout)
                .padding(.top, model.geometry.notchSize.height + NotchGeometry.hudPillGap)
                .environment(\.colorScheme, .dark)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .scale(scale: 0.6, anchor: .top).combined(with: .opacity)
                )
        }
    }

    /// Names the track while the pointer is on the collapsed media controls, so a skip needs no alert.
    private var trackTitlePill: some View {
        let isShown = presentation == .collapsed && model.showsMediaControls && model.isMediaControlsRevealed
        return ZStack {
            if isShown, let track = model.services.media.nowPlaying {
                TrackTitlePill(track: track)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, model.geometry.notchSize.height + NotchGeometry.hudPillGap)
                    .environment(\.colorScheme, .dark)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .scale(scale: 0.6, anchor: .top).combined(with: .opacity)
                    )
            }
        }
        .animation(reduceMotion ? Self.reducedMotionAnimation : Self.morphAnimation, value: isShown)
    }

    private func alertLayout(notchHeight: CGFloat) -> NotchAlertView.Layout {
        let sideInset = topRadius + Self.alertContentInset
        let wingSpace = (model.geometry.alertRect.width - model.geometry.notchSize.width) / 2
        return NotchAlertView.Layout(
            notchHeight: notchHeight,
            sideInset: sideInset,
            wingWidth: wingSpace - sideInset - Self.alertWingGap,
            barInset: bottomRadius - Self.alertContentInset
        )
    }

    @ViewBuilder
    private var alertBackdrop: some View {
        if presentation == .alert, let alert = alerts.current {
            ZStack(alignment: .bottom) {
                AlertGlow(style: alert.style, topRadius: topRadius, bottomRadius: bottomRadius)
                AlertStackHint(queuedCount: alerts.queue.count, cornerRadius: bottomRadius)
                    .padding(.horizontal, topRadius)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var alertHairline: some View {
        if presentation == .alert, let alert = alerts.current {
            ZStack {
                AlertAmbientWash(
                    style: alert.style,
                    topRadius: topRadius,
                    bottomRadius: bottomRadius,
                    notchHeight: model.geometry.notchSize.height
                )
                AlertHairline(style: alert.style, topRadius: topRadius, bottomRadius: bottomRadius)
            }
            .id(alert.id)
            .transition(.opacity)
        }
    }

    private func openModule(for alert: NotchAlert) {
        alerts.dismiss()
        if let module = alert.module {
            model.onOpenModule?(module)
        }
    }
}

/// Shakes when the panel asks for attention or a new alert arrives.
private struct ShakeTrigger: Equatable {
    let count: Int
    let alertID: UUID?
}

private struct AttentionShake: ViewModifier {
    let trigger: ShakeTrigger

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { view, offset in
            view.offset(x: offset)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-9, duration: 0.07)
                CubicKeyframe(8, duration: 0.08)
                CubicKeyframe(-6, duration: 0.08)
                CubicKeyframe(4, duration: 0.08)
                CubicKeyframe(0, duration: 0.1)
            }
        }
    }
}

extension View {
    fileprivate func attentionShake(trigger: ShakeTrigger) -> some View {
        modifier(AttentionShake(trigger: trigger))
    }
}
