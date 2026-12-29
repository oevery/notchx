import AppKit
import SwiftUI

struct NowPlayingCompactView: View {
    let layout: IslandLayout
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var contentActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var manager = NowPlayingManager.shared

    var body: some View {
        if layout.shouldUseMinimalCompactLayout || layout.usesWideCompactLayout {
            Button { appState.activateIslandEntry(tapped: .nowPlaying) } label: {
                musicRow.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("compact-open-playback")
            .accessibilityLabel(L10n.text("Open playback page"))
            .accessibilityValue([manager.title, L10n.text(manager.isPlaying ? "Playing" : "Paused")]
                .filter { !$0.isEmpty }.joined(separator: ", "))
            .help(L10n.text("Open playback page"))
        }
    }

    @ViewBuilder private var musicRow: some View {
        if layout.shouldUseMinimalCompactLayout {
            CompactSideSlots(
                centerGapWidth: layout.compactMinimalCenterGapWidth,
                sideWidth: layout.compactSideSlotWidth,
                leading: AnyView(CompactSlot(kind: .artwork) { size in
                    PlaybackArtworkImage(image: manager.albumArt, size: size,
                                         cornerRadius: Constants.compactArtworkCornerRadius)
                }),
                trailing: AnyView(spectrum)
            )
        } else {
            HStack(spacing: 8) {
                PlaybackArtworkImage(image: manager.albumArt, size: 22, cornerRadius: 11)
                if !manager.title.isEmpty {
                    Text(manager.title)
                        .contentTransition(.opacity)
                        .animation(appState.contentSwapAnimation, value: manager.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IslandPalette.label)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                spectrum
            }
        }
    }

    private var spectrum: some View {
        CompactSlot(kind: .indicator) { _ in
            EqualizerBarsView(isPlaying: manager.isPlaying,
                              animates: contentActive && !reduceMotion && !appState.shouldReduceMotion,
                              barColor: manager.albumArtColor ?? .white)
                .frame(width: 16, height: 16)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Equalizer Bars Animation

final class CompactAudioSpectrumView: NSView {
    private static let barWidth: CGFloat = 2.5
    private static let barSpacing: CGFloat = 2
    private static let stillScales: [CGFloat] = [0.55, 1, 0.45, 0.8]
    private static let barCount = stillScales.count
    private static let pausedScales = Array(repeating: CGFloat(0.35), count: barCount)
    private static let barHeight: CGFloat = 14
    private var barLayers: [CAShapeLayer] = []
    private var barScales: [CGFloat] = []
    private var animationTimer: Timer?
    private var barColor: NSColor = .white

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupBars()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupBars()
    }

    deinit {
        animationTimer?.invalidate()
    }

    private func setupBars() {
        for _ in 0..<Self.barCount {
            let barLayer = CAShapeLayer()
            barLayer.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.barHeight)
            barLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            barLayer.fillColor = barColor.cgColor
            barLayer.backgroundColor = barColor.cgColor
            barLayer.allowsGroupOpacity = false
            barLayer.masksToBounds = true
            barLayer.path = NSBezierPath(
                roundedRect: barLayer.bounds,
                xRadius: Self.barWidth / 2,
                yRadius: Self.barWidth / 2
            ).cgPath

            barLayers.append(barLayer)
            barScales.append(1)
            layer?.addSublayer(barLayer)
        }
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = CGFloat(Self.barCount) * Self.barWidth + CGFloat(Self.barCount - 1) * Self.barSpacing
        let startX = bounds.midX - width / 2
        // Reposition without implicit motion or disturbing the scale animation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in barLayers.enumerated() {
            bar.position = CGPoint(x: startX + CGFloat(index) * (Self.barWidth + Self.barSpacing) + Self.barWidth / 2,
                                   y: bounds.midY)
        }
        CATransaction.commit()
    }

    func updateBarColor(_ color: NSColor) {
        guard color != barColor else { return }
        barColor = color
        for barLayer in barLayers {
            barLayer.fillColor = color.cgColor
            barLayer.backgroundColor = color.cgColor
        }
    }

    func setPlayback(isPlaying: Bool, animates: Bool) {
        if isPlaying && animates {
            startAnimating()
            return
        }

        let wasAnimating = animationTimer != nil
        let scales = isPlaying ? Self.stillScales : Self.pausedScales
        let cancelSettle = !animates && !isPlaying && barLayers.contains { $0.animation(forKey: "settle") != nil }
        guard wasAnimating || scales != barScales || cancelSettle else { return }
        animationTimer?.invalidate()
        animationTimer = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in barLayers.enumerated() {
            bar.removeAllAnimations()
            bar.transform = CATransform3DMakeScale(1, scales[index], 1)
            if wasAnimating && animates {
                let settle = CABasicAnimation(keyPath: "transform.scale.y")
                settle.fromValue = barScales[index]
                settle.toValue = scales[index]
                settle.duration = 0.15
                bar.add(settle, forKey: "settle")
            }
        }
        CATransaction.commit()
        barScales = scales
    }

    private func startAnimating() {
        guard animationTimer == nil else { return }
        for bar in barLayers { bar.removeAllAnimations() }

        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            self?.updateBars()
        }
        updateBars()
    }

    private func updateBars() {
        for (index, barLayer) in barLayers.enumerated() {
            let currentScale = barScales[index]
            let targetScale = CGFloat.random(in: 0.35...1.0)
            barScales[index] = targetScale

            let animation = CABasicAnimation(keyPath: "transform.scale.y")
            animation.fromValue = currentScale
            animation.toValue = targetScale
            animation.duration = 0.3
            animation.autoreverses = true
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false

            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 24, preferred: 24)

            barLayer.add(animation, forKey: "scaleY")
        }
    }
}

private struct EqualizerBarsView: NSViewRepresentable {
    let isPlaying: Bool
    let animates: Bool
    let barColor: NSColor

    func makeNSView(context: Context) -> CompactAudioSpectrumView {
        CompactAudioSpectrumView()
    }

    func updateNSView(_ nsView: CompactAudioSpectrumView, context: Context) {
        nsView.updateBarColor(barColor)
        nsView.setPlayback(isPlaying: isPlaying, animates: animates)
    }
}
