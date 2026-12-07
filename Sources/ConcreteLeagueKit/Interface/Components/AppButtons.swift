// AppButtons.swift
// Reusable button components

import SwiftUI

// MARK: - Primary Button

struct ConcreteLeaguePrimaryButton: View {

    let title: String
    let icon: String?
    let action: () -> Void

    @State private var isPressed = false

    init(_ title: String, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: {
            haptic()
            action()
        }) {
            HStack(spacing: ConcreteLeagueAppTheme.Spacing.xs) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                }
                Text(title)
                    .font(ConcreteLeagueAppTheme.Typography.headline)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, ConcreteLeagueAppTheme.Spacing.md)
            .padding(.horizontal, ConcreteLeagueAppTheme.Spacing.lg)
            .background(
                RoundedRectangle(cornerRadius: ConcreteLeagueAppTheme.Radius.large)
                    .fill(ConcreteLeagueAppTheme.Gradients.primary)
            )
            .scaleEffect(isPressed ? 0.97 : 1.0)
            .animation(ConcreteLeagueAppTheme.Animation.fast, value: isPressed)
        }
        .buttonStyle(PlainButtonStyle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }

    private func haptic() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }
}

// MARK: - Secondary Button

struct ConcreteLeagueSecondaryButton: View {

    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ConcreteLeagueAppTheme.Typography.subheadline)
                .foregroundColor(ConcreteLeagueAppTheme.Colors.textSecondary)
                .padding(.vertical, ConcreteLeagueAppTheme.Spacing.sm)
        }
    }
}

// MARK: - Circle Button

struct ConcreteLeagueCircleButton: View {

    let icon: String
    let size: CGFloat
    let action: () -> Void

    @State private var isPressed = false

    init(_ icon: String, size: CGFloat = 44, action: @escaping () -> Void) {
        self.icon = icon
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            action()
        }) {
            Image(systemName: icon)
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundColor(ConcreteLeagueAppTheme.Colors.textSecondary)
                .frame(width: size, height: size)
                .background(Circle().fill(ConcreteLeagueAppTheme.Colors.surface))
                .scaleEffect(isPressed ? 0.9 : 1.0)
                .animation(ConcreteLeagueAppTheme.Animation.fast, value: isPressed)
        }
        .buttonStyle(PlainButtonStyle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }
}

// MARK: - Destructive Button

struct ConcreteLeagueDestructiveButton: View {

    let title: String
    let icon: String?
    let action: () -> Void

    init(_ title: String, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: ConcreteLeagueAppTheme.Spacing.xs) {
                if let icon = icon {
                    Image(systemName: icon)
                }
                Text(title)
                    .font(ConcreteLeagueAppTheme.Typography.headline)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, ConcreteLeagueAppTheme.Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: ConcreteLeagueAppTheme.Radius.large)
                    .fill(ConcreteLeagueAppTheme.Colors.error)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Preview

