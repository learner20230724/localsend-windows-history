import 'package:flutter/material.dart';
import 'package:system_date_time_format/system_date_time_format.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/pages/receive_history_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks.mocks.dart';

void main() {
  for (final compact in [true, false]) {
    testWidgets('Windows selection and file export, compact=$compact', (tester) async {
      SharedPreferences.setMockInitialValues({'history_show_names': true});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('system_date_time_format'),
        (call) async => call.method == 'getDateFormat' ? 'dd/MM/y' : 'HH:mm');
      final store = MockPersistenceService();
      when(store.getReceiveHistory()).thenReturn(List.generate(7, (i) => ReceiveHistoryEntry(
        id: i.toString(), fileName: i == 6 ? 'hello' : 'file$i', fileType: FileType.text,
        path: i == 6 ? null : 'C:/samples/file$i', savedToGallery: false, isMessage: i == 6,
        fileSize: 12, senderAlias: 'Test', timestamp: DateTime(2026))));
      final calls = <MethodCall>[];
      const channel = MethodChannel('localsend/history');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await tester.pumpWidget(RefenaScope(overrides: [persistenceProvider.overrideWithValue(store)],
        child: SDTFScope(child: MaterialApp(home: Scaffold(body: WindowsHistory(compact: compact))))));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
      await tester.tap(find.text('file0'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(find.text('file2'));
      await tester.pump();
      expect(find.text('已选 2'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(calls.single.method, 'copy');
      expect(calls.single.arguments, [r'C:\samples\file0', r'C:\samples\file2']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.text('file4'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(find.text('已选 3'), findsOneWidget);
      await tester.drag(find.text('file3'), const Offset(70, 0));
      await tester.pump();
      expect(calls.last.method, 'drag');
      expect(calls.last.arguments, [r'C:\samples\file2',r'C:\samples\file3',r'C:\samples\file4']);
      final origin = tester.getTopLeft(find.byType(GridView));
      await tester.dragFrom(origin + const Offset(1,1), const Offset(190,90));
      await tester.pump();
      expect(find.text('已选 2'), findsOneWidget);
      // Start in the outer left gutter, then on the empty header beside the count.
      await tester.dragFrom(origin + const Offset(-11,30), const Offset(75,32));
      await tester.pump();
      expect(find.text('已选 1'), findsOneWidget);
      await tester.dragFrom(origin + const Offset(105,-20), const Offset(100,90));
      await tester.pump();
      expect(find.text('已选 2'), findsOneWidget);
      await tester.dragFrom(origin + const Offset(785,30), const Offset(-70,40));
      await tester.pump();
      expect(find.text('已选 1'), findsOneWidget);
      await tester.tap(find.byTooltip('列表'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('缩略图'), findsOneWidget);
      await tester.dragFrom(origin + const Offset(-8, 10), const Offset(190, 94));
      await tester.pump();
      expect(find.text('已选 2'), findsOneWidget);
      await tester.drag(find.text('hello'), const Offset(70, 0));
      await tester.pump();
      expect(calls.last.method, 'text');
      expect(calls.last.arguments, 'hello');
      await tester.tap(find.text('hello'));
      await tester.tap(find.text('hello'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('缩略图'));
      await tester.pumpAndSettle();
      await WindowsHistory.setShowNames(false);
      await tester.pumpAndSettle();
      expect(find.text('file0'), findsNothing);
      expect(find.text('hello'), findsOneWidget);
      expect(find.byTooltip('操作提示'), findsNothing);
      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.min, 56);
      expect(slider.max, 480);
      slider.onChanged!(slider.max);
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(GridView));
      final box = await tester.startGesture(viewport.topLeft + const Offset(-7, 12));
      await box.moveTo(viewport.bottomLeft + const Offset(98,-3));
      await tester.pump(const Duration(milliseconds: 1200));
      await box.up();
      await tester.pumpAndSettle();
      expect(find.text('已选 3'), findsOneWidget);
      // Beginning in the header after scrolling must exclude the hidden first row.
      await tester.dragFrom(viewport.topLeft + const Offset(104,-22), const Offset(120,86));
      await tester.pumpAndSettle();
      expect(find.text('已选 1'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(calls.last.arguments, [r'C:\samples\file1']);
      expect(tester.takeException(), isNull);
    });
  }
}
