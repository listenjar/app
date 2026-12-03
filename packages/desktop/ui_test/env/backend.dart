// What UI tests tell Listenjar's backend, listenjar-api-mock (mocks.dart): the
// operations of public.yaml they use, in the models generated from it
// (lib/backend), and its test controls.
import 'package:desktop/backend/models.dart';

/// Where tests make accounts (harness.dart): a [TestAccount], answered 409
/// when its email is taken, since no two tests share an account.
const accountsPath = '/test/accounts';

/// Where tests read, at `/<email>`, the installs an account's calls came from.
const installsPath = '/test/installs';

/// Where audio is uploaded, and tests read it, under its episode's id.
const uploadsPath = '/test/uploads';

/// An account: without a [password] it has none, and signs in with Google
/// alone, as the Google account of its email.
typedef TestAccount = ({User user, String password, List<Feed> feeds, List<Passkey> passkeys});

Map<String, Object?> encodeAccount(TestAccount account) => {
  'user': account.user.toJson(),
  'password': account.password,
  'feeds': [for (final f in account.feeds) f.toJson()],
  'passkeys': [for (final p in account.passkeys) p.toJson()],
};
