import 'dart:io';

import 'package:book_viewer/muse_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'indexes all 15 media extensions from every depth under one root',
    () async {
      final directory = await Directory.systemTemp.createTemp('muse_scan_');
      addTearDown(() => directory.delete(recursive: true));
      final branch = await Directory(p.join(directory.path, 'branch')).create();
      final leaf = await Directory(p.join(branch.path, 'leaf')).create();
      final empty = await Directory(p.join(directory.path, 'empty')).create();
      final cases = {
        MuseKind.image: ['JPG', 'jpeg', 'png', 'gif', 'webp', 'bmp'],
        MuseKind.video: ['mp4', 'mov', 'webm', 'mkv'],
        MuseKind.audio: ['mp3', 'wav', 'm4a', 'flac', 'ogg'],
      };
      for (final extension in cases.values.expand((extensions) => extensions)) {
        final target = extension == 'JPG' ? directory : leaf;
        await File(p.join(target.path, 'sample.$extension')).writeAsBytes([1]);
      }
      await File(p.join(branch.path, 'skip.txt')).writeAsBytes([1]);

      final root = await MuseFolder.scan((
        path: directory.path,
        name: 'Root',
      ), cancelled: () => false);
      final indexedLeaf = root.children.first.children.single;
      expect(root.total, 15);
      expect(root.direct.single.kind, MuseKind.image);
      expect(root.items.length, 15);
      expect(root.children.last.path, empty.path);
      expect(root.children.last.total, 0);
      expect(indexedLeaf.trail.map((folder) => folder.name), [
        'Root',
        'branch',
        'leaf',
      ]);
      expect(indexedLeaf.direct.every((item) => item.folder == 'leaf'), isTrue);
      for (final entry in cases.entries) {
        expect(
          root.items.where((item) => item.kind == entry.key).length,
          entry.value.length,
        );
      }
    },
  );

  test('ignores books and prunes development and hidden directories', () async {
    final directory = await Directory.systemTemp.createTemp('muse_scan_');
    addTearDown(() => directory.delete(recursive: true));
    final visible = await Directory(p.join(directory.path, 'media')).create();
    final excluded = [
      '.git',
      '.dart_tool',
      'build',
      'BUILD',
      'node_modules',
      '.venv',
      'venv',
      '__pycache__',
      '.gradle',
      '.idea',
      '.vs',
      '.hidden',
    ];
    for (final name in excluded) {
      final parent = name == 'BUILD' ? visible : directory;
      final child = await Directory(p.join(parent.path, name)).create();
      await File(p.join(child.path, 'ignored.png')).create();
    }
    for (final extension in ['zip', 'cbz', 'PDF']) {
      final name = 'book.$extension';
      expect(MuseKind.fromName(name), isNull);
      await File(p.join(visible.path, name)).create();
    }
    await File(p.join(visible.path, 'kept.mp4')).create();

    final root = await MuseFolder.scan((
      path: directory.path,
      name: 'Root',
    ), cancelled: () => false);

    expect(root.children.single.name, 'media');
    expect(root.children.single.children, isEmpty);
    expect(root.total, 1);
    expect(root.skipped, 0);
    expect(root.items.single.name, 'kept.mp4');
  });
}
