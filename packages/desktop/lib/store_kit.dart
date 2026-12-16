// The App Store's in-app purchase on iPhone and iPad
// (ios/Runner/Store.swift), for the App Store build only (features.dart's
// appStore; in_app_purchase.dart decides). Elsewhere nothing calls it, and in
// a browser store_kit_web.dart stands in.
import 'dart:async';
import 'dart:convert';

import 'package:objective_c/objective_c.dart' as objc;

import 'runner_ios.g.dart' as ios;

/// How buying went: [bought] carries the transaction the App Store signed.
enum StoreOutcome { bought, cancelled, pending, failed }

/// Each of [ids] the App Store sells, with its price as the listener's
/// storefront shows it ("$5.99", "5,99 €"); null when it couldn't say.
Future<Map<String, String>?> storePrices(Iterable<String> ids) {
  final answer = Completer<Map<String, String>?>();
  ios.LJStore.productsWithIds(
    objc.NSString(ids.join(',')),
    onAnswer: ios.ObjCBlock_ffiVoid_NSString$1.listener((json) {
      if (answer.isCompleted) return;
      final products = json == null ? null : jsonDecode(json.toDartString()) as List<Object?>;
      answer.complete(products == null
        ? null
        : {
            for (final product in products.cast<Map<String, Object?>>())
              product['id']! as String: product['displayPrice']! as String,
          });
    }, keepIsolateAlive: false),
  );
  return answer.future;
}

/// Buys [productId] for the Listenjar account [accountId]: the outcome, and
/// the signed transaction once it's bought.
Future<(StoreOutcome, String?)> storeBuy(String productId, String accountId) {
  final answer = Completer<(StoreOutcome, String?)>();
  ios.LJStore.buyWithProductId(
    objc.NSString(productId),
    account: objc.NSString(accountId),
    onAnswer: ios.ObjCBlock_ffiVoid_NSString_NSInteger.listener((jws, outcome) {
      if (answer.isCompleted) return;
      final how = outcome >= 0 && outcome < StoreOutcome.values.length ? StoreOutcome.values[outcome] : StoreOutcome.failed;
      answer.complete((how == StoreOutcome.bought && jws == null ? StoreOutcome.failed : how, jws?.toDartString()));
    }, keepIsolateAlive: false),
  );
  return answer.future;
}

/// The subscriptions the listener's Apple Account has, as signed
/// transactions; with [sync], after asking the App Store again (Restore
/// Purchases). `failed` when that didn't go through.
Future<({List<String> signed, bool failed})> storeEntitlements({bool sync = false}) {
  final answer = Completer<({List<String> signed, bool failed})>();
  ios.LJStore.entitlementsWithSync(
    sync,
    onAnswer: ios.ObjCBlock_ffiVoid_NSString_bool.listener((json, failed) {
      if (answer.isCompleted) return;
      final signed = json == null ? const <String>[] : (jsonDecode(json.toDartString()) as List<Object?>).cast<String>();
      answer.complete((signed: signed, failed: failed || json == null));
    }, keepIsolateAlive: false),
  );
  return answer.future;
}

/// Hands [onTransaction] each signed transaction that comes while the app
/// runs (renewals, Ask to Buy approved, a purchase on another device), until
/// [storeStopListening].
void storeListen(void Function(String signed) onTransaction) => ios.LJStore.listenOnTransaction(
  ios.ObjCBlock_ffiVoid_NSString.listener((jws) => onTransaction(jws.toDartString()), keepIsolateAlive: false),
);

void storeStopListening() => ios.LJStore.stopListening();

/// The listener's App Store country, ISO 3166-1 alpha-3 ("USA"); null when
/// the App Store couldn't say.
Future<String?> storeCountry() {
  final answer = Completer<String?>();
  ios.LJStore.storefrontOnAnswer(
    ios.ObjCBlock_ffiVoid_NSString$1.listener((country) {
      if (!answer.isCompleted) answer.complete(country?.toDartString());
    }, keepIsolateAlive: false),
  );
  return answer.future;
}

/// Apple's sheet of the app's subscriptions; whether it opened, once closed.
Future<bool> storeManageSubscriptions() {
  final answer = Completer<bool>();
  ios.LJStore.manageSubscriptionsOnDone(
    ios.ObjCBlock_ffiVoid_bool.listener((opened) {
      if (!answer.isCompleted) answer.complete(opened);
    }, keepIsolateAlive: false),
  );
  return answer.future;
}

/// Asks the App Store for its rating prompt, which it shows as it decides.
void storeRequestReview() => ios.LJStore.requestReview();
