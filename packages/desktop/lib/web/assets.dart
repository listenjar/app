// Where the files served beside the app are (sqlite3.wasm, libcurl.js, the
// YouTube.js worker). A deployed build keeps everything but index.html and
// the service worker in a folder named after the build, so each file's address
// never changes and is cached for good; index.html says which folder in
// `listenjarAssets`. A plain `flutter build web` has them beside index.html.
//
// Both are from the page's base (index.html's <base href>, the site's root),
// not from its address: the app opens at any of its own (links.dart), like
// /podcasts/youtube/channel/UC….
import 'dart:js_interop';

import 'package:web/web.dart' as web;

@JS('listenjarAssets')
external JSString? get _folder;

Uri assetUrl(String name) => Uri.parse(web.document.baseURI).resolve('${_folder?.toDart ?? ''}$name');
