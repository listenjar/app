// Where the test env is, for the tests it runs: in their environment. The env
// is e2eenv, in the listenjar monorepo (packages/e2eenv), which `moon run
// app:ui-test` runs the tests in.
import 'dart:io';

enum Address {
  /// e2eenv's controls, which start a backend for each test (backend.dart).
  control('E2EENV_URL'),
  podcasts('E2EENV_PODCASTS_URL'),
  duckfunnel('E2EENV_DUCKFUNNEL_URL'),
  youtube('E2EENV_YOUTUBE_URL');

  const Address(this.variable);

  /// The variable holding its URL on this machine.
  final String variable;

  Uri get url => Uri.parse(_required(variable));

  int get port => url.port;
}

Directory get home => Directory(_required('E2EENV_HOME'));

/// The path of the certificate authority YouTube signs as.
String get youtubeCa => _required('E2EENV_YOUTUBE_CA');

String _required(String variable) =>
  Platform.environment[variable] ?? (throw StateError('UI tests run in their env: moon run app:ui-test (the listenjar monorepo’s packages/e2eenv)'));
