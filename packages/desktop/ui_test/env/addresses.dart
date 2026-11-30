// Where the test env (main.dart) is, for the tests it runs: in their
// environment.
import 'dart:io';

enum Address {
  backend('LISTENJAR_UI_TEST_BACKEND'),
  podcasts('LISTENJAR_UI_TEST_PODCASTS'),
  duckfunnel('LISTENJAR_UI_TEST_DUCKFUNNEL'),
  youtube('LISTENJAR_UI_TEST_YOUTUBE');

  const Address(this.variable);

  /// The variable holding its port on this machine.
  final String variable;

  int get port => int.parse(_required(variable));
}

/// The variable holding the directory a run keeps everything in.
const homeVariable = 'LISTENJAR_UI_TEST_HOME';

Directory get home => Directory(_required(homeVariable));

/// The variable holding the path of the certificate authority YouTube signs as.
const youtubeCaVariable = 'LISTENJAR_UI_TEST_YOUTUBE_CA';

String get youtubeCa => _required(youtubeCaVariable);

String _required(String variable) =>
  Platform.environment[variable] ?? (throw StateError('UI tests run in their env: moon run app:ui-test (ui_test/env/main.dart)'));
