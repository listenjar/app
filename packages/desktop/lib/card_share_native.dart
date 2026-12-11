// Shares links on native platforms via the OS share sheet (or copies them on
// Linux, which has no native share sheet).
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'os.dart';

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
