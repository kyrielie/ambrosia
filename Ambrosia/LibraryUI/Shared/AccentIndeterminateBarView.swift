// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Indeterminate horizontal progress bar for AppKit toolbars that tracks
/// `ThemePaletteStore.shared.appAccentPalette` (and OS accent changes when `.default`).
@MainActor
final class AccentIndeterminateBarView: NSView {
    private let thumbLayer = CALayer()
    private var isAnimating = false
    private let observerBag = AppKitObserverBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        thumbLayer.cornerRadius = 2
        layer?.addSublayer(thumbLayer)
        updateAccentColor()

        for name in [Notification.Name.appAccentDidChange, NSColor.systemColorsDidChangeNotification] {
            observerBag.addObserver(forName: name) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateAccentColor()
                }
            }
        }
    }

    override func layout() {
        super.layout()
        let barHeight = max(3, bounds.height)
        layer?.cornerRadius = barHeight / 2
        thumbLayer.cornerRadius = barHeight / 2
        if isAnimating {
            restartAnimation()
        } else {
            thumbLayer.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.35, height: barHeight)
        }
    }

    func startAnimation(_ sender: Any?) {
        guard !isAnimating else { return }
        isAnimating = true
        restartAnimation()
    }

    func stopAnimation(_ sender: Any?) {
        isAnimating = false
        thumbLayer.removeAnimation(forKey: "slide")
    }

    private func updateAccentColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        thumbLayer.backgroundColor = ThemePaletteStore.shared.resolvedNSAccentColor(isDark: isDark).cgColor
    }

    private func restartAnimation() {
        thumbLayer.removeAnimation(forKey: "slide")
        let width = bounds.width > 0 ? bounds.width : 120
        let height = bounds.height > 0 ? bounds.height : 4
        let thumbWidth = width * 0.35
        thumbLayer.frame = CGRect(x: -thumbWidth, y: 0, width: thumbWidth, height: height)

        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -thumbWidth / 2
        anim.toValue = width + thumbWidth / 2
        anim.duration = 1.0
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        thumbLayer.add(anim, forKey: "slide")
    }
}
