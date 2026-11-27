import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

bool supported(String name) =>
    isImage(name) ||
    ['.zip', '.cbz', '.pdf'].contains(p.extension(name).toLowerCase());

bool isImage(String name) => [
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
].contains(p.extension(name).toLowerCase());

bool zipImageName(String name) =>
    !name.startsWith('__MACOSX/') &&
    !p.posix.basename(name).startsWith('.') &&
    isImage(name);

int naturalOrder(String a, String b) {
  final parts = RegExp(r'\d+|\D+');
  final x = parts.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = parts.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final u = int.tryParse(x[i]), v = int.tryParse(y[i]);
    final c = u != null && v != null ? u.compareTo(v) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

T withZip<T>(String path, T Function(Archive) action) {
  final input = InputFileStream(path);
  try {
    return action(ZipDecoder().decodeStream(input));
  } finally {
    input.closeSync();
  }
}

List<String> zipPages(String path) => withZip(
  path,
  (archive) =>
      archive.files
          .where((f) => f.isFile && zipImageName(f.name))
          .map((f) => f.name)
          .toList()
        ..sort(naturalOrder),
);
Uint8List zipPage((String, String) args) => withZip(args.$1, (archive) {
  final page = archive.findFile(args.$2)!;
  if (page.size > 100 * 1024 * 1024) {
    throw const FormatException('画像サイズが大きすぎます');
  }
  return page.content;
});

class BookPages {
  BookPages(this.path, this.images, this.pdf) : loadImage = null;
  BookPages.folder(this.images, this.loadImage) : path = '', pdf = null;
  final String path;
  final List<String> images;
  final PdfDocument? pdf;
  final Future<Uint8List> Function(String)? loadImage;
  int get length => pdf?.pages.length ?? images.length;
  static Future<BookPages> open(String path, String name) async {
    if (p.extension(name).toLowerCase() == '.pdf') {
      final doc = await PdfDocument.openFile(path, useProgressiveLoading: true);
      if (doc.pages.isEmpty) {
        await doc.dispose();
        throw const FormatException('ページがありません');
      }
      return BookPages(path, [], doc);
    }
    final images = await compute(zipPages, path);
    if (images.isEmpty) throw const FormatException('表示できる画像がありません');
    return BookPages(path, images, null);
  }

  Future<Uint8List> read(int index, {double width = 1600}) async {
    final load = loadImage;
    if (load != null) return load(images[index]);
    if (pdf == null) return compute(zipPage, (path, images[index]));
    final document = pdf!;
    if (!document.pages[index].isLoaded) {
      await document.reloadPages(pageNumbersToReload: [index + 1]);
    }
    final page = document.pages[index];
    final scale = width / (page.width > page.height ? page.width : page.height);
    final raw = await page.render(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
    );
    if (raw == null) throw const FormatException('PDFページを表示できません');
    try {
      final image = await raw.createImage();
      try {
        return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      raw.dispose();
    }
  }

  Future<void> close() async {
    await pdf?.dispose();
  }
}

Future<Uint8List> bookCover(String path, String name) async {
  final book = await BookPages.open(path, name);
  try {
    return await book.read(0, width: 256);
  } finally {
    await book.close();
  }
}
