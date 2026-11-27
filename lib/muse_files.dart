import 'dart:io';

import 'package:path/path.dart' as p;

import 'books.dart';
import 'windows_shares.dart';

enum MuseKind {
  image,
  video,
  audio;

  static MuseKind? fromName(String name) {
    if (isImage(name)) return image;
    return switch (p.extension(name).toLowerCase()) {
      '.mp4' || '.mov' || '.webm' || '.mkv' => video,
      '.mp3' || '.wav' || '.m4a' || '.flac' || '.ogg' => audio,
      _ => null,
    };
  }
}

typedef MuseRoot = ({String path, String name});
typedef MuseItem = ({
  String path,
  String name,
  String folder,
  MuseKind kind,
  DateTime modified,
  int size,
});

class MuseFolder {
  MuseFolder(this.path, this.name, [this.parent]);

  static const _excludedDirectories = {
    'build',
    'node_modules',
    'venv',
    '__pycache__',
  };

  final String path;
  final String name;
  final MuseFolder? parent;
  final children = <MuseFolder>[];
  final direct = <MuseItem>[];
  int total = 0;
  int skipped = 0;

  Iterable<MuseFolder> get trail sync* {
    if (parent case final folder?) yield* folder.trail;
    yield this;
  }

  Iterable<MuseItem> get items sync* {
    yield* direct;
    for (final folder in children) {
      yield* folder.items;
    }
  }

  static Future<MuseFolder> scan(
    MuseRoot root, {
    required bool Function() cancelled,
  }) async {
    final folder = MuseFolder(root.path, root.name);
    if (root.path.startsWith('smb://')) {
      final host = Uri.parse(root.path).host;
      final shares = await windowsShares(host)
          .timeout(const Duration(seconds: 35));
      for (final share in shares) {
        if (cancelled()) break;
        await folder._scanChild(
          p.windows.join(r'\\' + host, share),
          share,
          cancelled,
        );
      }
      folder._finish();
    } else {
      await folder._scan(cancelled);
    }
    return folder;
  }

  Future<void> _scan(bool Function() cancelled) async {
    await for (final entry in Directory(path).list(followLinks: false)) {
      if (cancelled()) return;
      final name = p.basename(entry.path);
      if (entry is Directory) {
        if (name.startsWith('.') ||
            _excludedDirectories.contains(name.toLowerCase())) {
          continue;
        }
        await _scanChild(entry.path, name, cancelled);
      } else if (entry is File) {
        final kind = MuseKind.fromName(name);
        if (kind == null) continue;
        try {
          final stat = await entry.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          direct.add((
            path: entry.path,
            name: name,
            folder: this.name,
            kind: kind,
            modified: stat.modified,
            size: stat.size,
          ));
        } on FileSystemException {
          skipped++;
        }
      }
    }
    _finish();
  }

  Future<void> _scanChild(
    String path,
    String name,
    bool Function() cancelled,
  ) async {
    final child = MuseFolder(path, name, this);
    try {
      await child._scan(cancelled);
    } on FileSystemException {
      child.skipped++;
      child._finish();
    }
    children.add(child);
  }

  void _finish() {
    children.sort((a, b) => naturalOrder(a.name, b.name));
    total = direct.length;
    for (final folder in children) {
      total += folder.total;
      skipped += folder.skipped;
    }
  }
}
