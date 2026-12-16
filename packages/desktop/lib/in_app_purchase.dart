// Plans bought through the App Store, in the App Store build of the iPhone
// and iPad app (features.dart's appStore): their prices in the listener's
// own currency, buying one for their Listenjar account, Restore Purchases,
// and handing the API every transaction the App Store signed
// (POST /me/app-store/transactions), whose answer is the listener with their
// plan. Each purchase names the account it is for (its appAccountToken), so
// it unlocks that account on every platform. Off the App Store build, plans
// are bought through Stripe as everywhere else (plans.dart). The App Store
// build also asks for a rating, now and then.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'account.dart';
import 'backend/api.dart';
import 'features.dart';
import 'os.dart';
import 'pricing/catalog.dart' as pricing;
import 'store_kit.dart' if (dart.library.js_interop) 'store_kit_web.dart';

final _log = Logger('in_app_purchase');

/// Whether plans are bought through in-app purchase here.
bool get inAppPurchase => appStore && Platform.isIOS;

/// What buying a plan came to.
enum Bought {
  /// It's the listener's: their plan shows it.
  done,
  cancelled,

  /// Someone has to approve it first (Ask to Buy): it comes by itself after.
  waiting,

  /// It belongs to another Listenjar account.
  otherAccount,
  failed,
}

/// What Restore Purchases came to.
enum Restored { restored, nothing, otherAccount, failed }

/// The App Store's side of plans, while [inAppPurchase]: [InAppPurchases.of]
/// once [InAppPurchases.start] has run.
final class InAppPurchases extends ChangeNotifier {
  InAppPurchases._(this._account);

  static InAppPurchases? _instance;

  /// The one there is, on the App Store build; null elsewhere.
  static InAppPurchases? get instance => _instance;

  /// Starts listening for transactions and handing the signed-in listener's
  /// to the API, on the App Store build; nothing elsewhere.
  static void start(Account account) {
    if (!inAppPurchase || _instance != null) return;
    _instance = InAppPurchases._(account).._start();
  }

  final Account _account;

  /// Each plan price's App Store price, by its lookup key (the product id),
  /// as the listener's storefront shows it; null until the App Store says.
  Map<String, String>? prices;

  /// The App Store couldn't say the prices: [loadPrices] asks again.
  bool pricesFailed = false;

  /// The listener's App Store country, ISO 3166-1 alpha-3; null until it's
  /// known.
  String? country;

  /// Whether the listener's App Store is the US one, where paying on
  /// listenjar.com may sit beside in-app purchase.
  bool get unitedStates => country == 'USA';

  /// Every plan price's product id.
  static final _productIds = [
    for (final plan in pricing.plans)
      for (final price in plan.prices) price.lookupKey,
  ];

  /// The account the App Store's purchases were last handed over for.
  String? _handedOverFor;

  void _start() {
    storeListen((signed) => unawaited(_handOver([signed])));
    unawaited(loadPrices());
    unawaited(storeCountry().then((found) {
      country = found;
      notifyListeners();
    }));
    _account.addListener(_accountChanged);
    _accountChanged();
  }

  /// Once someone signs in, the purchases their Apple Account has go to the
  /// API, which gives each to the account it was bought for: a purchase the
  /// API missed counts now.
  void _accountChanged() {
    final id = _account.user?.id;
    if (id == null || _account.restoring || id == _handedOverFor) return;
    _handedOverFor = id;
    unawaited(storeEntitlements().then((found) => _handOver(found.signed)));
  }

  /// Asks the App Store for the prices again, if it hasn't said them.
  Future<void> loadPrices() async {
    if (prices != null) return;
    pricesFailed = false;
    notifyListeners();
    final found = await storePrices(_productIds);
    // None sold is the App Store not knowing the plans yet, as much as not
    // answering.
    prices = found == null || found.isEmpty ? null : found;
    pricesFailed = prices == null;
    notifyListeners();
  }

  /// The App Store price of [price], as the listener's storefront shows it.
  String? priceOf(pricing.PlanPrice price) => prices?[price.lookupKey];

  /// Buys [price] for the signed-in listener.
  Future<Bought> buy(pricing.PlanPrice price) async {
    final user = _account.user;
    if (user == null) return Bought.failed;
    final (outcome, signed) = await storeBuy(price.lookupKey, user.id);
    return switch (outcome) {
      StoreOutcome.bought => switch (await _claim(signed!)) {
        _Claim.taken => Bought.done,
        _Claim.otherAccount => Bought.otherAccount,
        _Claim.failed => Bought.failed,
      },
      StoreOutcome.cancelled => Bought.cancelled,
      StoreOutcome.pending => Bought.waiting,
      StoreOutcome.failed => Bought.failed,
    };
  }

  /// Restore Purchases: asks the App Store for what the listener's Apple
  /// Account has, which may ask them to sign in to it, and hands it over.
  Future<Restored> restore() async {
    final found = await storeEntitlements(sync: true);
    if (found.signed.isEmpty) return found.failed ? Restored.failed : Restored.nothing;
    final claims = await _handOver(found.signed);
    if (claims.contains(_Claim.taken)) return Restored.restored;
    if (claims.contains(_Claim.otherAccount)) return Restored.otherAccount;
    return Restored.failed;
  }

  /// Apple's own sheet of the listener's subscriptions, to change or cancel
  /// an App Store plan; whether it opened.
  Future<bool> manage() => storeManageSubscriptions();

  var _playedToEnd = 0;

  /// An episode played to its end: the third in a run of the app asks the
  /// App Store for its rating prompt, which it shows at most a few times a
  /// year, as it decides.
  void playedToEnd() {
    if (++_playedToEnd == 3) storeRequestReview();
  }

  Future<List<_Claim>> _handOver(List<String> signed) async => [for (final one in signed) await _claim(one)];

  /// Hands the API one signed transaction; the listener it answers with
  /// shows their plan.
  Future<_Claim> _claim(String signed) async {
    if (_account.user == null) return _Claim.failed;
    try {
      final user = await _account.api
        .claimAppStoreTransaction(body: AppStoreTransaction(signedTransaction: signed))
        .asCancellable(_account.timeout());
      _account.take(user);
      return _Claim.taken;
    } on ApiStatusException catch (e) {
      _log.info('The API refused an App Store transaction: ${e.statusCode}');
      return e.statusCode == 409 ? _Claim.otherAccount : _Claim.failed;
    } catch (e) {
      _log.info('Couldn’t hand over an App Store transaction', e);
      return _Claim.failed;
    }
  }
}

enum _Claim { taken, otherAccount, failed }
