import 'dart:convert';
import 'dart:io';

import 'package:book_viewer/muse_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'changes the flat grid using sort, chips, tree, and breadcrumbs',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('muse_grid_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final parent = Directory(p.join(directory.path, '親'))..createSync();
      final child = Directory(p.join(parent.path, '子'))..createSync();
      for (final (folder, name, year) in [
        (directory, 'z.mp3', 2025),
        (parent, 'a.wav', 2024),
        (child, 'm.ogg', 2023),
      ]) {
        File(p.join(folder.path, name))
          ..writeAsBytesSync([1])
          ..setLastModifiedSync(DateTime(year));
      }
      SharedPreferences.setMockInitialValues({
        'shelves': [
          jsonEncode([directory.path, 'テストルート']),
        ],
      });
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1150, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MuseApp());
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(ListTile, 'テストルート'));
        for (var i = 0; i < 100; i++) {
          await tester.pump();
          if (find.byType(GridView).evaluate().isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();

      List<String?> fileOrder() => tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(GridView),
              matching: find.byType(Text),
            ),
          )
          .map((text) => text.data)
          .where((name) => name != null)
          .toList();

      expect(fileOrder(), ['z.mp3', 'a.wav', 'm.ogg']);
      expect(find.text('直下 1件 → 含めると 3件'), findsOneWidget);
      await tester.tap(find.text('新しい順'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('古い順').last);
      await tester.pumpAndSettle();
      expect(fileOrder(), ['m.ogg', 'a.wav', 'z.mp3']);

      await tester.tap(find.widgetWithText(ChoiceChip, '親   2'));
      await tester.pumpAndSettle();
      expect(fileOrder(), ['m.ogg', 'a.wav']);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(fileOrder(), ['a.wav']);

      await tester.tap(find.text('子'));
      await tester.pumpAndSettle();
      expect(fileOrder(), ['m.ogg']);
      await tester.tap(find.widgetWithText(TextButton, 'テストルート'));
      await tester.pumpAndSettle();
      expect(fileOrder(), ['z.mp3']);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(fileOrder(), ['m.ogg', 'a.wav', 'z.mp3']);
    },
  );
}
