// ConcreteLeagueSettingsView.swift
// In-app settings sheet (#1, opt-in via security.privacy_in_settings).
//
// A small, conventional settings surface: a "Privacy Policy" row that
// opens ``ConcreteLeagueAppConfig.privacyURL`` in ``ConcreteLeaguePrivacyWebView``, plus an app
// version row. Presented from the gear affordance the ConcreteLeagueFlow overlay
// layer renders over native content (see ``ConcreteLeagueModifier``).

import SwiftUI

struct ConcreteLeagueSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let url = ConcreteLeagueAppConfig.privacyURL {
                        NavigationLink {
                            ConcreteLeaguePrivacyWebView(url: url)
                                .ignoresSafeArea(edges: .bottom)
                                .navigationTitle("Privacy Policy")
                                .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            Label("Privacy Policy", systemImage: "lock.shield")
                        }
                    }
                } header: {
                    Text("Legal")
                }

                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(ConcreteLeagueDeviceHelper.shared.appVersion)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
