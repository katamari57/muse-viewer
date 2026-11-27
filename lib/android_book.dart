import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'books.dart';

class AndroidBook {
  static const _channel = MethodChannel('shelf/book');
  static int _nextJob = 0;
  final String _job = (++_nextJob).toString();
  bool _closed = false;

  Future<BookPages> open(String name, Map<String, String> access) async {
    _checkOpen();
    final isPdf = p.extension(name).toLowerCase() == '.pdf';
    final info = (await _channel.invokeMapMethod<String, dynamic>('open', {
      ...access,
      'job': _job,
      'pdf': isPdf,
    }))!;
    _checkOpen();
    if (isPdf) {
      final document = await PdfDocument.openCustom(
        read: _read,
        fileSize: info['size'] as int,
        sourceName: access['id']!,
        maxSizeToCacheOnMemory: 0,
        useProgressiveLoading: true,
      );
      if (_closed || document.pages.isEmpty) {
        await document.dispose();
        _checkOpen();
        throw const FormatException('ページがありません');
      }
      return BookPages('', [], document);
    }
    final names = (info['pages'] as List).cast<String>();
    final indices = [
      for (var i = 0; i < names.length; i++)
        if (zipImageName(names[i])) i,
    ]..sort((a, b) => naturalOrder(names[a], names[b]));
    if (indices.isEmpty) throw const FormatException('表示できる画像がありません');
    return BookPages.folder(indices.map((i) => i.toString()).toList(), (
      i,
    ) async {
      _checkOpen();
      return (await _channel.invokeMethod<Uint8List>('page', {
        'job': _job,
        'index': int.parse(i),
      }))!;
    });
  }

  Future<int> _read(Uint8List target, int position, int size) async {
    var count = 0;
    while (count < size) {
      _checkOpen();
      final amount = math.min(size - count, 1024 * 1024);
      final data = (await _channel.invokeMethod<Uint8List>('range', {
        'job': _job,
        'offset': position + count,
        'size': amount,
      }))!;
      target.setRange(count, count + data.length, data);
      count += data.length;
      if (data.length < amount) break;
    }
    return count;
  }

  void _checkOpen() {
    if (_closed) throw StateError('読み込みを中止しました');
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _channel.invokeMethod<void>('close', {'job': _job});
  }
}
