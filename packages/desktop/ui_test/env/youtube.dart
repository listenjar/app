// YouTube for UI tests: youtube-web-mock, from the listenjar monorepo's
// mock-servers submodule (mocks.dart), an HTTPS proxy that answers for YouTube's hosts
// itself and forwards nothing. Its media is youtube-web-mock:generate-fixtures'.
import 'dart:io';

import 'mocks.dart';

typedef YouTube = ({Mock mock, File ca});

/// Runs youtube-web-mock (mocks.dart), the certificate authority it signs as
/// in [home], its media youtube-web-mock:generate-fixtures'.
Future<YouTube> startYouTube(Directory home) async {
  final fixtures = Directory('${mockServers.path}/youtube-web-mock/fixtures/youtube');
  if (!fixtures.existsSync()) {
    throw StateError(
      '${fixtures.path} is missing. In the listenjar monorepo: git submodule update --init packages/mock-servers '
      'and moon run youtube-web-mock:generate-fixtures. Elsewhere, set LISTENJAR_MOCK_SERVERS to such a checkout.',
    );
  }
  final ca = File('${home.path}/youtube-ca.pem');
  final mock = await startMock('youtube-web-mock', 'YOUTUBE_WEB_MOCK_ADDRESS', environment: {
    'YOUTUBE_WEB_MOCK_CA_FILE': ca.path,
    'YOUTUBE_WEB_MOCK_FIXTURE_DIRECTORY': fixtures.path,
  });
  return (mock: mock, ca: ca);
}
