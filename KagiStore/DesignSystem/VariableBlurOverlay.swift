// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

/// Material blur that fades across one edge instead of ending at a hard surface boundary.
struct VariableBlurOverlay: UIViewRepresentable {
    enum Edge: Equatable {
        case top
        case bottom
        case leading
        case trailing
    }

    var edge: Edge = .top
    var intensity: CGFloat = 0.8
    var style: UIBlurEffect.Style = .systemUltraThinMaterial

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeUIView(context: Context) -> UIView {
        VariableBlurHostView()
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let hostView = view as? VariableBlurHostView else { return }
        hostView.configure(
            edge: edge,
            intensity: intensity,
            style: style,
            isEnabled: !reduceTransparency && contrast != .increased
        )
    }
}

private final class VariableBlurHostView: UIView {
    private let effectView = UIVisualEffectView()
    private let gradientMask = CAGradientLayer()
    private var edge: VariableBlurOverlay.Edge = .top
    private var intensity: CGFloat = 0.8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        effectView.isUserInteractionEnabled = false
        addSubview(effectView)
        layer.mask = gradientMask
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        effectView.isUserInteractionEnabled = false
        addSubview(effectView)
        layer.mask = gradientMask
    }

    func configure(
        edge: VariableBlurOverlay.Edge,
        intensity: CGFloat,
        style: UIBlurEffect.Style,
        isEnabled: Bool
    ) {
        self.edge = edge
        self.intensity = min(1, max(0, intensity))
        effectView.effect = isEnabled ? UIBlurEffect(style: style) : nil
        effectView.contentView.backgroundColor = isEnabled ? .clear : .secondarySystemBackground
        gradientMask.isHidden = !isEnabled
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        gradientMask.frame = bounds
        gradientMask.colors = [maskStartColor, maskEndColor]
        gradientMask.locations = [0, 1]
        (gradientMask.startPoint, gradientMask.endPoint) = maskPoints
    }

    private var maskStartColor: CGColor {
        UIColor.black.withAlphaComponent(edge == .top || edge == .leading ? 0 : intensity).cgColor
    }

    private var maskEndColor: CGColor {
        UIColor.black.withAlphaComponent(edge == .top || edge == .leading ? intensity : 0).cgColor
    }

    private var maskPoints: (CGPoint, CGPoint) {
        switch edge {
        case .top: (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        case .bottom: (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        case .leading: (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        case .trailing: (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        }
    }
}
