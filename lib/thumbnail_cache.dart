import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteBuffer;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class ThumbnailCache {
  static const defaultMiB = 256;
  static const capacities = [32, 64, 128, 256, 512, 1024, 2048];
  int capacityMiB = defaultMiB;
  Future<void> _pending = Future.value();
  Map<String, FileStat>? _files;
  int _size = 0;

  Future<void> setCapacity(int mib) {
    capacityMiB = mib;
    return _pending = _pending.then((_) async {
      try {
        final directory = await _directory();
        _files = null;
        await _index(directory);
        await _trim(capacityMiB * 1024 * 1024);
      } on Exception {
        _files = null;
      }
    });
  }

  Future<Directory> _directory() async {
    final root = await getApplicationCacheDirectory();
    return Directory(p.join(root.path, 'covers-v1'));
  }

  Future<Uint8List?> load(
    String id,
    Future<Uint8List?> Function()? generate, {
    bool Function()? needed,
  }) {
    final lookup = _locate(id);
    final result = _pending.then((_) async {
      if (needed?.call() == false) return null;
      try {
        final location = await lookup;
        if (location == null) return null;
        final (file, cached) = location;
        if (cached != null) return cached;
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.file && stat.size > 0) {
          return await file.readAsBytes();
        }
        if (generate == null || needed?.call() == false) return null;
        final source = await generate();
        if (source == null) return null;
        final data = await _compress(source);
        final directory = file.parent;
        await directory.create(recursive: true);
        await _index(directory);
        await _trim(capacityMiB * 1024 * 1024 - data.length);
        await file.writeAsBytes(data);
        _size -= _files![file.path]?.size ?? 0;
        _files![file.path] = await file.stat();
        _size += data.length;
        return data;
      } catch (_) {
        _files = null;
        return null;
      }
    });
    _pending = result.then((_) {});
    return lookup.then((location) => location?.$2 ?? result);
  }

  Future<(File, Uint8List?)?> _locate(String id) async {
    try {
      final directory = await _directory();
      final key = sha256.convert(utf8.encode(id));
      final file = File(p.join(directory.path, '$key.jpg'));
      final stat = await file.stat();
      final cached = stat.type == FileSystemEntityType.file && stat.size > 0
          ? await file.readAsBytes()
          : null;
      return (file, cached);
    } on Exception {
      return null;
    }
  }

  Future<void> _index(Directory directory) async {
    if (_files != null) return;
    final files = <String, FileStat>{};
    if (await directory.exists()) {
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is File && p.extension(entry.path) == '.jpg') {
          files[entry.path] = await entry.stat();
        }
      }
    }
    _size = files.values.fold(0, (size, stat) => size + stat.size);
    _files = files;
  }

  Future<void> _trim(int budget) async {
    if (_size <= budget) return;
    final files = _files!.entries.toList()
      ..sort((a, b) => a.value.modified.compareTo(b.value.modified));
    for (final entry in files) {
      if (_size <= budget) break;
      final file = File(entry.key);
      if (await file.exists()) await file.delete();
      _files!.remove(entry.key);
      _size -= entry.value.size;
    }
  }
}

Future<Uint8List> _compress(Uint8List encoded) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final scale = math.min(
        1.0,
        math.min(192 / descriptor.width, 256 / descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      try {
        final frame = (await codec.getNextFrame()).image;
        try {
          final rgba = (await frame.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          ))!;
          return await compute(_jpeg, (rgba.buffer, frame.width, frame.height));
        } finally {
          frame.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Uint8List _jpeg((ByteBuffer, int, int) data) => img.encodeJpg(
  img.Image.fromBytes(
    width: data.$2,
    height: data.$3,
    bytes: data.$1,
    numChannels: 4,
  ),
  quality: 65,
);
