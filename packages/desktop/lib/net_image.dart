// A picture from the network, through cached_network_image: fetched once and
// kept, on disk in the installed apps and for the visit in a browser.
//
// A browser lets a page draw only pictures whose server allows the page's
// origin. So there the cache fetches through dart:io's HttpClient, which is
// the app's own in a browser (web/http.dart): straight from the hosts known to
// allow it, YouTube's and Apple's, and through the tunnel from the rest (a
// YouTube playlist's own cover among them).
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart' show ImageRenderMethodForWeb;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/io_client.dart';

/// The picture at [url], decoded [cacheWidth] wide when that's given.
ImageProvider netImage(String url, {int? cacheWidth}) => ResizeImage.resizeIfNeeded(
  cacheWidth,
  null,
  CachedNetworkImageProvider(
    url,
    cacheManager: kIsWeb ? _browserCache : null,
    // Its bytes, not an <img>: the app draws on a canvas.
    imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
  ),
);

final _browserCache = CacheManager(Config(
  'listenjar-images',
  fileService: HttpFileService(httpClient: IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 15))),
));
