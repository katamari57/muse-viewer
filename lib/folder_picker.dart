import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const storage = MethodChannel('shelf/storage');

Future<String?> pickLocalFolder() => Platform.isAndroid
    ? storage.invokeMethod<String>('pick')
    : getDirectoryPath();

String localFolderName(String path) {
  final name = p.basename(path);
  return name.isEmpty ? path : name;
}
