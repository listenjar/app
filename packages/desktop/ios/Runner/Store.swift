import StoreKit
import UIKit

/// The App Store's in-app purchase (StoreKit 2), for lib/store_kit.dart, which
/// calls this through the FFIgen bindings in lib/runner_ios.g.dart
/// (tool/ffigen.dart regenerates them from this file). Only the App Store
/// build uses it (features.dart's appStore): plans' prices in the listener's
/// own currency, buying one for their Listenjar account, the purchases their
/// Apple Account holds, and Apple's own sheets to manage a subscription and
/// to rate the app.
///
/// Every transaction is handed to Dart as the JWS the App Store signed, which
/// the backend checks (apps/backend/src/app_store.ts), and is finished here
/// once StoreKit has verified it: the plans are subscriptions, which
/// `Transaction.currentEntitlements` lists whether finished or not, so a
/// purchase the backend missed is handed over again on the next start or
/// Restore Purchases.
///
/// Answers come on the main thread, as AppleSignIn.swift's do.
@objc(LJStore) public final class Store: NSObject {
  /// What `buy` answers besides the signed transaction.
  @objc public static let bought = 0
  @objc public static let cancelled = 1
  /// Waiting on someone else: Ask to Buy, or the bank.
  @objc public static let pending = 2
  @objc public static let failed = 3

  private static var updates: Task<Void, Never>?

  /// Each of `ids` (comma-separated) the App Store sells, as JSON: an array
  /// of `{"id", "displayPrice"}`, the price as the listener's storefront
  /// shows it. Nil when the App Store couldn't say.
  @objc public static func products(ids: String, onAnswer: @escaping (String?) -> Void) {
    Task {
      let found = try? await Product.products(for: ids.split(separator: ",").map(String.init))
      let json = found.flatMap { products in
        try? JSONSerialization.data(
          withJSONObject: products.map { ["id": $0.id, "displayPrice": $0.displayPrice] })
      }
      await MainActor.run { onAnswer(json.flatMap { String(data: $0, encoding: .utf8) }) }
    }
  }

  /// Buys `productId` for the Listenjar account `account` (its id, a UUID,
  /// which the App Store keeps as the purchase's appAccountToken).
  /// `onAnswer` hears, once, the signed transaction when it's `bought`, else
  /// none and why.
  @objc public static func buy(
    productId: String,
    account: String,
    onAnswer: @escaping (String?, Int) -> Void
  ) {
    Task { @MainActor in
      guard let token = UUID(uuidString: account),
        let product = try? await Product.products(for: [productId]).first
      else { return onAnswer(nil, failed) }
      do {
        let result: Product.PurchaseResult
        if let scene = activeScene() {
          result = try await product.purchase(confirmIn: scene, options: [.appAccountToken(token)])
        } else {
          result = try await product.purchase(options: [.appAccountToken(token)])
        }
        switch result {
        case .success(let verification):
          guard case .verified(let transaction) = verification else { return onAnswer(nil, failed) }
          await transaction.finish()
          onAnswer(verification.jwsRepresentation, bought)
        case .userCancelled:
          onAnswer(nil, cancelled)
        case .pending:
          onAnswer(nil, pending)
        @unknown default:
          onAnswer(nil, failed)
        }
      } catch {
        onAnswer(nil, failed)
      }
    }
  }

  /// The subscriptions the listener's Apple Account has now, as a JSON array
  /// of signed transactions; with `sync`, after asking the App Store for them
  /// again (Restore Purchases), which may ask them to sign in. `failed` when
  /// that sync didn't go through.
  @objc public static func entitlements(sync: Bool, onAnswer: @escaping (String?, Bool) -> Void) {
    Task {
      var failed = false
      if sync {
        do { try await AppStore.sync() } catch { failed = true }
      }
      var signed: [String] = []
      for await verification in Transaction.currentEntitlements {
        if case .verified = verification { signed.append(verification.jwsRepresentation) }
      }
      let json = (try? JSONSerialization.data(withJSONObject: signed)).flatMap {
        String(data: $0, encoding: .utf8)
      }
      await MainActor.run { onAnswer(json, failed) }
    }
  }

  /// Hands `onTransaction` each transaction that comes while the app runs:
  /// renewals, Ask to Buy approved, a purchase on another device. Until
  /// `stopListening`; listening again replaces it.
  @objc public static func listen(onTransaction: @escaping (String) -> Void) {
    updates?.cancel()
    updates = Task.detached {
      for await verification in Transaction.updates {
        guard case .verified(let transaction) = verification else { continue }
        await transaction.finish()
        await MainActor.run { onTransaction(verification.jwsRepresentation) }
      }
    }
  }

  @objc public static func stopListening() {
    updates?.cancel()
    updates = nil
  }

  /// The listener's App Store country, as ISO 3166-1 alpha-3 ("USA"); nil
  /// when the App Store couldn't say.
  @objc public static func storefront(onAnswer: @escaping (String?) -> Void) {
    Task {
      let country = await Storefront.current?.countryCode
      await MainActor.run { onAnswer(country) }
    }
  }

  /// Apple's sheet of the app's subscriptions, to change or cancel the plan.
  /// `onDone` hears whether it opened, once it's closed.
  @objc public static func manageSubscriptions(onDone: @escaping (Bool) -> Void) {
    Task { @MainActor in
      guard let scene = activeScene() else { return onDone(false) }
      do {
        try await AppStore.showManageSubscriptions(in: scene)
        onDone(true)
      } catch {
        onDone(false)
      }
    }
  }

  /// Asks the App Store to show its rating prompt, which it shows at most a
  /// few times a year, as it decides.
  @MainActor @objc public static func requestReview() {
    guard let scene = activeScene() else { return }
    AppStore.requestReview(in: scene)
  }

  @MainActor private static func activeScene() -> UIWindowScene? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
  }
}
