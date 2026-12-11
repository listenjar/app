// Shares links and Satori visual card images (1:1 Square or 9:16 Story)
// on native platforms via the OS share sheet (or copies / saves on Linux,
// which has no native share sheet).
import 'dart:io' show Directory, File, HttpClient, HttpException, HttpStatus;
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'net.dart' as net;
import 'os.dart';

final _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);

/// Hands [url] to the OS share sheet on macOS, iOS, Android, and Windows, or
/// copies it on Linux and returns a confirmation message.
Future<String?> sharePlatformLink(
  BuildContext context,
  String url, {
  String? title,
}) async {
  if (Platform.isLinux) {
    await Clipboard.setData(ClipboardData(text: url));
    return 'Link copied.';
  }
  final box = context.findRenderObject() as RenderBox?;
  await SharePlus.instance.share(ShareParams(
    uri: Uri.parse(url),
    title: title,
    subject: title,
    sharePositionOrigin: box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size,
  ));
  return null;
}

/// Fetches the PNG card from [url] and hands it to the platform share sheet.
Future<String?> shareCardBytes(
  BuildContext context,
  Uri url, {
  required String filename,
  required String title,
  required CancellationToken token,
}) async {
  final box = context.findRenderObject() as RenderBox?;
  final origin = box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
  final response = await net.get(_http, url, const {'accept': 'image/png'}, token);
  final body = net.audible(_http, response);
  if (response.statusCode != HttpStatus.ok) {
    await body.listen(null).cancel();
    throw HttpException('Card returned ${response.statusCode}', uri: url);
  }
  final builder = BytesBuilder(copy: false);
  await for (final chunk in body) {
    builder.add(chunk);
  }
  final bytes = builder.takeBytes();
  if (Platform.isLinux) {
    final file = File('${Directory.systemTemp.path}/$filename');
    await file.writeAsBytes(bytes);
    return 'Saved card to ${file.path}';
  }
  await SharePlus.instance.share(ShareParams(
    files: [XFile.fromData(bytes, mimeType: 'image/png', name: filename)],
    title: title,
    subject: title,
    sharePositionOrigin: origin,
  ));
  return null;
}
