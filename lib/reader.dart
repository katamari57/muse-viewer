import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'books.dart';

typedef ReaderSource = ({
  String name,
  String bookId,
  int initialPage,
  Future<BookPages> Function() load,
  VoidCallback cancel,
});

class Reader extends StatefulWidget {
  const Reader({super.key, required this.source, this.following = const []});
  final ReaderSource source;
  final List<ReaderSource Function()> following;

  @override
  State<Reader> createState() => _ReaderState();
}

typedef _Layout = ({_DisplayMode mode, bool shifted, bool leftBound});

enum _DisplayMode { auto, single, spread }

enum _LayoutOption { auto, single, spread, shifted, rightBound, leftBound }

class _ReaderState extends State<Reader> {
  static const chrome = MethodChannel('shelf/reader');
  static const _defaultLayout = (
    mode: _DisplayMode.auto,
    shifted: true,
    leftBound: false,
  );
  late ReaderSource source = widget.source;
  int nextSource = 0;
  bool sourceClosed = false;
  bool wide = false;
  final readyPages = <int>{};
  _PageBuffer? pageBuffer;
  bool prefetching = false;
  _Layout layout = _defaultLayout;
  PageController? controller;
  late int index = source.initialPage;
  double? seekPage;
  int seconds = 5;
  bool controlsVisible = false;
  bool playing = false;
  bool configuring = false;
  Timer? hideTimer;
  Timer? slideTimer;
  Timer? noticeTimer;
  bool stoppedNotice = false;
  BookPages? book;
  Object? loadError;
  int get pageCount => book?.length ?? 0;
  int get visibleCount => pageCount == 0 ? 0 : viewFor(pageCount - 1) + 1;
  int get currentView => viewFor(index);
  int get lastPage => lastPageIn(currentView);
  bool get canAdvance => currentView + 1 < visibleCount;
  bool get hasNextBook => nextSource < widget.following.length;
  bool get spread =>
      layout.mode == _DisplayMode.spread ||
      (layout.mode == _DisplayMode.auto && wide);
  Object get pageViewKey =>
      (source.bookId, spread, spread && layout.shifted, layout.leftBound);
  String layoutKey(ReaderSource current) =>
      'readerLayout.${sha256.convert(utf8.encode(current.bookId))}';

  int viewFor(int page) {
    if (!spread) return page;
    return layout.shifted && page > 0 ? (page + 1) ~/ 2 : page ~/ 2;
  }

  int firstPageIn(int view) {
    if (!spread) return view;
    return view == 0 ? 0 : view * 2 - (layout.shifted ? 1 : 0);
  }

  int lastPageIn(int view) {
    final first = firstPageIn(view);
    if (!spread || first + 1 >= pageCount || (layout.shifted && view == 0)) {
      return first;
    }
    return first + 1;
  }

  @override
  void initState() {
    super.initState();
    setNativeChrome(false);
    restoreInterval();
    unawaited(loadBook());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    final previous = spread;
    wide = size.width > size.height;
    if (book != null && spread != previous) resetController();
  }

  void resetController() {
    final previous = controller;
    slideTimer?.cancel();
    final view = viewFor(index);
    index = firstPageIn(view);
    seekPage = null;
    readyPages.clear();
    controller = PageController(initialPage: view, keepPage: false);
    retainPageWindow();
    WidgetsBinding.instance.addPostFrameCallback((_) => previous?.dispose());
  }

  Future<void> loadBook() async {
    final current = source;
    BookPages? loaded;
    try {
      loaded = await current.load();
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(layoutKey(current));
      if (!mounted || sourceClosed || current != source) {
        await loaded.close();
        return;
      }
      setState(() {
        layout = (
          mode: saved == null || saved.contains('auto')
              ? _DisplayMode.auto
              : saved.contains('spread')
              ? _DisplayMode.spread
              : _DisplayMode.single,
          shifted: saved == null || saved.contains('shifted'),
          leftBound: saved?.contains('leftBound') ?? false,
        );
        book = loaded;
        pageBuffer = _PageBuffer(loaded!);
        resetController();
      });
      scheduleSlide();
    } catch (error) {
      if (loaded != null && loaded != book) unawaited(loaded.close());
      if (mounted && !sourceClosed && current == source) {
        setState(() {
          loadError = error;
          playing = false;
        });
        closeSource();
      }
    }
  }

  Future<void> restoreInterval() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted && !configuring) {
      final interval = (prefs.getInt('slideInterval') ?? 5).clamp(1, 60);
      setState(() => seconds = interval);
    }
  }

  void setNativeChrome(bool visible, {bool leaving = false}) {
    if (Platform.isWindows || Platform.isAndroid) {
      unawaited(
        chrome
            .invokeMethod<void>(
              'setVisible',
              Platform.isAndroid ? leaving : visible,
            )
            .onError<MissingPluginException>((_, _) {}),
      );
    }
  }

  @override
  void dispose() {
    hideTimer?.cancel();
    slideTimer?.cancel();
    noticeTimer?.cancel();
    closeSource();
    setNativeChrome(true, leaving: true);
    controller?.dispose();
    super.dispose();
  }

  void closeSource() {
    if (sourceClosed) return;
    sourceClosed = true;
    slideTimer?.cancel();
    pageBuffer?.retain(const {});
    source.cancel();
    final loaded = book;
    if (loaded != null) unawaited(loaded.close());
  }

  void setControls(bool visible) {
    if (controlsVisible == visible) return;
    setState(() => controlsVisible = visible);
    if (Platform.isWindows) setNativeChrome(visible);
  }

  void showControls() {
    if (playing) {
      slideTimer?.cancel();
      setState(() {
        playing = false;
        stoppedNotice = true;
      });
      noticeTimer?.cancel();
      noticeTimer = Timer(const Duration(seconds: 1), () {
        setState(() => stoppedNotice = false);
      });
    }
    setControls(true);
    hideTimer?.cancel();
    if (!configuring && seekPage == null) {
      hideTimer = Timer(const Duration(seconds: 3), () => setControls(false));
    }
  }

  void toggleControls() {
    if (controlsVisible) {
      hideTimer?.cancel();
      setControls(false);
    } else {
      showControls();
    }
  }

  void turn(int offset) {
    jumpToView(currentView + offset);
  }

  void jumpToView(int view) {
    final pages = controller;
    if (pages != null && pages.hasClients && view >= 0 && view < visibleCount) {
      showView(view);
      pages.jumpToPage(view);
    }
  }

  void showView(int view) {
    final first = firstPageIn(view);
    if (index == first) return;
    setState(() => index = first);
    retainPageWindow();
    scheduleSlide();
    unawaited(prefetchAdjacent());
  }

  Iterable<int> pagesIn(int view) sync* {
    if (view < 0 || view >= visibleCount) return;
    final first = firstPageIn(view), last = lastPageIn(view);
    for (var page = first; page <= last; page++) {
      yield page;
    }
  }

  void retainPageWindow() {
    final retained = {
      ...pagesIn(currentView - 1),
      ...pagesIn(currentView),
      ...pagesIn(currentView + 1),
    };
    readyPages.retainAll(retained);
    pageBuffer?.retain(retained);
  }

  bool get currentPagesReady =>
      readyPages.contains(index) && readyPages.contains(lastPage);

  Future<void> prefetchAdjacent() async {
    final buffer = pageBuffer;
    if (buffer == null || prefetching || sourceClosed || !currentPagesReady) {
      return;
    }
    prefetching = true;
    try {
      while (mounted &&
          !sourceClosed &&
          buffer == pageBuffer &&
          currentPagesReady) {
        final neighbors = [
          ...pagesIn(currentView + 1),
          ...pagesIn(currentView - 1),
        ];
        final page = neighbors
            .where((p) => !buffer.prefetched.contains(p))
            .firstOrNull;
        if (page == null) break;
        buffer.prefetched.add(page);
        try {
          final image = await buffer.load(page);
          if (mounted && buffer == pageBuffer && buffer.contains(page)) {
            await precacheImage(image, context, onError: (_, _) {});
          }
        } catch (_) {
          // The page can be requested again when the reader reaches it.
        }
      }
    } finally {
      prefetching = false;
      if (mounted && buffer != pageBuffer) unawaited(prefetchAdjacent());
    }
  }

  void scheduleSlide() {
    slideTimer?.cancel();
    if (!playing || book == null || sourceClosed) return;
    if (!currentPagesReady) return;
    if (!canAdvance && !hasNextBook) {
      setState(() => playing = false);
      return;
    }
    slideTimer = Timer(Duration(seconds: seconds), () {
      if (canAdvance) {
        turn(1);
      } else {
        closeSource();
        setState(() {
          source = widget.following[nextSource++]();
          sourceClosed = false;
          index = source.initialPage;
          seekPage = null;
          readyPages.clear();
          book = null;
          pageBuffer = null;
          loadError = null;
        });
        unawaited(loadBook());
      }
    });
  }

  Future<void> changeLayout(_LayoutOption option) async {
    final next = (
      mode: switch (option) {
        _LayoutOption.auto => _DisplayMode.auto,
        _LayoutOption.single => _DisplayMode.single,
        _LayoutOption.spread => _DisplayMode.spread,
        _ => layout.mode,
      },
      shifted: option == _LayoutOption.shifted
          ? !layout.shifted
          : layout.shifted,
      leftBound: switch (option) {
        _LayoutOption.leftBound => true,
        _LayoutOption.rightBound => false,
        _ => layout.leftBound,
      },
    );
    configuring = false;
    showControls();
    if (next == layout) return;

    final previous = pageViewKey;
    final key = layoutKey(source);
    setState(() {
      layout = next;
      if (previous != pageViewKey) resetController();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key, [
      next.mode.name,
      if (next.shifted) 'shifted',
      if (next.leftBound) 'leftBound',
    ]);
  }

  Widget pageViewItem(int view) {
    final first = firstPageIn(view);
    final last = lastPageIn(view);
    final single = first == last;
    final firstAlignment = layout.leftBound
        ? Alignment.centerRight
        : Alignment.centerLeft;
    final secondAlignment = layout.leftBound
        ? Alignment.centerLeft
        : Alignment.centerRight;
    final direction = layout.leftBound ? TextDirection.ltr : TextDirection.rtl;
    final buffer = pageBuffer!;
    final currentController = controller;
    Widget page(int pageIndex, [Alignment alignment = Alignment.center]) =>
        _Page(
          key: ValueKey('reader-page-$pageIndex'),
          load: () => buffer.load(pageIndex),
          alignment: alignment,
          onReady: () {
            if (!mounted ||
                sourceClosed ||
                controller != currentController ||
                buffer != pageBuffer ||
                !readyPages.add(pageIndex)) {
              return;
            }
            if (pageIndex == index || pageIndex == lastPage) {
              scheduleSlide();
              unawaited(prefetchAdjacent());
            }
          },
        );
    return InteractiveViewer(
      maxScale: 5,
      child: single
          ? page(first)
          : Row(
              textDirection: direction,
              children: [
                Expanded(child: page(first, firstAlignment)),
                Expanded(child: page(last, secondAlignment)),
              ],
            ),
    );
  }

  void startSlideshow() {
    hideTimer?.cancel();
    noticeTimer?.cancel();
    setState(() {
      playing = true;
      stoppedNotice = false;
    });
    setControls(false);
    scheduleSlide();
  }

  Future<void> configureSlideshow() async {
    configuring = true;
    hideTimer?.cancel();
    var interval = seconds.toDouble();
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('スライドショーの間隔'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${interval.round()} 秒ごとにページを送る'),
              Slider(
                min: 1,
                max: 60,
                divisions: 59,
                value: interval,
                label: '${interval.round()} 秒',
                onChanged: (value) => update(() => interval = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, interval.round()),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    configuring = false;
    showControls();
    if (selected != null) {
      setState(() => seconds = selected);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('slideInterval', selected);
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          turn(layout.leftBound ? -1 : 1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          turn(layout.leftBound ? 1 : -1),
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          Navigator.maybePop(context),
    },
    child: PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) closeSource();
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xff191b1c),
          body: MouseRegion(
            onHover: (_) {
              if (!playing) showControls();
            },
            child: Listener(
              onPointerDown: (_) {
                if (controlsVisible) showControls();
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: toggleControls,
                    child: book == null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: loadError == null
                                  ? const Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        CircularProgressIndicator(),
                                        SizedBox(height: 16),
                                        Text(
                                          '本を読み込み中…',
                                          style: TextStyle(color: Colors.white),
                                        ),
                                      ],
                                    )
                                  : Text(
                                      '本を開けませんでした。\n$loadError',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                    ),
                            ),
                          )
                        : PageView.builder(
                            key: ValueKey(pageViewKey),
                            reverse: !layout.leftBound,
                            controller: controller,
                            itemCount: visibleCount,
                            onPageChanged: showView,
                            itemBuilder: (_, view) => pageViewItem(view),
                          ),
                  ),
                  if (stoppedNotice)
                    const IgnorePointer(
                      child: Align(
                        alignment: Alignment(0, 0.65),
                        child: Chip(label: Text('スライドショーを停止しました')),
                      ),
                    ),
                  if (controlsVisible || book == null)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Material(
                        color: const Color(0xdd191b1c),
                        child: SafeArea(
                          bottom: false,
                          child: IconTheme(
                            data: const IconThemeData(color: Colors.white),
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: '本棚に戻る',
                                  onPressed: () => Navigator.maybePop(context),
                                  icon: const Icon(Icons.arrow_back),
                                ),
                                Expanded(
                                  child: Text(
                                    source.name,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                ),
                                if (book != null)
                                  PopupMenuButton<_LayoutOption>(
                                    tooltip: '表示設定',
                                    icon: const Icon(Icons.view_week_outlined),
                                    onOpened: () {
                                      configuring = true;
                                      hideTimer?.cancel();
                                    },
                                    onCanceled: () {
                                      configuring = false;
                                      showControls();
                                    },
                                    onSelected: changeLayout,
                                    itemBuilder: (_) => [
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.auto,
                                        checked:
                                            layout.mode == _DisplayMode.auto,
                                        child: const Text('自動（画面に合わせる）'),
                                      ),
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.single,
                                        checked:
                                            layout.mode == _DisplayMode.single,
                                        child: const Text('単ページ表示'),
                                      ),
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.spread,
                                        checked:
                                            layout.mode == _DisplayMode.spread,
                                        child: const Text('見開き表示'),
                                      ),
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.shifted,
                                        checked: layout.shifted,
                                        child: const Text('ページずらし（表紙を単独表示）'),
                                      ),
                                      const PopupMenuDivider(),
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.rightBound,
                                        checked: !layout.leftBound,
                                        child: const Text('右綴じ'),
                                      ),
                                      CheckedPopupMenuItem(
                                        value: _LayoutOption.leftBound,
                                        checked: layout.leftBound,
                                        child: const Text('左綴じ'),
                                      ),
                                    ],
                                  ),
                                if (book != null)
                                  IconButton(
                                    tooltip: 'スライドショーの間隔',
                                    onPressed: configureSlideshow,
                                    icon: const Icon(Icons.timer_outlined),
                                  ),
                                if (book != null)
                                  IconButton(
                                    tooltip: 'スライドショーを開始',
                                    onPressed: canAdvance || hasNextBook
                                        ? startSlideshow
                                        : null,
                                    icon: const Icon(Icons.play_arrow),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (controlsVisible && book != null)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Material(
                        color: const Color(0xdd191b1c),
                        child: SafeArea(
                          top: false,
                          child: Row(
                            textDirection: layout.leftBound
                                ? TextDirection.rtl
                                : TextDirection.ltr,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                color: Colors.white,
                                tooltip: '次のページ',
                                onPressed: canAdvance ? () => turn(1) : null,
                                icon: Icon(
                                  layout.leftBound
                                      ? Icons.chevron_right
                                      : Icons.chevron_left,
                                ),
                              ),
                              if (pageCount > 1)
                                Expanded(
                                  child: Directionality(
                                    textDirection: layout.leftBound
                                        ? TextDirection.ltr
                                        : TextDirection.rtl,
                                    child: Slider(
                                      key: const ValueKey('page-seek'),
                                      value: seekPage ?? index.toDouble(),
                                      max: (pageCount - 1).toDouble(),
                                      label:
                                          '${(seekPage ?? index).round() + 1}',
                                      semanticFormatterCallback: (page) =>
                                          '${page.round() + 1} ページ',
                                      onChangeStart: (value) {
                                        hideTimer?.cancel();
                                        setState(() => seekPage = value);
                                      },
                                      onChanged: (value) =>
                                          setState(() => seekPage = value),
                                      onChangeEnd: (value) {
                                        jumpToView(viewFor(value.round()));
                                        setState(() => seekPage = null);
                                        showControls();
                                      },
                                    ),
                                  ),
                                ),
                              Text(
                                lastPage == index
                                    ? '${index + 1} / $pageCount'
                                    : '${index + 1}–${lastPage + 1} / $pageCount',
                                style: const TextStyle(color: Colors.white),
                              ),
                              IconButton(
                                color: Colors.white,
                                tooltip: '前のページ',
                                onPressed: index > 0 ? () => turn(-1) : null,
                                icon: Icon(
                                  layout.leftBound
                                      ? Icons.chevron_left
                                      : Icons.chevron_right,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _PageBuffer {
  _PageBuffer(this.book);

  final BookPages book;
  final prefetched = <int>{};
  final _images = <int, ImageProvider>{};
  final _pending = <int, Future<ImageProvider>>{};
  Set<int> _retained = {};

  bool contains(int page) => _retained.contains(page);

  void retain(Set<int> pages) {
    for (final page in _retained.difference(pages)) {
      final image = _images.remove(page);
      if (image != null) unawaited(image.evict());
      final pending = _pending.remove(page);
      if (pending != null) {
        unawaited(
          pending.then<void>((image) async {
            await image.evict();
          }, onError: (Object _, StackTrace _) {}),
        );
      }
    }
    _retained = pages;
    prefetched.retainAll(pages);
  }

  Future<ImageProvider> load(int page) {
    final image = _images[page];
    if (image != null) return SynchronousFuture(image);
    final pending = _pending[page];
    if (pending != null) return pending;

    final request = book
        .read(page)
        .then<ImageProvider>(
          (bytes) => ResizeImage(
            MemoryImage(bytes),
            width: 1800,
            height: 2560,
            policy: ResizeImagePolicy.fit,
          ),
        );
    if (contains(page)) {
      _pending[page] = request;
      unawaited(
        request.then<void>(
          (image) {
            if (_pending[page] != request) return;
            _pending.remove(page);
            _images[page] = image;
          },
          onError: (Object _, StackTrace _) {
            if (_pending[page] == request) _pending.remove(page);
          },
        ),
      );
    }
    return request;
  }
}

class _Page extends StatefulWidget {
  const _Page({
    super.key,
    required this.load,
    required this.onReady,
    this.alignment = Alignment.center,
  });
  final Future<ImageProvider> Function() load;
  final VoidCallback onReady;
  final Alignment alignment;
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  late final Future<ImageProvider> data = _load();

  Future<ImageProvider> _load() {
    final image = widget.load();
    // Notify the parent outside the child's build, including for cached images.
    unawaited(
      Future<void>.microtask(() async {
        try {
          await image;
        } catch (_) {}
        widget.onReady();
      }),
    );
    return image;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (_, s) {
      if (s.hasError) {
        return const Center(
          child: Text('このページを読み込めません', style: TextStyle(color: Colors.white)),
        );
      }
      if (!s.hasData) return const Center(child: CircularProgressIndicator());
      return Align(
        alignment: widget.alignment,
        child: Image(
          image: s.data!,
          fit: BoxFit.contain,
          errorBuilder: (_, e, st) =>
              const Text('画像を表示できません', style: TextStyle(color: Colors.white)),
        ),
      );
    },
  );
}
