// ConcreteLeaguePushSheet.swift
// Push notification permission bottom sheet

import SwiftUI
import UserNotifications

struct ConcreteLeaguePushSheet: View {

    let onClose: () -> Void
    var isSettingsMode: Bool = false
    @State private var isRequesting = false

    private var title: String {
        isSettingsMode ? "You're Missing Out!" : "Stay Updated"
    }

    var body: some View {
        ConcreteLeagueBottomSheet(onClose: onClose) {
            VStack(spacing: 20) {
                ConcreteLeagueSheetIcon(
                    isSettingsMode ? "bell.and.waves.left.and.right.fill" : "bell.badge.fill",
                    color: isSettingsMode ? Color.orange : ConcreteLeagueAppTheme.Colors.accent
                )
                ConcreteLeagueSheetTitle(text: title)
                ConcreteLeagueSheetSubtitle(text: isSettingsMode
                    ? "Turn on notifications to get exclusive deals, bonus rewards, and important updates."
                    : "Enable notifications to receive important updates, exclusive offers, and personalized content.")

                VStack(alignment: .leading, spacing: 12) {
                    if isSettingsMode {
                        ConcreteLeagueBenefitItem(icon: "flame.fill", text: "Don't miss limited-time bonuses")
                        ConcreteLeagueBenefitItem(icon: "star.fill", text: "Be the first to know about new features")
                        ConcreteLeagueBenefitItem(icon: "lock.open.fill", text: "Unlock exclusive rewards")
                    } else {
                        ConcreteLeagueBenefitItem(icon: "gift.fill", text: "Exclusive rewards & offers")
                        ConcreteLeagueBenefitItem(icon: "bolt.fill", text: "Real-time updates")
                        ConcreteLeagueBenefitItem(icon: "heart.fill", text: "Personalized content")
                    }
                }
                .padding(.vertical, 8)

                VStack(spacing: 8) {
                    if isSettingsMode {
                        ConcreteLeagueSheetPrimaryButton("Open Settings", icon: "gear") { openSettings() }
                    } else {
                        ConcreteLeagueSheetPrimaryButton(
                            isRequesting ? "Enabling..." : "Enable Notifications",
                            icon: "bell.fill"
                        ) { requestPermission() }
                        .disabled(isRequesting)
                    }
                    ConcreteLeagueSheetSecondaryButton("Maybe Later") {
                        ConcreteLeagueLocalStorage.shared.pushResult = "skipped"
                        sendEvent(.pushPromptDeclined, props: ["reason": "user_skipped", "mode": isSettingsMode ? "settings" : "first"])
                        onClose()
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private func requestPermission() {
        isRequesting = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
            DispatchQueue.main.async {
                isRequesting = false
                if granted {
                    ConcreteLeagueLocalStorage.shared.pushResult = "accepted"
                    sendEvent(.pushPromptAccepted)
                    UIApplication.shared.registerForRemoteNotifications()
                } else {
                    ConcreteLeagueLocalStorage.shared.pushResult = "denied"
                    sendEvent(.pushPromptDeclined, props: ["reason": "system_denied"])
                }
                ConcreteLeagueAppRouter.shared.handlePushPermissionResult(granted: granted)
                onClose()
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        sendEvent(.pushPromptAccepted, props: ["via": "settings"])
        onClose()
    }

    private func sendEvent(_ event: ConcreteLeagueEventRequest.ConcreteLeagueStandardEvent, props: [String: Any]? = nil) {
        Task { await ConcreteLeagueAppRouter.shared.trackEvent(event, properties: props) }
    }
}

private struct ConcreteLeagueBenefitItem: View {
    let icon: String; let text: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(red: 0.42, green: 0.85, blue: 0.56))
                .frame(width: 20)
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
            Spacer()
        }
    }
}
