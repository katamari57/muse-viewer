import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_book.dart';
import 'books.dart';
import 'folder_picker.dart';
import 'muse_library.dart';
import 'reader.dart';
import 'thumbnail_cache.dart';
import 'windows_shares.dart';

export 'folder_picker.dart' show storage;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  if (Platform.isWindows) {
    MediaKit.ensureInitialized();
    runApp(const MuseApp());
  } else {
    runApp(const ShelfApp());
  }
}

class ShelfApp extends StatelessWidget {
  const ShelfApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'うちの書庫',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff286253)),
      scaffoldBackgroundColor: const Color(0xfff7f5ef),
    ),
    home: const Library(),
  );
}

typedef Entry = ({String id, String name, bool dir, int modified});

enum FolderOrder {
  name('名前順'),
  recent('最近開いた順'),
  modified('更新日時順'),
  random('ランダム');

  const FolderOrder(this.label);
  final String label;
}

enum FolderCardSize {
  standard('標準', 180, 205, 14, 1),
  compact('コンパクト', 132, 155, 10, 0.93),
  small('小', 102, 120, 8, 0.86);

  const FolderCardSize(
    this.label,
    this.width,
    this.height,
    this.spacing,
    this.scale,
  );

  final String label;
  final double width;
  final double height;
  final double spacing;
  final double scale;
}

bool remote(String id) => id.startsWith('smb://');
bool nativeId(String id) => remote(id) || id.startsWith('content:');
bool serverRoot(String id) => remote(id) && Uri.parse(id).path == '/';

class Library extends StatefulWidget {
  const Library({super.key});
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  final shelves = <Entry>[], trail = <Entry>[];
  final credentials = <String, (String, String)>{};
  final unsavedCredentials = <String>{};
  static const credentialChannel = MethodChannel('shelf/credentials');
  final selected = <String>{};
  final history = <String, int>{};
  FolderOrder order = FolderOrder.name;
  FolderCardSize cardSize = FolderCardSize.standard;
  bool editing = false;
  final thumbnails = ThumbnailCache();
  List<Entry> entries = [];
  bool loading = false, opening = false;
  String? error;
  int generation = 0;
  int coverRevision = 0;
  int thumbnailJob = 0;
  @override
  void initState() {
    super.initState();
    restore();
  }

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final savedOrder = prefs.getString('folderOrder');
    final savedCardSize = prefs.getString('folderCardSize');
    final savedHistory = prefs.getString('viewHistory');
    final capacity = prefs.getInt('thumbnailCapacity');
    if (capacity != null && ThumbnailCache.capacities.contains(capacity)) {
      unawaited(thumbnails.setCapacity(capacity));
    }
    if (savedHistory != null) {
      final decoded = Map<String, int>.from(jsonDecode(savedHistory) as Map);
      history.addEntries(
        decoded.entries.map(
          (entry) => MapEntry(historyKey(entry.key), entry.value),
        ),
      );
    }
    setState(() {
      order = FolderOrder.values.firstWhere(
        (item) => item.name == savedOrder,
        orElse: () => FolderOrder.name,
      );
      cardSize = FolderCardSize.values.firstWhere(
        (size) => size.name == savedCardSize,
        orElse: () => FolderCardSize.standard,
      );
      shelves.addAll(
        (prefs.getStringList('shelves') ?? []).map((v) {
          final a = jsonDecode(v);
          return (
            id: a[0] as String,
            name: a[1] as String,
            dir: true,
            modified: 0,
          );
        }),
      );
    });
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'shelves',
      shelves.map((s) => jsonEncode([s.id, s.name])).toList(),
    );
  }

  Future<List<String>?> fields(
    String title,
    List<String> labels, {
    String? help,
    String? initial,
  }) async {
    final values = List.filled(labels.length, '');
    if (initial != null) values[0] = initial;
    return showDialog<List<String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (help != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(help),
                ),
              for (int i = 0; i < labels.length; i++)
                TextFormField(
                  autofocus: i == 0,
                  initialValue: values[i],
                  obscureText: labels[i] == 'パスワード',
                  decoration: InputDecoration(labelText: labels[i]),
                  onChanged: (v) => values[i] = v,
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, values),
            child: const Text('開く'),
          ),
        ],
      ),
    );
  }

  Future<void> add(bool network) async {
    try {
      String? id;
      String? label;
      if (network) {
        final win = Platform.isWindows;
        final values = await fields(
          '共有フォルダー（SMB）',
          [
            'サーバー名またはIPアドレス',
            if (!win) ...['ユーザー名', 'パスワード'],
          ],
          help: win
              ? 'このPCの共有を見るなら、サーバー欄は空欄で開けます。別のPCやNASなら、その名前かIPアドレスを入力してください。'
              : '共有元のPCやNASの名前かIPアドレスと、共有に使うユーザー名・パスワードを入力してください。',
        );
        if (values == null) return;
        final input = values[0].trim();
        final host = win && input.isEmpty ? 'localhost' : input;
        if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$').hasMatch(host)) {
          throw const FormatException('サーバー名またはIPアドレスを確認してください');
        }
        label = host == 'localhost' ? 'このPCの共有' : host;
        id = Uri(scheme: 'smb', host: host, path: '/').toString();
        if (!win) setCredentials(id, (values[1], values[2]));
      } else {
        id = await pickLocalFolder();
        if (id == null) return;
        label = nativeId(id)
            ? Uri.parse(id).pathSegments.last.split(':').last.split('/').last
            : localFolderName(id);
      }
      final root = (
        id: id,
        name: label.isEmpty ? id : label,
        dir: true,
        modified: 0,
      );
      if (!mounted) return;
      if (!shelves.any((s) => s.id == id)) {
        setState(() => shelves.add(root));
        await save();
      }
      await enter(root, root: true);
    } catch (e) {
      notice(e);
    }
  }

  void notice(Object e) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> enter(Entry item, {bool root = false}) async {
    if (root && Platform.isAndroid && remote(item.id)) {
      final host = Uri.parse(item.id).host;
      if (!credentials.containsKey(host)) {
        try {
          final stored = await credentialChannel.invokeListMethod<String>(
            'load',
            {'host': host},
          );
          if (stored != null && stored.length == 2) {
            credentials[host] = (stored[0], stored[1]);
          }
        } on PlatformException catch (e) {
          notice(e.message ?? 'SMB認証情報を読み込めませんでした');
        }
      }
      if (!mounted) return;
      if (!credentials.containsKey(host)) {
        final values = await fields(item.name, ['ユーザー名', 'パスワード']);
        if (values == null) return;
        setCredentials(item.id, (values[0], values[1]));
      }
    }
    if (!mounted) return;
    setState(() {
      if (root) trail.clear();
      trail.add(item);
    });
    await refresh();
    if (mounted &&
        trail.isNotEmpty &&
        trail.last.id == item.id &&
        error == null) {
      unawaited(remember(item.id));
      if (root) await saveCredentials(item.id);
    }
  }

  Map<String, String> args(String id) {
    final auth = credentialsFor(id);
    return {'id': id, 'user': auth?.$1 ?? '', 'password': auth?.$2 ?? ''};
  }

  (String, String)? credentialsFor(String id) =>
      remote(id) ? credentials[Uri.parse(id).host] : null;

  void setCredentials(String id, (String, String) value) {
    final host = Uri.parse(id).host;
    credentials[host] = value;
    unsavedCredentials.add(host);
  }

  Future<void> saveCredentials(String id) async {
    if (!Platform.isAndroid || !remote(id)) return;
    final host = Uri.parse(id).host;
    final auth = credentials[host];
    if (auth == null || !unsavedCredentials.remove(host)) return;
    try {
      await credentialChannel.invokeMethod<void>('save', {
        'host': host,
        'user': auth.$1,
        'password': auth.$2,
      });
    } on PlatformException catch (e) {
      unsavedCredentials.add(host);
      notice(e.message ?? 'SMB認証情報を保存できませんでした');
    }
  }

  Future<void> changeCredentials() async {
    final root = trail.first;
    final values = await fields(root.name, [
      'ユーザー名',
      'パスワード',
    ], initial: credentialsFor(root.id)?.$1);
    if (values == null || !mounted || trail.isEmpty || trail.first != root) {
      return;
    }
    setCredentials(root.id, (values[0], values[1]));
    await refresh();
    if (mounted && trail.isNotEmpty && trail.first == root && error == null) {
      await saveCredentials(root.id);
    }
  }

  Future<void> refresh() async {
    final token = ++generation;
    setState(() {
      loading = true;
      entries = [];
      error = null;
    });
    try {
      final id = trail.last.id;
      final List<Entry> list;
      if (Platform.isWindows && remote(id)) {
        final host = Uri.parse(id).host;
        final names = await windowsShares(host)
            .timeout(const Duration(seconds: 35));
        list = [
          for (final name in names)
            (
              id: [r'\', host, name].join(r'\'),
              name: name,
              dir: true,
              modified: 0,
            ),
        ];
      } else if (nativeId(id)) {
        final rows = await storage
            .invokeListMethod<dynamic>('list', {
              ...args(id),
              'includeModified': order == FolderOrder.modified,
            })
            .timeout(const Duration(seconds: 35));
        list = [
          for (final row in rows!)
            (
              id: row['id'] as String,
              name: row['name'] as String,
              dir: row['dir'] as bool,
              modified: row['modified'] as int? ?? 0,
            ),
        ];
      } else {
        list = await Directory(id)
            .list(followLinks: false)
            .map(
              (f) => (
                id: f.path,
                name: p.basename(f.path),
                dir: f is Directory,
                modified: 0,
              ),
            )
            .toList()
            .timeout(const Duration(seconds: 35));
      }
      list.removeWhere(
        (e) =>
            (!e.dir && !supported(e.name)) ||
            (serverRoot(id) && e.name.endsWith(r'$')),
      );
      if (order == FolderOrder.modified && !nativeId(id)) {
        for (var i = 0; i < list.length; i += 16) {
          if (!mounted || token != generation) return;
          final batch = await Future.wait(
            list.skip(i).take(16).map((entry) async {
              final stat = await FileStat.stat(entry.id);
              return (
                id: entry.id,
                name: entry.name,
                dir: entry.dir,
                modified: stat.type == FileSystemEntityType.notFound
                    ? 0
                    : stat.modified.millisecondsSinceEpoch,
              );
            }),
          ).timeout(const Duration(seconds: 15));
          list.setRange(i, i + batch.length, batch);
        }
      }
      if (mounted && token == generation) {
        sortEntries(list);
        setState(() => entries = list);
      }
    } catch (e) {
      if (mounted && token == generation) {
        final current = trail.last.id;
        final hint =
            Platform.isWindows && (remote(current) || current.startsWith(r'\\'))
            ? '\n認証が必要な場合は、エクスプローラーで同じサーバーを開いて資格情報を入力してください。'
            : '';
        setState(() => error = 'フォルダーを読み込めませんでした。$hint\n$e');
      }
    } finally {
      if (mounted && token == generation) setState(() => loading = false);
    }
  }

  void back() {
    generation++;
    setState(() {
      trail.removeLast();
      loading = false;
      error = null;
      entries = [];
    });
    if (trail.isNotEmpty) refresh();
  }

  void sortEntries(List<Entry> list) {
    if (order == FolderOrder.random) {
      final images = <Entry>[];
      list.removeWhere((entry) {
        if (entry.dir || !isImage(entry.name)) return false;
        images.add(entry);
        return true;
      });
      list.shuffle();
      list.addAll(images..sort((a, b) => naturalOrder(a.name, b.name)));
      return;
    }
    list.sort((a, b) {
      final byTime = switch (order) {
        FolderOrder.recent => (history[historyKey(b.id)] ?? 0).compareTo(
          history[historyKey(a.id)] ?? 0,
        ),
        FolderOrder.modified => b.modified.compareTo(a.modified),
        _ => 0,
      };
      if (byTime != 0) return byTime;
      if (a.dir != b.dir) return a.dir ? -1 : 1;
      return naturalOrder(a.name, b.name);
    });
  }

  Future<void> changeOrder(FolderOrder next) async {
    setState(() {
      order = next;
      coverRevision++;
      if (next != FolderOrder.modified) sortEntries(entries);
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('folderOrder', next.name);
    if (mounted &&
        trail.isNotEmpty &&
        order == next &&
        next == FolderOrder.modified) {
      await refresh();
    }
  }

  Future<void> changeCardSize(FolderCardSize size) async {
    setState(() => cardSize = size);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('folderCardSize', size.name);
  }

  Future<void> remember(String id) async {
    final key = historyKey(id);
    history.remove(key);
    history[key] = DateTime.now().microsecondsSinceEpoch;
    if (history.length > 5000) history.remove(history.keys.first);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('viewHistory', jsonEncode(history));
  }

  String historyKey(String id) => nativeId(id) ? id : p.normalize(id);

  void setEditing(bool value) {
    setState(() {
      editing = value;
      selected.clear();
    });
  }

  void selectShortcut(String id) {
    setState(() {
      if (!selected.remove(id)) selected.add(id);
    });
  }

  Future<void> deleteShortcuts() async {
    setState(() {
      shelves.removeWhere((item) => selected.contains(item.id));
      selected.clear();
      if (shelves.isEmpty) editing = false;
    });
    await save();
  }

  Future<void> editShortcut(String action) async {
    final id = selected.single;
    if (action == 'rename') {
      final shortcut = shelves.firstWhere((entry) => entry.id == id);
      final result = await fields('ショートカット名', ['表示名'], initial: shortcut.name);
      final name = result?.first.trim();
      if (!mounted || name == null || name.isEmpty) return;
      final index = shelves.indexWhere((entry) => entry.id == id);
      if (index < 0) return;
      setState(
        () => shelves[index] = (id: id, name: name, dir: true, modified: 0),
      );
    } else {
      final index = shelves.indexWhere((entry) => entry.id == id);
      final next = index + (action == 'earlier' ? -1 : 1);
      if (index < 0 || next < 0 || next >= shelves.length) return;
      setState(() => shelves.insert(next, shelves.removeAt(index)));
    }
    await save();
  }

  Future<void> configureCache() async {
    final capacity = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('サムネイルの保存上限'),
        children: [
          for (final mib in ThumbnailCache.capacities)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, mib),
              child: Row(
                children: [
                  Icon(
                    mib == thumbnails.capacityMiB
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  const SizedBox(width: 12),
                  Text('$mib MiB'),
                ],
              ),
            ),
        ],
      ),
    );
    if (capacity == null || !mounted) return;
    unawaited(thumbnails.setCapacity(capacity));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('thumbnailCapacity', capacity);
  }

  Future<void> toggleFavorite() async {
    final current = trail.last;
    final existing = shelves.indexWhere((e) => e.id == current.id);
    setState(() {
      if (existing >= 0) {
        shelves.removeAt(existing);
      } else {
        shelves.add(current);
      }
    });
    await save();
  }

  Future<Uint8List> imageBytes(
    String id,
    Map<String, String> access, {
    bool thumbnail = false,
    String? job,
  }) async {
    const limit = 16 * 1024 * 1024;
    if (!nativeId(id)) {
      final file = File(id);
      if (thumbnail && await file.length() > limit) {
        throw const FormatException('サムネイル取得のサイズ上限を超えました');
      }
      return file.readAsBytes();
    }
    final file = File(
      (await storage.invokeMethod<String>('copy', {
        ...access,
        'id': id,
        'thumbnailJob': ?job,
        if (thumbnail) 'maxBytes': limit,
      }))!,
    );
    try {
      return await file.readAsBytes();
    } finally {
      await file.delete();
    }
  }

  Future<Uint8List?> loadCover(
    Entry entry,
    Map<String, String> access,
    bool Function() needed,
  ) {
    final key = entry.dir ? 'folder:${entry.id}' : entry.id;
    return thumbnails.load(
      key,
      access.isEmpty
          ? null
          : () async {
              if (!entry.dir) return generateCover(entry, access, needed);
              final cover = await firstFolderImage(entry.id, access, needed);
              if (cover == null || !needed()) return null;
              return generateCover(cover, {...access, 'id': cover.id}, needed);
            },
      needed: needed,
    );
  }

  Future<Entry?> firstFolderImage(
    String folder,
    Map<String, String> access,
    bool Function() needed,
  ) async {
    Entry? first;
    void consider(String id, String name) {
      if (!isImage(name)) return;
      final current = first;
      if (current != null) {
        final order = naturalOrder(name, current.name);
        if (order > 0 || (order == 0 && name.compareTo(current.name) >= 0)) {
          return;
        }
      }
      first = (id: id, name: name, dir: false, modified: 0);
    }

    if (nativeId(folder)) {
      final rows = await storage
          .invokeListMethod<dynamic>('list', access)
          .timeout(const Duration(seconds: 35));
      if (!needed()) return null;
      for (final row in rows ?? []) {
        if (row['dir'] == false) {
          consider(row['id'] as String, row['name'] as String);
        }
      }
    } else {
      await for (final file in Directory(
        folder,
      ).list(followLinks: false).timeout(const Duration(seconds: 35))) {
        if (!needed()) return null;
        if (file is File) consider(file.path, p.basename(file.path));
      }
    }
    return first;
  }

  Future<Uint8List> generateCover(
    Entry entry,
    Map<String, String> access,
    bool Function() needed,
  ) async {
    if (!nativeId(entry.id)) {
      return isImage(entry.name)
          ? imageBytes(entry.id, access, thumbnail: true)
          : bookCover(entry.id, entry.name);
    }
    if (!isImage(entry.name)) {
      final source = AndroidBook();
      final monitor = Timer.periodic(const Duration(milliseconds: 200), (
        timer,
      ) {
        if (needed()) return;
        timer.cancel();
        unawaited(source.close());
      });
      BookPages? book;
      try {
        book = await source.open(entry.name, access);
        if (!needed()) throw StateError('サムネイル取得を中止しました');
        return await book.read(0, width: 256);
      } finally {
        monitor.cancel();
        try {
          await book?.close();
        } finally {
          await source.close();
        }
      }
    }
    final job = (++thumbnailJob).toString();
    final monitor = Timer.periodic(const Duration(milliseconds: 200), (timer) {
      if (needed()) return;
      timer.cancel();
      unawaited(
        storage
            .invokeMethod<void>('cancelCover', job)
            .onError<PlatformException>((_, _) {}),
      );
    });
    File? file;
    try {
      final path = await storage.invokeMethod<String>('copy', {
        ...access,
        'thumbnailJob': job,
        'maxBytes': 16 * 1024 * 1024,
      });
      file = File(path!);
      if (!needed()) throw StateError('サムネイル取得を中止しました');
      return await file.readAsBytes();
    } finally {
      monitor.cancel();
      if (file != null) await file.delete();
    }
  }

  ReaderSource readerSource(Entry item, Entry folder, List<Entry> images) {
    final access = args(item.id);
    final standalone = isImage(item.name);
    final native = nativeId(item.id) && !standalone ? AndroidBook() : null;
    final imageJobs = <String>{};
    var closed = false;

    return (
      name: standalone ? folder.name : item.name,
      bookId: historyKey(standalone ? folder.id : item.id),
      initialPage: standalone
          ? images.indexWhere((entry) => entry.id == item.id)
          : 0,
      load: () async {
        final book = standalone
            ? BookPages.folder(images.map((entry) => entry.id).toList(), (
                id,
              ) async {
                if (closed) throw StateError('読み込みを中止しました');
                if (!nativeId(id)) return imageBytes(id, access);
                final job = (++thumbnailJob).toString();
                imageJobs.add(job);
                try {
                  return await imageBytes(id, access, job: job);
                } finally {
                  imageJobs.remove(job);
                }
              })
            : native != null
            ? await native.open(item.name, access)
            : await BookPages.open(item.id, item.name);
        if (mounted && !closed) unawaited(remember(item.id));
        return book;
      },
      cancel: () {
        closed = true;
        if (native != null) unawaited(native.close());
        for (final job in imageJobs) {
          unawaited(storage.invokeMethod<void>('cancelCover', job));
        }
      },
    );
  }

  Future<void> read(Entry item) async {
    if (opening) return;
    final folder = trail.last;
    final images = <Entry>[];
    final queue = <Entry>[];
    for (final entry in entries) {
      if (entry.dir) continue;
      if (isImage(entry.name)) {
        if (images.isEmpty) queue.add(entry);
        images.add(entry);
      } else {
        queue.add(entry);
      }
    }
    images.sort((a, b) => naturalOrder(a.name, b.name));
    final startingAt = queue.indexWhere(
      (entry) => isImage(item.name) ? isImage(entry.name) : entry.id == item.id,
    );

    setState(() => opening = true);
    try {
      final current = readerSource(item, folder, images);
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => Reader(
            source: current,
            following: [
              for (final entry in queue.skip(startingAt + 1))
                () => readerSource(
                  isImage(entry.name) ? images.first : entry,
                  folder,
                  images,
                ),
            ],
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          opening = false;
          coverRevision++;
          if (order == FolderOrder.recent) sortEntries(entries);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = trail.isEmpty;
    final size = home ? FolderCardSize.standard : cardSize;
    final list = home ? shelves : entries;
    return PopScope(
      canPop: home && !editing,
      onPopInvokedWithResult: (popped, result) {
        if (!popped && editing) {
          setEditing(false);
        } else if (!popped && !home) {
          back();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: const Color(0xfff7f5ef),
          leading: editing
              ? IconButton(
                  onPressed: () => setEditing(false),
                  icon: const Icon(Icons.close),
                  tooltip: '編集を終了',
                )
              : home
              ? null
              : IconButton(
                  onPressed: back,
                  icon: const Icon(Icons.arrow_back),
                  tooltip: '戻る',
                ),
          title: Text(
            editing
                ? '${selected.length}件を選択'
                : home
                ? 'うちの書庫'
                : trail.last.name,
          ),
          actions: [
            if (editing) ...[
              if (selected.length == 1)
                PopupMenuButton<String>(
                  tooltip: 'ショートカットの操作',
                  onSelected: editShortcut,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('名前を変更')),
                    PopupMenuItem(value: 'earlier', child: Text('前に移動')),
                    PopupMenuItem(value: 'later', child: Text('後ろに移動')),
                  ],
                ),
              IconButton(
                onPressed: selected.isEmpty ? null : deleteShortcuts,
                icon: const Icon(Icons.delete_outline),
                tooltip: '選択したショートカットを削除',
              ),
            ],
            if (home && !editing)
              IconButton(
                onPressed: configureCache,
                icon: const Icon(Icons.storage_outlined),
                tooltip: 'サムネイルの保存上限',
              ),
            if (home && !editing && shelves.isNotEmpty)
              IconButton(
                onPressed: () => setEditing(true),
                icon: const Icon(Icons.edit_outlined),
                tooltip: '書架を編集',
              ),
            if (!home)
              PopupMenuButton<FolderOrder>(
                tooltip: '並び替え（${order.label}）',
                icon: const Icon(Icons.sort),
                initialValue: order,
                onSelected: changeOrder,
                itemBuilder: (_) => [
                  for (final item in FolderOrder.values)
                    PopupMenuItem(value: item, child: Text(item.label)),
                ],
              ),
            if (!home)
              PopupMenuButton<FolderCardSize>(
                tooltip: 'カードサイズ（${cardSize.label}）',
                icon: const Icon(Icons.grid_view),
                initialValue: cardSize,
                onSelected: changeCardSize,
                itemBuilder: (_) => [
                  for (final size in FolderCardSize.values)
                    PopupMenuItem(value: size, child: Text(size.label)),
                ],
              ),
            if (!home)
              IconButton(
                onPressed: toggleFavorite,
                icon: Icon(
                  shelves.any((e) => e.id == trail.last.id)
                      ? Icons.star
                      : Icons.star_outline,
                ),
                tooltip: shelves.any((e) => e.id == trail.last.id)
                    ? '書架から外す'
                    : 'お気に入りに追加',
              ),
            if (!home && Platform.isAndroid && remote(trail.first.id))
              IconButton(
                onPressed: changeCredentials,
                icon: const Icon(Icons.key),
                tooltip: 'SMB認証を変更',
              ),
            if (!home)
              IconButton(
                onPressed: refresh,
                icon: const Icon(Icons.refresh),
                tooltip: '再読み込み',
              ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (home && !editing)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () => add(false),
                      icon: const Icon(Icons.create_new_folder_outlined),
                      label: const Text('端末のフォルダー'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => add(true),
                      icon: const Icon(Icons.dns_outlined),
                      label: const Text('共有フォルダー'),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(error!),
                      ),
                    )
                  : list.isEmpty
                  ? Center(
                      child: Text(
                        home ? '読書したいフォルダーを追加してください' : 'このフォルダーには本がありません',
                      ),
                    )
                  : GridView.builder(
                      scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                      padding: EdgeInsets.all(size.spacing + 2),
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: size.width,
                        mainAxisExtent: size.height,
                        mainAxisSpacing: size.spacing,
                        crossAxisSpacing: size.spacing,
                      ),
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final e = list[i];
                        final checked = editing && selected.contains(e.id);
                        final auth = credentialsFor(e.id);
                        final access = home && remote(e.id) && auth == null
                            ? const <String, String>{}
                            : {
                                'id': e.id,
                                'user': auth?.$1 ?? '',
                                'password': auth?.$2 ?? '',
                              };
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: editing
                                ? () => selectShortcut(e.id)
                                : opening
                                ? null
                                : () => e.dir ? enter(e, root: home) : read(e),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: ColoredBox(
                                    color: checked
                                        ? Theme.of(context)
                                              .colorScheme
                                              .primaryContainer
                                        : e.dir
                                        ? const Color(0xffdbe8dd)
                                        : const Color(0xffeae1d3),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (serverRoot(e.id))
                                          Icon(
                                            Icons.dns_outlined,
                                            size: 50 * size.scale,
                                          )
                                        else
                                          _Cover(
                                            key: ValueKey((
                                              e.id,
                                              coverRevision,
                                            )),
                                            entry: e,
                                            scale: size.scale,
                                            load: (needed) => loadCover(
                                              e,
                                              access,
                                              () => needed() && !opening,
                                            ),
                                          ),
                                        if (editing)
                                          Positioned(
                                            top: 8,
                                            right: 8,
                                            child: Icon(
                                              checked
                                                  ? Icons.check_circle
                                                  : Icons
                                                        .radio_button_unchecked,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: EdgeInsets.all(10 * size.scale),
                                  child: Text(
                                    e.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 14 * size.scale),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Cover extends StatefulWidget {
  const _Cover({
    super.key,
    required this.entry,
    required this.load,
    required this.scale,
  });
  final Entry entry;
  final Future<Uint8List?> Function(bool Function()) load;
  final double scale;
  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  late final future = widget.load(() => mounted);
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: future,
    builder: (_, s) {
      final data = s.data;
      if (data != null) {
        return Padding(
          padding: EdgeInsets.all(widget.entry.dir ? 8 * widget.scale : 0),
          child: Image.memory(data, fit: BoxFit.contain),
        );
      }
      if (widget.entry.dir) {
        return Icon(
          s.connectionState == ConnectionState.done
              ? Icons.hide_image_outlined
              : Icons.folder_outlined,
          size: 50 * widget.scale,
          semanticLabel: s.connectionState == ConnectionState.done
              ? 'フォルダーの表紙画像なし'
              : 'フォルダー',
        );
      }
      return Center(
        child: Text(
          p.extension(widget.entry.name).substring(1).toUpperCase(),
          style: TextStyle(fontSize: 14 * widget.scale),
        ),
      );
    },
  );
}
