import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../state/market_news.dart';

/// The widget in a web view (Android / iOS). Every story the widget links to is handed to the browser through
/// [onOpen]; the web view itself never leaves the widget.
class NewsFeedView extends StatefulWidget {
  const NewsFeedView({
    super.key,
    required this.tab,
    required this.dark,
    required this.onLoaded,
    required this.onFailed,
    required this.onOpen,
    this.html,
    this.height,
  });
  final NewsTab tab;
  final bool dark;
  final VoidCallback onLoaded;
  final VoidCallback onFailed;
  final void Function(String url) onOpen;

  /// A different embed page (the economic calendar) in place of the news list for [tab], and its height.
  final String? html;
  final double? height;

  @override
  State<NewsFeedView> createState() => _NewsFeedViewState();
}

/// The loaded web views, kept for the life of the app. Home is rebuilt every time the user comes back from another
/// tab, which used to make TradingView load again (a spinner each time). On coming back, [newsViewReuse] decides:
/// a recent page is shown as it is, an older one is shown at once while a new copy loads out of sight underneath and
/// replaces it when ready, and an old one loads afresh. The sections' own timers, Retry and the category chips still
/// load it afresh (their keys carry a non-zero epoch, a first mount carries 0).
class _Loaded {
  _Loaded(this.controller);
  final WebViewController controller;
  DateTime? loadedAt; // null until the page has finished loading
  bool failed = false; // the page or TradingView's own frame inside it could not load (e.g. no internet)
  // The current owner's callbacks (the view is handed from one Home visit to the next).
  void Function(String url)? onOpen;
  VoidCallback? onLoaded;
  VoidCallback? onFailed;
}

final Map<String, _Loaded> _cache = {};
const int _cacheLimit = 8;
const Duration _quietLoadTimeout = Duration(seconds: 30);
final RegExp _epochOf = RegExp(r'-(\d+)-(?:true|false)$');

class _NewsFeedViewState extends State<NewsFeedView> {
  _Loaded? _shown; // what the user sees
  _Loaded? _pending; // a newer copy loading underneath (never shown until it has loaded)
  Timer? _pendingTimeout;
  String? _html;

  // Last launch's picture of this widget, shown at once while the live widget loads underneath (no loader).
  File? _snap;
  Timer? _snapOff;
  Timer? _snapTake;
  final GlobalKey _shot = GlobalKey();

  /// 0 for a first mount of the section, above 0 for a reload it asked for.
  int get _epoch {
    final k = widget.key;
    final v = k is ValueKey ? k.value : null;
    final m = v is String ? _epochOf.firstMatch(v) : null;
    return m == null ? 1 : int.parse(m.group(1)!); // an unknown key is never reused
  }

  /// A web view that loads [html] and reports to its current owner through the entry's callbacks.
  _Loaded _create(String html, {required void Function(_Loaded e) onFinished, required void Function(_Loaded e) onError}) {
    final entry = _Loaded(WebViewController())
      ..onOpen = widget.onOpen
      ..onLoaded = widget.onLoaded
      ..onFailed = widget.onFailed;
    entry.controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) {
          if (newsNavigation(request.url) == NewsNavigation.stay) return NavigationDecision.navigate;
          entry.onOpen?.call(request.url);
          return NavigationDecision.prevent;
        },
        onPageFinished: (_) {
          entry.loadedAt = DateTime.now();
          onFinished(entry);
        },
        onWebResourceError: (e) {
          // Our page is a small shell; TradingView draws the list in a frame of its own inside it. With no
          // internet that frame fails while the shell still "finishes", and Android then shows its own
          // "Webpage not available" page inside it. Treat that frame (and the embed script) like the page itself.
          final url = e.url ?? '';
          final widgetFrame = url.contains('/embed-widget/') || url.contains('/external-embedding/');
          if ((e.isForMainFrame ?? false) || widgetFrame) {
            if (entry.failed) return;
            entry.failed = true;
            onError(entry);
          }
        },
      ))
      ..loadHtmlString(html.replaceFirst('<body>', '<body>$_frameWatch'), baseUrl: kNewsBaseUrl);
    return entry;
  }

  void _remember(String html, _Loaded entry) {
    if (_cache.length >= _cacheLimit) _cache.remove(_cache.keys.first);
    _cache.remove(html);
    _cache[html] = entry;
  }

  @override
  void initState() {
    super.initState();
    try {
      final html = widget.html ?? newsWidgetHtml(widget.tab, dark: widget.dark);
      _html = html;
      final hit = _cache[html];
      final loadedAt = hit?.loadedAt;
      final reuse = (hit != null && _epoch == 0 && loadedAt != null) ? newsViewReuse(DateTime.now().difference(loadedAt)) : NewsViewReuse.reload;
      if (hit != null && reuse != NewsViewReuse.reload) {
        // Back on Home with a recent copy: show it as it was, no spinner, no blank.
        _shown = hit
          ..onOpen = widget.onOpen
          ..onLoaded = widget.onLoaded
          ..onFailed = widget.onFailed;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          widget.onLoaded();
          if (reuse == NewsViewReuse.refreshQuietly) _refreshQuietly(html);
        });
        return;
      }
      _snap = newsSnapshotFile(html);
      _shown = _create(
        html,
        onFinished: (e) {
          if (!e.failed) e.onLoaded?.call(); // a frame error that came first must not be undone
          if (mounted && identical(_shown, e)) _liveReady();
        },
        onError: (e) {
          _cache.remove(html);
          e.onFailed?.call();
        },
      );
      _remember(html, _shown!);
    } catch (_) {
      // No web view on this platform (or not ready): say so instead of breaking the page.
      _shown = null;
      if (_html != null) _cache.remove(_html);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onFailed();
      });
    }
  }

  /// Load a new copy underneath the one on screen. When it has loaded it takes its place (same size, same spot, the
  /// platform view is moved, not rebuilt). If it cannot load, nothing changes: no error, no blank.
  void _refreshQuietly(String html) {
    if (_pending != null) return;
    try {
      final fresh = _create(
        html,
        onFinished: (e) async {
          if (!mounted || !identical(_pending, e)) return;
          // TradingView's frame reports its failure just after the shell finishes: wait a moment, and never swap
          // a copy that failed in place of the good one on screen.
          await Future<void>.delayed(const Duration(seconds: 2));
          if (!mounted || !identical(_pending, e) || e.failed) return;
          _pendingTimeout?.cancel();
          e
            ..onOpen = widget.onOpen
            ..onLoaded = widget.onLoaded
            ..onFailed = widget.onFailed;
          _remember(html, e);
          setState(() {
            _shown = e;
            _pending = null;
          });
          _liveReady();
        },
        onError: (e) => _dropPending(e),
      );
      // Until it is swapped in, nothing from the new copy reaches the section (no loader, no error).
      fresh
        ..onLoaded = null
        ..onFailed = null;
      setState(() => _pending = fresh);
      _pendingTimeout = Timer(_quietLoadTimeout, () => _dropPending(fresh));
    } catch (_) {
      // Keep showing what is there.
    }
  }

  void _dropPending(_Loaded e) {
    if (!mounted || !identical(_pending, e)) return;
    _pendingTimeout?.cancel();
    setState(() => _pending = null);
  }

  /// The page has loaded. With a saved picture on screen, wait until TradingView's own frame has really loaded
  /// (online), give it a moment to draw its list, then take the picture away (same size, same spot - no jump) and
  /// save a new one for the next launch. Offline, the picture stays and the section tries again later.
  void _liveReady() {
    _snapOff?.cancel();
    final e = _shown;
    if (e == null) return;
    final started = DateTime.now();
    Future<void> poll() async {
      if (!mounted || !identical(_shown, e)) return;
      var ok = false;
      try {
        final r = await e.controller.runJavaScriptReturningResult('window.__bxFrame === 1 && navigator.onLine ? 1 : 0');
        ok = r.toString() == '1';
      } catch (_) {}
      if (!mounted || !identical(_shown, e)) return;
      if (ok) {
        _snapOff = Timer(_snapSettle, () {
          if (!mounted) return;
          if (_snap != null) setState(() => _snap = null);
          _snapTake?.cancel();
          _snapTake = Timer(const Duration(seconds: 2), _saveSnapshot);
        });
      } else if (DateTime.now().difference(started) < _quietLoadTimeout) {
        _snapOff = Timer(const Duration(milliseconds: 500), poll);
      } else if (_snap != null) {
        widget.onFailed(); // keeps the picture; the section retries quietly
      }
    }

    poll();
  }

  /// iPhone: the web view is drawn by iOS, outside Flutter, so a Flutter picture of it is empty. WebKit takes the
  /// picture instead (`bx/snapshot` in ios/Runner/AppDelegate.swift), found by where the view sits on screen.
  Future<void> _saveSnapshotIos(String html, RenderBox box) async {
    try {
      final at = box.localToGlobal(Offset.zero);
      final bytes = await _snapshotChannel.invokeMethod<Uint8List>('webView', {
        'x': at.dx,
        'y': at.dy,
        'w': box.size.width,
        'h': box.size.height,
      });
      if (bytes == null || bytes.isEmpty) return;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      try {
        if (!await _hasContent(frame.image)) return;
      } finally {
        frame.image.dispose();
        codec.dispose();
      }
      await saveNewsSnapshot(html, bytes);
    } catch (_) {
      // A picture is only a nicety: never disturb the page over it.
    }
  }

  Future<void> _saveSnapshot() async {
    final html = _html;
    final box = _shot.currentContext?.findRenderObject();
    if (!mounted || html == null || box is! RenderRepaintBoundary || !box.hasSize) return;
    if (Platform.isIOS) return _saveSnapshotIos(html, box);
    try {
      final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
      final image = await box.toImage(pixelRatio: ratio);
      try {
        if (!await _hasContent(image)) return; // the platform did not hand over the web view's pixels: keep the old one
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (png != null) await saveNewsSnapshot(html, png.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    } catch (_) {
      // A picture is only a nicety: never disturb the page over it.
    }
  }

  @override
  void dispose() {
    _snapOff?.cancel();
    _snapTake?.cancel();
    _pendingTimeout?.cancel();
    // The page stays loaded in the cache, but nothing of this (gone) view is called any more.
    final e = _cache[_html];
    if (e != null && identical(e, _shown)) {
      e
        ..onOpen = null
        ..onLoaded = null
        ..onFailed = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final pending = _pending;
    final snap = _snap;
    final live = shown == null
        ? null
        // No gesture recognizers of its own: a vertical drag always scrolls the Home page (the widget is tall
        // enough to show its list, so there is nothing to scroll inside it), and taps still reach the stories.
        // A newer copy loads underneath (same size) and is kept by key when it takes the place of the one on top.
        : RepaintBoundary(
            key: _shot,
            child: Stack(children: [
              if (pending != null) Positioned.fill(key: ObjectKey(pending), child: WebViewWidget(key: ObjectKey(pending.controller), controller: pending.controller)),
              Positioned.fill(key: ObjectKey(shown), child: WebViewWidget(key: ObjectKey(shown.controller), controller: shown.controller)),
            ]),
          );
    return SizedBox(
      height: widget.height ?? kNewsHeight.toDouble(),
      child: snap == null
          ? live
          : Stack(children: [
              // Still loading underneath, but hidden: the picture has see-through parts and the live page's own
              // offline / error text must not show through it.
              if (live != null) Positioned.fill(child: Opacity(opacity: 0, child: live)),
              // Last launch's picture on top until the live widget has drawn; taps wait for the live one.
              Positioned.fill(
                child: AbsorbPointer(
                  child: Image.file(snap, key: const ValueKey('news-snapshot'), fit: BoxFit.fitWidth, alignment: Alignment.topCenter, gaplessPlayback: true),
                ),
              ),
            ]),
    );
  }
}

/// Marks `window.__bxFrame = 1` once TradingView's frame (the iframe its embed script adds) has loaded.
const String _frameWatch = '<script>(function(){function w(f){if(f.__bx)return;f.__bx=1;'
    'f.addEventListener("load",function(){window.__bxFrame=1;});}'
    'new MutationObserver(function(){document.querySelectorAll("iframe").forEach(w);})'
    '.observe(document.documentElement,{childList:true,subtree:true});})();</script>';

/// How long after the page reports "loaded" the widget is given to draw its list before the saved picture goes.
const Duration _snapSettle = Duration(seconds: 3);

/// A saved picture older than this is not shown (the live widget loads with the usual placeholder instead).
const Duration kNewsSnapshotMaxAge = Duration(days: 3);

Directory? _snapDir;

/// Find the folder of the saved pictures once, at app start, so the first frame of Home can ask for them at once.
const _snapshotChannel = MethodChannel('bx/snapshot');

Future<void> initNewsSnapshots() async {
  try {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/news_snapshots');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _snapDir = dir;
  } catch (_) {
    _snapDir = null;
  }
}

File? _snapFile(String html) {
  final dir = _snapDir;
  if (dir == null) return null;
  return File('${dir.path}/${sha1.convert(utf8.encode(html))}.png');
}

/// The saved picture of [html] from an earlier visit, when there is a recent one.
File? newsSnapshotFile(String html) {
  try {
    final f = _snapFile(html);
    if (f == null || !f.existsSync()) return null;
    final age = DateTime.now().difference(f.lastModifiedSync());
    return age < kNewsSnapshotMaxAge ? f : null;
  } catch (_) {
    return null;
  }
}

/// Whether the page can show a saved picture right away (phone apps only).
bool newsSnapshotAvailable(String html) => newsSnapshotFile(html) != null;

Future<void> saveNewsSnapshot(String html, List<int> png) async {
  final f = _snapFile(html);
  if (f == null) return;
  final tmp = File('${f.path}.tmp');
  await tmp.writeAsBytes(png, flush: true);
  await tmp.rename(f.path);
  // Image.file caches by path: forget the old picture so the next launch shows the new one.
  await FileImage(f).evict();
}

/// False for an empty picture (all one colour): some phones do not hand the web view's pixels to Flutter.
Future<bool> _hasContent(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return false;
  final px = data.lengthInBytes ~/ 4;
  if (px == 0) return false;
  final first = data.getUint32(0);
  final step = (px ~/ 4000).clamp(1, px);
  var differing = 0;
  for (var i = 0; i < px; i += step) {
    if (data.getUint32(i * 4) != first && ++differing > 200) return true;
  }
  return false;
}

/// Whether a recent copy of this page is already loaded and will be shown at once (phone apps only; false elsewhere).
bool newsViewCached(String html) {
  final at = _cache[html]?.loadedAt;
  return at != null && newsViewReuse(DateTime.now().difference(at)) != NewsViewReuse.reload;
}
