import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:book_viewer/books.dart';
import 'package:book_viewer/main.dart';
import 'package:book_viewer/reader.dart';
import 'package:book_viewer/thumbnail_cache.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('prefetches the next screen and reuses the previous page', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final first = Completer<Uint8List>();
    final pixel = img.encodePng(img.Image(width: 16, height: 32));
    final reads = <int>[];
    final book = BookPages.folder(List.generate(6, (page) => '$page'), (name) {
      final page = int.parse(name);
      reads.add(page);
      return page == 0 ? first.future : Future.value(Uint8List.fromList(pixel));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Reader(
          source: (
            name: 'Cache test',
            bookId: 'cache-test',
            initialPage: 0,
            load: () async => book,
            cancel: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(reads, [0]);
    first.complete(pixel);
    await tester.pumpAndSettle();
    expect(reads, [0, 1]);

    await tester.tap(find.byType(PageView));
    await tester.pump();
    await tester.tap(find.byTooltip('次のページ'));
    for (var attempt = 0; attempt < 50 && reads.length < 3; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(reads, [0, 1, 2]);
    await tester.tap(find.byTooltip('前のページ'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 6'), findsOneWidget);
    expect(reads, [0, 1, 2]);
  });

  testWidgets('changes folder card sizes and restores the selected size', (
    tester,
  ) async {
    const root = 'content://test/tree/cards';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      storage,
      (_) async => [
        {'id': '$root/document/book', 'name': 'book.zip', 'dir': false},
      ],
    );
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode([root, 'Card shelf']),
      ],
    });
    Future<void> openShelf() async {
      await tester.pumpWidget(const ShelfApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Card shelf'));
      await tester.pumpAndSettle();
    }

    double gridWidth() =>
        (tester.widget<GridView>(find.byType(GridView)).gridDelegate
                as SliverGridDelegateWithMaxCrossAxisExtent)
            .maxCrossAxisExtent;

    await openShelf();
    expect(gridWidth(), 180);
    await tester.tap(find.byTooltip('カードサイズ（標準）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('コンパクト'));
    await tester.pumpAndSettle();
    expect(gridWidth(), 132);
    await tester.tap(find.byTooltip('カードサイズ（コンパクト）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小'));
    await tester.pumpAndSettle();
    expect(gridWidth(), 102);
    final caption = tester.widget<Text>(find.text('book.zip'));
    expect(caption.style?.fontSize, lessThan(14));
    await tester.pumpWidget(const SizedBox.shrink());
    await openShelf();
    expect(gridWidth(), 102);
    expect(find.byTooltip('カードサイズ（小）'), findsOneWidget);
  });

  testWidgets(
    'adapts spreads to the viewport and restores each book’s override',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final image = img.encodePng(img.Image(width: 16, height: 32));
      final book = BookPages.folder(
        List.generate(5, (i) => '$i.png'),
        (_) async => image,
      );
      Finder page(int number) =>
          find.byKey(ValueKey('reader-page-${number - 1}'));

      Future<void> open(String id) async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            home: Reader(
              source: (
                name: id,
                bookId: id,
                initialPage: 0,
                load: () async => book,
                cancel: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(PageView));
        await tester.pump();
      }

      Future<void> select(String label) async {
        await tester.tap(find.byTooltip('表示設定'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (widget) => widget is CheckedPopupMenuItem,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await open('book-a');
      expect(find.text('1 / 5'), findsOneWidget);
      await tester.tap(find.byTooltip('次のページ'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 5'), findsOneWidget);
      tester.view.physicalSize = const Size(850, 600);
      await tester.pumpAndSettle();
      expect(find.text('2–3 / 5'), findsOneWidget);
      await select('見開き表示');
      await select('ページずらし（表紙を単独表示）');
      tester.view.physicalSize = const Size(500, 800);
      await tester.pumpAndSettle();
      expect(find.text('1–2 / 5'), findsOneWidget);
      expect(
        tester.getCenter(page(1)).dx,
        greaterThan(tester.getCenter(page(2)).dx),
      );
      await tester.tap(find.byTooltip('次のページ'));
      await tester.pumpAndSettle();
      expect(find.text('3–4 / 5'), findsOneWidget);
      await tester.tap(find.byTooltip('次のページ'));
      await tester.pumpAndSettle();
      expect(find.text('5 / 5'), findsOneWidget);
      await select('ページずらし（表紙を単独表示）');
      expect(find.text('4–5 / 5'), findsOneWidget);
      await select('左綴じ');
      expect(tester.widget<PageView>(find.byType(PageView)).reverse, isFalse);
      expect(
        tester.getCenter(page(4)).dx,
        lessThan(tester.getCenter(page(5)).dx),
      );

      await open('book-a');
      expect(find.text('1 / 5'), findsOneWidget);
      await tester.tap(find.byTooltip('次のページ'));
      await tester.pumpAndSettle();
      expect(find.text('2–3 / 5'), findsOneWidget);
      expect(
        tester.getCenter(page(2)).dx,
        lessThan(tester.getCenter(page(3)).dx),
      );

      await open('book-b');
      expect(find.text('1 / 5'), findsOneWidget);
      expect(tester.widget<PageView>(find.byType(PageView)).reverse, isTrue);
      expect(page(2), findsNothing);
    },
  );

  test('reuses the compressed thumbnail across cache instances', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final pixel = img.encodePng(img.Image(width: 16, height: 32));
    final thumbnail = await ThumbnailCache().load('cover', () async => pixel);
    expect(thumbnail, isNotNull);
    expect(thumbnail!.take(2), [255, 216]);
    final coverDir = Directory('${dir.path}/covers-v1');
    final old = coverDir.listSync().whereType<File>().single;
    await old.setLastModified(DateTime(2020));
    expect(await ThumbnailCache().load('cover', null), thumbnail);
    final newer = File('${coverDir.path}/newer.jpg');
    final handle = await newer.open(mode: FileMode.write);
    await handle.truncate(32 * 1024 * 1024);
    await handle.close();
    await ThumbnailCache().setCapacity(32);
    expect(await old.exists(), isFalse);
    expect(await newer.exists(), isTrue);
  });

  test('zip reader filters metadata and sorts pages numerically', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final zip = Archive();
    for (final name in ['10.jpg', '2.jpg', '__MACOSX/cover.jpg', 'info.txt']) {
      zip.addFile(ArchiveFile.bytes(name, [1, 2]));
    }
    final path = '${dir.path}/test.zip';
    File(path).writeAsBytesSync(ZipEncoder().encode(zip));
    expect(zipPages(path), ['2.jpg', '10.jpg']);
    expect(zipPage((path, '2.jpg')), [1, 2]);
  });
  testWidgets('offers local and shared shelves', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const ShelfApp());
    await tester.pumpAndSettle();
    expect(find.text('端末のフォルダー'), findsOneWidget);
    expect(find.text('共有フォルダー'), findsOneWidget);
    await tester.tap(find.text('共有フォルダー'));
    await tester.pumpAndSettle();
    expect(find.text('サーバー名またはIPアドレス'), findsOneWidget);
    expect(find.text('共有名'), findsNothing);
  });

  testWidgets('reads ZIP and folder images and edits the shelf', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final pixel = img.encodePng(img.Image(width: 16, height: 32));
    final zip = Archive()
      ..addFile(ArchiveFile.bytes('1.png', pixel))
      ..addFile(ArchiveFile.bytes('2.png', pixel));
    File('${dir.path}/sample.zip').writeAsBytesSync(ZipEncoder().encode(zip));
    final gallery = Directory('${dir.path}/Gallery')..createSync();
    for (final name in ['2.png', '10.png']) {
      File('${gallery.path}/$name')
        ..writeAsBytesSync(pixel)
        ..setLastModifiedSync(DateTime(name == '2.png' ? 2025 : 2024));
    }
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode([dir.path, 'テスト本棚']),
      ],
      'viewHistory': jsonEncode({
        File('${gallery.path}/10.png').absolute.path: 1,
      }),
    });
    await tester.pumpWidget(const ShelfApp());
    await tester.pumpAndSettle();

    Future<void> waitFor(Finder finder) async {
      for (
        var attempt = 0;
        attempt < 100 && finder.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finder, findsOneWidget);
    }

    await tester.runAsync(() => tester.tap(find.text('テスト本棚')));
    await waitFor(find.text('sample.zip'));
    await tester.runAsync(() => tester.tap(find.text('sample.zip')));
    await waitFor(find.byType(PageView));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byTooltip('本棚に戻る'), findsNothing);
    await tester.tap(find.byType(PageView));
    await waitFor(find.text('1 / 2'));
    await tester.tap(find.byTooltip('スライドショーの間隔'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('5 秒ごとにページを送る'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('page-seek')), findsOneWidget);
    await waitFor(
      find.descendant(of: find.byType(PageView), matching: find.byType(Image)),
    );
    await tester.tap(find.byTooltip('スライドショーを開始'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.byTooltip('本棚に戻る'), findsNothing);
    await tester.tap(find.byType(PageView));
    await waitFor(find.text('2 / 2'));
    final seek = tester.widget<Slider>(find.byKey(const ValueKey('page-seek')));
    seek.onChangeStart!(1);
    seek.onChanged!(0);
    seek.onChangeEnd!(0);
    await waitFor(find.text('1 / 2'));
    await tester.tap(find.byTooltip('スライドショーを開始'));
    await tester.pump();
    await tester.tap(find.byType(PageView));
    await waitFor(find.text('スライドショーを停止しました'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('スライドショーを停止しました'), findsNothing);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.byTooltip('本棚に戻る')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.runAsync(() => tester.tap(find.text('Gallery')));
    await waitFor(find.text('10.png'));
    double horizontalPosition(String name) =>
        tester.getCenter(find.text(name)).dx;
    expect(horizontalPosition('2.png'), lessThan(horizontalPosition('10.png')));
    await tester.tap(find.byTooltip('並び替え（名前順）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最近開いた順'));
    await tester.pumpAndSettle();
    expect(horizontalPosition('10.png'), lessThan(horizontalPosition('2.png')));
    await tester.tap(find.byTooltip('並び替え（最近開いた順）'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('更新日時順')));
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(find.text('10.png'));
    expect(horizontalPosition('2.png'), lessThan(horizontalPosition('10.png')));
    await tester.tap(find.byTooltip('お気に入りに追加'));
    await tester.pump();
    expect(find.byTooltip('書架から外す'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.text('10.png')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byType(PageView));
    await waitFor(find.text('2 / 2'));
    await waitFor(
      find.descendant(of: find.byType(PageView), matching: find.byType(Image)),
    );
    await tester.tap(find.byTooltip('前のページ'));
    await waitFor(
      find.descendant(
        of: find.byKey(const ValueKey('reader-page-0')),
        matching: find.byType(Image),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('removes a saved shortcut from the home screen', (tester) async {
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode(['gallery-path', 'Gallery']),
      ],
    });
    await tester.pumpWidget(const ShelfApp());
    await tester.pumpAndSettle();
    expect(find.text('Gallery'), findsOneWidget);
    await tester.tap(find.byTooltip('書架を編集'));
    await tester.pumpAndSettle();
    expect(find.text('Gallery'), findsOneWidget);
    await tester.tap(find.text('Gallery'));
    await tester.pump();
    expect(find.text('1件を選択'), findsOneWidget);
    await tester.tap(find.byTooltip('選択したショートカットを削除'));
    await tester.pumpAndSettle();
    expect(find.text('Gallery'), findsNothing);
  });

  testWidgets('uses the first direct image as a folder cover', (tester) async {
    final workspace = Directory.systemTemp.createTempSync();
    final gallery = Directory('${workspace.path}/gallery')..createSync();
    final empty = Directory('${workspace.path}/empty')..createSync();
    final nested = Directory('${empty.path}/nested')..createSync();
    File('${gallery.path}/10.png')
        .writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
    final first = img.encodePng(img.Image(width: 16, height: 32));
    File('${gallery.path}/2.png').writeAsBytesSync(first);
    File('${nested.path}/1.png').writeAsBytesSync(first);
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => workspace.path,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathProvider, null);
      workspace.deleteSync(recursive: true);
    });
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode([gallery.path, '画像のあるフォルダー']),
        jsonEncode([empty.path, '直下に画像のないフォルダー']),
      ],
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(const ShelfApp());
      for (var attempt = 0; attempt < 100; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
        if (find.byType(Image).evaluate().isNotEmpty &&
            find.byIcon(Icons.hide_image_outlined).evaluate().isNotEmpty) {
          break;
        }
      }
    });
    expect(find.byIcon(Icons.hide_image_outlined), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    final cover = img.decodeJpg((image.image as MemoryImage).bytes);
    expect(cover?.width, 16);
    expect(cover?.height, 32);
  });

  testWidgets('closing a loading reader cancels the Android book', (
    tester,
  ) async {
    const root = 'content://test/tree/root';
    const file = 'content://test/tree/root/document/big';
    const channel = MethodChannel('shelf/book');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final open = Completer<Map<String, dynamic>>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => [
        {'id': file, 'name': 'big.zip', 'dir': false},
      ],
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'open' ? await open.future : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(channel, null);
    });
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode([root, 'Test folder']),
      ],
    });
    await tester.pumpWidget(const ShelfApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('big.zip'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('本を読み込み中…'), findsOneWidget);
    expect(calls.single.method, 'open');
    await tester.tap(find.byTooltip('本棚に戻る'));
    await tester.pumpAndSettle();
    expect(find.text('big.zip'), findsOneWidget);
    expect(calls.map((call) => call.method), ['open', 'close']);
    expect(calls.last.arguments['job'], calls.first.arguments['job']);
    open.complete({
      'pages': ['1.png'],
    });
    await tester.pump();
    expect(find.byType(PageView), findsNothing);
  });

  testWidgets('keeps shuffle order and continues to the next visible book', (
    tester,
  ) async {
    const root = 'content://shelf/tree/random';
    const bookChannel = MethodChannel('shelf/book');
    const names = ['10.png', 'A.zip', '2.png', 'B.zip'];
    final image = img.encodePng(img.Image(width: 16, height: 32));
    final opened = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      storage,
      (_) async => [
        for (final name in names)
          {'id': '$root/document/$name', 'name': name, 'dir': false},
      ],
    );
    messenger.setMockMethodCallHandler(bookChannel, (call) async {
      if (call.method == 'open') {
        opened.add((call.arguments['id'] as String).split('/').last);
        return {
          'pages': ['1.png'],
        };
      }
      if (call.method == 'page') return image;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(bookChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'shelves': [
        jsonEncode([root, 'Random shelf']),
      ],
      'folderOrder': 'random',
      'slideInterval': 1,
    });
    List<String> gridOrder() => tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(GridView),
            matching: find.byWidgetPredicate(
              (widget) => widget is Text && names.contains(widget.data),
            ),
          ),
        )
        .map((widget) => widget.data!)
        .toList();

    await tester.pumpWidget(const ShelfApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Random shelf'));
    await tester.pumpAndSettle();
    final initial = gridOrder();
    expect(initial.take(2), unorderedEquals(['A.zip', 'B.zip']));
    expect(initial.skip(2), ['2.png', '10.png']);
    await tester.tap(find.text(initial.first));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PageView));
    await tester.pump();
    await tester.tap(find.byTooltip('スライドショーを開始'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(opened, initial.take(2));
    await tester.tap(find.byType(PageView));
    await tester.pump();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text(initial[1]), findsOneWidget);
    await tester.tap(find.byTooltip('本棚に戻る'));
    await tester.pumpAndSettle();
    expect(gridOrder(), initial);
  });
}
