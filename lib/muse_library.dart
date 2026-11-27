import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'books.dart';
import 'folder_picker.dart';
import 'muse_files.dart';
import 'muse_viewers.dart';
import 'thumbnail_cache.dart';

const _title = 'Muse成果物ビューア';
const _background = Color(0xff15111b);
const _surface = Color(0xff241929);
const _border = Color(0xff49374e);
const _accent = Color(0xffd08ce5);
const _selected = Color(0xff652979);

class MuseApp extends StatelessWidget {
  const MuseApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: _title,
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff8e44ad),
        brightness: Brightness.dark,
        primary: _accent,
        surface: _surface,
      ),
      scaffoldBackgroundColor: _background,
    ),
    home: const _MuseLibrary(),
  );
}

enum _Section { home, library, favorites }

enum _Order {
  newest('新しい順'),
  oldest('古い順'),
  name('名前順');

  const _Order(this.label);
  final String label;

  int compare(MuseItem a, MuseItem b) {
    final byDate = switch (this) {
      newest => b.modified.compareTo(a.modified),
      oldest => a.modified.compareTo(b.modified),
      name => 0,
    };
    if (byDate != 0) return byDate;
    final byName = naturalOrder(a.name, b.name);
    return byName != 0 ? byName : a.path.compareTo(b.path);
  }
}

class _MuseLibrary extends StatefulWidget {
  const _MuseLibrary();

  @override
  State<_MuseLibrary> createState() => _MuseLibraryState();
}

class _MuseLibraryState extends State<_MuseLibrary> {
  final cache = ThumbnailCache();
  final roots = <MuseRoot>[];
  final expanded = <String>{};
  final favorites = <String>{};
  final search = TextEditingController();
  final grid = ScrollController();
  late final Future<SharedPreferences> settings;
  _Section section = _Section.home;
  _Order order = _Order.newest;
  MuseRoot? activeRoot;
  MuseFolder? scope;
  bool recursive = true;
  bool loading = false;
  bool ready = false;
  bool picking = false;
  int scanId = 0;
  String? error;

  @override
  void initState() {
    super.initState();
    settings = SharedPreferences.getInstance();
    unawaited(restore());
  }

  Future<void> restore() async {
    try {
      final prefs = await settings;
      if (!mounted) return;
      for (final raw in prefs.getStringList('shelves') ?? const <String>[]) {
        try {
          final [String path, String name] = jsonDecode(raw) as List;
          if (!path.startsWith('content:')) roots.add((path: path, name: name));
        } catch (_) {
          // A malformed shortcut should not prevent the other roots loading.
        }
      }
      favorites.addAll(prefs.getStringList('museFavorites') ?? []);
      final size = prefs.getInt('thumbnailCapacity');
      if (size != null && ThumbnailCache.capacities.contains(size)) {
        unawaited(cache.setCapacity(size));
      }
    } catch (e) {
      notice('登録済みフォルダーを読み込めませんでした。$e');
    } finally {
      if (mounted) setState(() => ready = true);
    }
  }

  @override
  void dispose() {
    scanId++;
    search.dispose();
    grid.dispose();
    super.dispose();
  }

  Future<void> saveRoots() async {
    final prefs = await settings;
    final saved = await prefs.setStringList(
      'shelves',
      roots.map((root) => jsonEncode([root.path, root.name])).toList(),
    );
    if (!saved) throw StateError('設定を保存できませんでした');
  }

  void notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> addRoot() async {
    if (picking || !ready) return;
    setState(() => picking = true);
    try {
      final path = await pickLocalFolder();
      if (path == null || !mounted) return;
      final index = roots.indexWhere((root) => p.equals(root.path, path));
      if (index >= 0) {
        await openRoot(roots[index]);
        return;
      }
      final root = (path: path, name: localFolderName(path));
      setState(() => roots.add(root));
      await saveRoots();
      if (mounted) await openRoot(root);
    } catch (e) {
      notice('フォルダーを登録できませんでした。$e');
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> removeRoot(MuseRoot root) async {
    setState(() {
      roots.remove(root);
      if (activeRoot == root) {
        scanId++;
        activeRoot = null;
        scope = null;
        loading = false;
        error = null;
      }
    });
    try {
      await saveRoots();
    } catch (e) {
      notice('登録の解除を保存できませんでした。$e');
    }
  }

  Future<void> openRoot(
    MuseRoot root, {
    bool refresh = false,
    _Section target = _Section.library,
  }) async {
    if (!refresh && activeRoot == root && scope != null) {
      selectScope(scope!.trail.first, target: target);
      return;
    }
    final previous = refresh && activeRoot == root
        ? scope?.trail.map((f) => f.path).toList()
        : null;
    final token = ++scanId;
    setState(() {
      if (activeRoot != root) search.clear();
      activeRoot = root;
      scope = null;
      section = target;
      loading = true;
      error = null;
      expanded.add(root.path);
    });
    try {
      final indexed = await MuseFolder.scan(
        root,
        cancelled: () => token != scanId,
      );
      if (!mounted || token != scanId) return;
      var selected = indexed;
      for (final path in previous?.skip(1) ?? const <String>[]) {
        final child = selected.children
            .where((child) => child.path == path)
            .firstOrNull;
        if (child == null) break;
        selected = child;
      }
      if (section == _Section.home) {
        setState(() => scope = selected);
      } else {
        selectScope(selected, target: section);
      }
    } catch (e) {
      if (mounted && token == scanId) {
        setState(() => error = 'フォルダーを読み込めませんでした。\n$e');
      }
    } finally {
      if (mounted && token == scanId) setState(() => loading = false);
    }
  }

  void selectScope(MuseFolder folder, {_Section target = _Section.library}) {
    setState(() {
      scope = folder;
      section = target;
      expanded.addAll(folder.trail.map((node) => node.path));
    });
    resetGrid();
  }

  void navigate(_Section target) {
    if (target != _Section.home && activeRoot == null && roots.isNotEmpty) {
      unawaited(openRoot(roots.first, target: target));
    } else {
      setState(() => section = target);
      resetGrid();
    }
  }

  void resetGrid() {
    if (grid.hasClients) grid.jumpTo(0);
  }

  Future<void> toggleFavorite(MuseItem item) async {
    setState(() {
      if (!favorites.remove(item.path)) favorites.add(item.path);
    });
    try {
      final prefs = await settings;
      if (!await prefs.setStringList('museFavorites', favorites.toList())) {
        throw StateError('設定を保存できませんでした');
      }
    } catch (e) {
      notice('お気に入りを保存できませんでした。$e');
    }
  }

  Future<void> openItem(MuseItem item, List<MuseItem> visible) async {
    final images = item.kind == MuseKind.image
        ? visible.where((item) => item.kind == MuseKind.image).toList()
        : const <MuseItem>[];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => switch (item.kind) {
          MuseKind.image => MuseImageViewer(
            images: images,
            start: images.indexOf(item),
          ),
          MuseKind.video || MuseKind.audio => MusePlayback(item: item),
        },
      ),
    );
  }

  Widget navTile(
    _Section target,
    IconData icon,
    String label,
    VoidCallback? close,
  ) {
    return ListTile(
      dense: true,
      selected: section == target,
      selectedColor: Colors.white,
      selectedTileColor: _selected,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      leading: Icon(icon),
      title: Text(label),
      onTap: () {
        close?.call();
        navigate(target);
      },
    );
  }

  List<Widget> treeRows(
    MuseRoot root,
    MuseFolder? node,
    VoidCallback? close, [
    int depth = 0,
  ]) {
    final path = node?.path ?? root.path;
    final name = node?.name ?? root.name;
    final children = node?.children ?? const <MuseFolder>[];
    final isOpen = expanded.contains(path);
    final selected = section != _Section.home && scope?.path == path;
    return [
      Padding(
        padding: EdgeInsets.only(left: math.min(depth, 6) * 13.0),
        child: Material(
          color: selected ? _selected : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          child: Row(
            children: [
              SizedBox(
                width: 27,
                child: children.isEmpty
                    ? null
                    : IconButton(
                        padding: EdgeInsets.zero,
                        tooltip: isOpen ? '折りたたむ' : '展開する',
                        iconSize: 16,
                        icon: Icon(
                          isOpen ? Icons.expand_more : Icons.chevron_right,
                        ),
                        onPressed: () => setState(() {
                          if (!expanded.remove(path)) expanded.add(path);
                        }),
                      ),
              ),
              Expanded(
                child: Tooltip(
                  message: name,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(7),
                    onTap: () {
                      close?.call();
                      if (node == null) {
                        unawaited(openRoot(root));
                      } else {
                        selectScope(node);
                      }
                    },
                    child: SizedBox(
                      height: 36,
                      child: Row(
                        children: [
                          Icon(
                            isOpen && children.isNotEmpty
                                ? Icons.folder_open
                                : Icons.folder_outlined,
                            size: 20,
                            color: _accent,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              name,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      if (isOpen)
        for (final child in children)
          ...treeRows(root, child, close, depth + 1),
    ];
  }

  Widget sidebar([VoidCallback? close]) {
    final indexed = scope?.trail.first;
    return Material(
      color: _surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 16, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            navTile(_Section.home, Icons.home_outlined, 'ホーム', close),
            navTile(_Section.library, Icons.folder_open_outlined, '成果物', close),
            navTile(_Section.favorites, Icons.favorite_border, 'お気に入り', close),
            const Divider(color: _border, height: 25),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Row(
                children: [
                  const Expanded(child: Text('登録フォルダー')),
                  IconButton(
                    tooltip: '端末のフォルダーを登録',
                    icon: const Icon(Icons.create_new_folder_outlined),
                    onPressed: !ready || picking
                        ? null
                        : () {
                            close?.call();
                            unawaited(addRoot());
                          },
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final root in roots)
                    ...treeRows(
                      root,
                      root == activeRoot ? indexed : null,
                      close,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget home() => Padding(
    padding: const EdgeInsets.all(22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 18,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'ホーム',
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
            ),
            FilledButton.icon(
              onPressed: ready && !picking ? addRoot : null,
              icon: const Icon(Icons.create_new_folder_outlined),
              label: const Text('端末のフォルダー'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        if (!ready)
          const LinearProgressIndicator()
        else if (roots.isEmpty)
          const Expanded(child: Center(child: Text('成果物が入っているフォルダーを登録してください。')))
        else
          Expanded(
            child: ListView.separated(
              itemCount: roots.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, index) {
                final root = roots[index];
                return Card(
                  color: _surface,
                  child: ListTile(
                    leading: const Icon(Icons.folder_outlined, color: _accent),
                    title: Text(root.name),
                    subtitle: Text(
                      root.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: '登録を解除',
                      onPressed: () => removeRoot(root),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    onTap: () => openRoot(root),
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );

  Widget breadcrumbs(MuseFolder folder) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    reverse: true,
    child: Row(
      children: [
        const Icon(Icons.folder_outlined, size: 31, color: _accent),
        const SizedBox(width: 7),
        for (final node in folder.trail) ...[
          if (node.parent != null)
            const Icon(Icons.chevron_right, color: _accent),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: node == folder ? _selected : null,
              textStyle: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => selectScope(node, target: section),
            child: Text(node.name),
          ),
        ],
      ],
    ),
  );

  Widget chips(MuseFolder folder) {
    final trail = folder.trail.toList();
    final root = trail.first;
    final branch = trail.skip(1).firstOrNull;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final node in [root, ...root.children])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                avatar: const Icon(Icons.folder_outlined, size: 17),
                label: Text(
                  '${node == root ? 'すべて' : node.name}   ${node.total}',
                ),
                selected: node == (branch ?? root),
                showCheckmark: false,
                selectedColor: _selected,
                backgroundColor: _surface,
                side: const BorderSide(color: _border),
                onSelected: (_) => selectScope(node, target: section),
              ),
            ),
        ],
      ),
    );
  }

  Widget toolbar(MuseFolder folder, int shown) {
    return Wrap(
      spacing: 15,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.collections_outlined, color: _accent),
            const SizedBox(width: 7),
            Text('この階層以下の成果物 ${folder.total}件'),
          ],
        ),
        Material(
          color: recursive ? _selected : _surface,
          shape: StadiumBorder(
            side: BorderSide(color: recursive ? _accent : _border),
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => setRecursive(!recursive),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('サブフォルダーを含む'),
                  const SizedBox(width: 7),
                  Switch(value: recursive, onChanged: setRecursive),
                ],
              ),
            ),
          ),
        ),
        Text('直下 ${folder.direct.length}件 → 含めると ${folder.total}件'),
        DropdownButton<_Order>(
          value: order,
          underline: const SizedBox.shrink(),
          borderRadius: BorderRadius.circular(8),
          items: [
            for (final item in _Order.values)
              DropdownMenuItem(value: item, child: Text(item.label)),
          ],
          onChanged: (value) {
            if (value == null) return;
            setState(() => order = value);
            resetGrid();
          },
        ),
        if (section == _Section.favorites || search.text.trim().isNotEmpty)
          Text('表示 $shown件', style: const TextStyle(color: _accent)),
        IconButton(
          tooltip: '再スキャン',
          onPressed: () =>
              openRoot(activeRoot!, refresh: true, target: section),
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }

  void setRecursive(bool value) {
    setState(() => recursive = value);
    resetGrid();
  }

  Widget library() {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error case final message?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () =>
                    openRoot(activeRoot!, refresh: true, target: section),
                child: const Text('再スキャン'),
              ),
            ],
          ),
        ),
      );
    }
    final folder = scope;
    if (folder == null) {
      return Center(
        child: TextButton(
          onPressed: () => navigate(_Section.home),
          child: const Text('ホームでフォルダーを登録'),
        ),
      );
    }
    final query = search.text.trim().toLowerCase();
    final items =
        (recursive ? folder.items : folder.direct)
            .where(
              (item) =>
                  section != _Section.favorites ||
                  favorites.contains(item.path),
            )
            .where((item) => item.name.toLowerCase().contains(query))
            .toList()
          ..sort(order.compare);
    final multipleFolders =
        items.map((item) => p.dirname(item.path)).toSet().length > 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (section == _Section.favorites)
            const Text(
              'お気に入り',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
          Align(alignment: Alignment.centerLeft, child: breadcrumbs(folder)),
          const SizedBox(height: 10),
          TextField(
            controller: search,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'ファイル名で検索…',
              prefixIcon: const Icon(Icons.search),
              filled: true,
              fillColor: _surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onChanged: (_) {
              setState(() {});
              resetGrid();
            },
          ),
          const SizedBox(height: 10),
          chips(folder),
          toolbar(folder, items.length),
          if (folder.skipped > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '読み込めなかったフォルダー・ファイル ${folder.skipped}件',
                style: const TextStyle(color: _accent),
              ),
            ),
          const SizedBox(height: 5),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      section == _Section.favorites
                          ? 'この表示範囲にお気に入りはありません。'
                          : '表示できる成果物がありません。',
                    ),
                  )
                : GridView.builder(
                    controller: grid,
                    padding: const EdgeInsets.only(bottom: 16),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 246,
                          mainAxisSpacing: 9,
                          crossAxisSpacing: 9,
                          childAspectRatio: 1.53,
                        ),
                    itemCount: items.length,
                    itemBuilder: (_, index) {
                      final item = items[index];
                      return _Tile(
                        key: ValueKey(item),
                        item: item,
                        cache: cache,
                        tagged: multipleFolders,
                        favorite: favorites.contains(item.path),
                        onFavorite: () => toggleFavorite(item),
                        onOpen: () => openItem(item, items),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      final compact = constraints.maxWidth < 690;
      return Scaffold(
        appBar: compact
            ? AppBar(title: const Text(_title), backgroundColor: _surface)
            : null,
        drawer: compact
            ? Drawer(
                child: Builder(
                  builder: (context) => sidebar(() => Navigator.pop(context)),
                ),
              )
            : null,
        body: Row(
          children: [
            if (!compact) ...[
              SizedBox(width: 215, child: sidebar()),
              const VerticalDivider(width: 1, color: _border),
            ],
            Expanded(child: section == _Section.home ? home() : library()),
          ],
        ),
      );
    },
  );
}

class _Tile extends StatefulWidget {
  const _Tile({
    super.key,
    required this.item,
    required this.cache,
    required this.tagged,
    required this.favorite,
    required this.onFavorite,
    required this.onOpen,
  });

  final MuseItem item;
  final ThumbnailCache cache;
  final bool tagged;
  final bool favorite;
  final VoidCallback onFavorite;
  final VoidCallback onOpen;

  @override
  State<_Tile> createState() => _TileState();
}

class _TileState extends State<_Tile> {
  static const _maxImageThumbnailBytes = 100 * 1024 * 1024;
  static const _maxVideoThumbnailBytes = 2 * 1024 * 1024 * 1024;

  bool hovered = false;
  late final bytes = loadThumbnail();

  Future<Uint8List?>? loadThumbnail() {
    final item = widget.item;
    final Future<Uint8List?> Function()? generate = switch (item.kind) {
      MuseKind.image when item.size <= _maxImageThumbnailBytes => File(
        item.path,
      ).readAsBytes,
      MuseKind.video when item.size <= _maxVideoThumbnailBytes =>
        () => videoThumbnail(item.path),
      _ => null,
    };
    if (generate == null) return null;
    return widget.cache.load(
      'muse-v1|${item.path}|${item.modified.microsecondsSinceEpoch}|${item.size}',
      generate,
      needed: () => mounted,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final icon = switch (item.kind) {
      MuseKind.image => Icons.image_outlined,
      MuseKind.video => Icons.play_circle_outline,
      MuseKind.audio => Icons.graphic_eq,
    };
    final thumbnail = FutureBuilder(
      future: bytes,
      builder: (_, snapshot) => switch (snapshot.data) {
        final data? => Image.memory(data, fit: BoxFit.cover),
        _ => ColoredBox(
          color: _surface,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(9, 8, 9, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 32, color: _accent),
                  const SizedBox(height: 4),
                  Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ),
        ),
      },
    );
    return MouseRegion(
      onEnter: (_) => setState(() => hovered = true),
      onExit: (_) => setState(() => hovered = false),
      child: Material(
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            thumbnail,
            if (item.kind == MuseKind.video && !hovered)
              const Positioned(
                top: 6,
                left: 6,
                child: Icon(
                  Icons.play_circle_fill,
                  size: 24,
                  color: Colors.white,
                ),
              ),
            Semantics(
              label: item.name,
              button: true,
              child: InkWell(onTap: widget.onOpen),
            ),
            Positioned(
              left: 6,
              right: 6,
              bottom: 6,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      if (widget.tagged)
                        label(item.folder, icon: Icons.folder_outlined),
                      if (hovered) label(item.name),
                    ],
                  ),
                ),
              ),
            ),
            if (hovered || widget.favorite)
              Positioned(
                top: 4,
                right: 4,
                child: IconButton(
                  tooltip: widget.favorite ? 'お気に入りから外す' : 'お気に入りに追加',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black87,
                    foregroundColor: _accent,
                  ),
                  onPressed: widget.onFavorite,
                  icon: Icon(
                    widget.favorite ? Icons.favorite : Icons.favorite_border,
                    size: 19,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget label(String text, {IconData? icon}) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xe6281830),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: _border),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: Text.rich(
        TextSpan(
          children: [
            if (icon != null)
              WidgetSpan(
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(icon, size: 13, color: _accent),
                ),
              ),
            TextSpan(text: text),
          ],
        ),
        style: const TextStyle(color: Colors.white, fontSize: 12),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}
