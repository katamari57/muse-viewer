import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:book_viewer/books.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'renders PDF pages without measuring the whole document on open',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) async => Directory.systemTemp.path,
          );
      await pdfrxFlutterInitialize();
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/sample.pdf');
      final pdf = StringBuffer('%PDF-1.4\n');
      final offsets = <int>[];
      for (final object in [
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << >> >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 200] /Resources << >> >>',
      ]) {
        offsets.add(pdf.length);
        pdf.write('${offsets.length} 0 obj\n$object\nendobj\n');
      }
      final start = pdf.length;
      pdf.write('xref\n0 5\n0000000000 65535 f \n');
      for (final offset in offsets) {
        pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
      }
      pdf.write(
        'trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n$start\n%%EOF\n',
      );
      await file.writeAsBytes(ascii.encode(pdf.toString()));
      final book = await BookPages.open(file.path, 'sample.pdf');
      try {
        expect(book.length, 2);
        expect(book.pdf!.pages[1].isLoaded, isFalse);
        expect((await book.read(0, width: 120)).take(4), [137, 80, 78, 71]);
        expect(book.pdf!.pages[1].isLoaded, isFalse);
        expect((await book.read(1, width: 120)).take(4), [137, 80, 78, 71]);
        expect(book.pdf!.pages[1].height, 200);
      } finally {
        await book.close();
      }
    },
  );
}
