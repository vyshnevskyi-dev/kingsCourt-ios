import CryptoKit
import Foundation

#if canImport(FacebookCore) && canImport(AppTrackingTransparency)
import AppTrackingTransparency
import FacebookCore
#endif

extension ConcreteLeagueAppRouter {
    /// Call after the application's registration has succeeded.
    func trackCompletedRegistration(eventID: String) async {
        guard let key = conversionKey("complete_registration", eventID) else { return }
        logMetaConversion(key: key)
        await trackCustomEvent(name: "complete_registration", properties: ["event_id": key])
    }

    /// Call after the purchase has been verified, with its stable transaction identifier.
    func trackConfirmedPurchase(transactionID: String, amount: Decimal, currency: String) async {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        let code = currency.uppercased()
        guard value.isFinite, value > 0, Locale.commonISOCurrencyCodes.contains(code),
              let key = conversionKey("purchase", transactionID) else { return }
        logMetaConversion(key: key, purchase: (value, code))
        await trackCustomEvent(name: "purchase", properties: [
            "event_id": key,
            "amount": value,
            "currency": code
        ])
    }

    private func conversionKey(_ name: String, _ id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return SHA256.hash(data: Data("\(name):\(trimmed)".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func logMetaConversion(key: String, purchase: (amount: Double, currency: String)? = nil) {
        #if canImport(FacebookCore) && canImport(AppTrackingTransparency)
        guard Bundle.main.object(forInfoDictionaryKey: "NativeMetaConversionEventsEnabled") as? Bool == true,
              ATTrackingManager.trackingAuthorizationStatus == .authorized else { return }

        let storageKey = "nativeMeta.recentConversionIDs"
        let defaults = UserDefaults.standard
        var recent = defaults.stringArray(forKey: storageKey) ?? []
        guard !recent.contains(key) else { return }

        // Idempotent if the host retries the same completed action after relaunch.
        recent.append(key)
        defaults.set(Array(recent.suffix(512)), forKey: storageKey)

        if let purchase {
            FacebookCore.AppEvents.shared.logPurchase(amount: purchase.amount, currency: purchase.currency)
        } else {
            FacebookCore.AppEvents.shared.logEvent(.completedRegistration)
        }
        #endif
    }
}
