// In a browser there's no App Store: in_app_purchase.dart never calls these
// there (store_kit.dart is the App Store's).
enum StoreOutcome { bought, cancelled, pending, failed }

Future<Map<String, String>?> storePrices(Iterable<String> ids) async => null;

Future<(StoreOutcome, String?)> storeBuy(String productId, String accountId) async => (StoreOutcome.failed, null);

Future<({List<String> signed, bool failed})> storeEntitlements({bool sync = false}) async =>
  (signed: const <String>[], failed: true);

void storeListen(void Function(String signed) onTransaction) {}

void storeStopListening() {}

Future<String?> storeCountry() async => null;

Future<bool> storeManageSubscriptions() async => false;

void storeRequestReview() {}
