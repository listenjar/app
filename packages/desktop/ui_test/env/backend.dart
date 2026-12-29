// What UI tests ask e2eenv (the listenjar monorepo's packages/e2eenv) of
// Listenjar's backend: the real one (apps/backend there), one of each test's
// own with a database of its own, for as long as the test holds the request
// that asked for it. What a test needs there before its app starts is made in
// that database or through the backend's API (e2eenv's seed.ts), under the
// backend's port.
import 'package:desktop/backend/models.dart';

/// Where a test asks for its backend: answered one line, `{"port": …}`, on a
/// response that stays open until the test is done with it.
const backendsPath = '/backends';

/// Where tests make accounts on the backend at [port]: a [TestAccount],
/// answered with [MadeAccount], or 409 when its email is taken.
String accountsPath(int port) => '$backendsPath/$port/accounts';

/// Where tests read the installs the calls of the account `email` came from.
String installsPath(int port) => '$backendsPath/$port/installs';
String pushesPath(int port) => '$backendsPath/$port/pushes';

/// Where another device's audio of the video `sourceUrl` lands (PUT), and
/// where tests ask for the address of what was uploaded (GET, `{"url": …}`).
String audioPath(int port) => '$backendsPath/$port/audio';

/// An account: without a [password] it has none. Its [feeds] are made as the
/// app makes them, in the Cloud: only what a new feed says of each is used.
typedef TestAccount = ({String email, String? password, Plan plan, int? storageLimitBytes, List<Feed> feeds, List<Passkey> passkeys});

Map<String, Object?> encodeAccount(TestAccount account) => {
  'email': account.email,
  'password': ?account.password,
  'plan': account.plan.value,
  'storageLimitBytes': ?account.storageLimitBytes,
  'feeds': [
    for (final f in account.feeds)
      {'title': f.title, 'source': ?f.source?.toJson(), 'inCloud': true, 'latest': ?f.latest},
  ],
  'passkeys': [for (final p in account.passkeys) p.toJson()],
};

/// What was made: the user's id, and each feed as the backend has it.
typedef MadeAccount = ({String userId, List<Feed> feeds});

MadeAccount decodeAccount(Object? json) {
  final {'user': user as Map<String, Object?>, 'feeds': feeds as List<Object?>} = json as Map<String, Object?>;
  return (userId: user['id']! as String, feeds: [for (final f in feeds) Feed.fromJson(f)]);
}
