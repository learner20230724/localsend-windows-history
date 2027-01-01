import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/pages/receive_history_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/widget/windows_receive_split.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:system_date_time_format/system_date_time_format.dart';

import '../mocks.mocks.dart';

const _key = 'history_panel_width';
const _history = Key('history');
const _panel = Key('panel');

Widget _split(double width, {Widget history = const SizedBox()}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          height: 500,
          child: WindowsReceiveSplit(
            panel: const SizedBox(key: _panel),
            history: SizedBox(key: _history, child: history),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('drag past the default maximum, persist on release and double-click to reset', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1600, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final divider = find.byType(VerticalDivider);
    double width() => tester.getSize(find.byKey(_history)).width;
    await tester.pumpWidget(_split(1500));
    await tester.pumpAndSettle();
    expect(width(), 620);
    final drag = await tester.startGesture(tester.getCenter(divider), kind: PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(-140, 0));
    await tester.pump();
    expect(width(), 760);
    expect(prefs.containsKey(_key), isFalse);
    await drag.up();
    await tester.pumpAndSettle();
    expect(prefs.getDouble(_key), 760);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_split(1200));
    await tester.pumpAndSettle();
    expect(width(), 760);
    await tester.pumpWidget(_split(600));
    expect(width(), 311);
    expect(tester.getSize(find.byKey(_panel)).width, 280);
    await tester.pumpWidget(_split(569));
    expect(divider, findsNothing);
    expect(tester.getTopLeft(find.byKey(_history)).dy, closeTo(499 * 5 / 9 + 1, .01));
    await tester.pumpWidget(_split(1200));
    expect(width(), 760);
    expect(prefs.getDouble(_key), 760);

    await tester.tap(divider);
    await tester.pump(const Duration(milliseconds: 90));
    await tester.tap(divider);
    await tester.pumpAndSettle();
    expect(width(), closeTo(1200 * .47, .01));
    expect(prefs.containsKey(_key), isFalse);
  });

  testWidgets('both panes remain usable at the boundaries and reversing a drag responds immediately', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(_split(800));
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(find.byType(VerticalDivider)), kind: PointerDeviceKind.mouse);
    double width() => tester.getSize(find.byKey(_history)).width;
    await drag.moveBy(const Offset(250, 0));
    await tester.pump();
    expect(width(), 280);
    await drag.moveBy(const Offset(-12, 0));
    await tester.pump();
    expect(width(), 292);
    await drag.moveBy(const Offset(-450, 0));
    await tester.pump();
    expect(width(), 511);
    await drag.up();
    await tester.pumpAndSettle();
    expect((await SharedPreferences.getInstance()).getDouble(_key), 511);
  });

  testWidgets('the history gutter still starts selections and resizing keeps the selection and scroll', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('system_date_time_format'),
      (call) async => call.method == 'getDateFormat' ? 'dd/MM/y' : 'HH:mm',
    );
    final store = MockPersistenceService();
    when(store.getReceiveHistory()).thenReturn(List.generate(60, (i) => ReceiveHistoryEntry(
      id: '$i', fileName: 'item $i', fileType: FileType.text, path: null, savedToGallery: false,
      isMessage: true, fileSize: 12, senderAlias: 'Test', timestamp: DateTime.utc(2026),
    )));
    Widget host(double width) => RefenaScope(
      overrides: [persistenceProvider.overrideWithValue(store)],
      child: SDTFScope(child: _split(width, history: const WindowsHistory(compact: true))),
    );
    await tester.pumpWidget(host(800));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byType(GridView));
    await tester.dragFrom(origin + const Offset(-10, 10), const Offset(95, 70));
    await tester.pumpAndSettle();
    expect(find.text('已选 1'), findsOneWidget);
    final controller = tester.widget<GridView>(find.byType(GridView)).controller!;
    controller.jumpTo(180);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(VerticalDivider), const Offset(-90, 0));
    await tester.pumpAndSettle();
    expect(find.text('已选 1'), findsOneWidget);
    for (final width in [570.0, 540.0, 800.0]) {
      await tester.pumpWidget(host(width));
      await tester.pumpAndSettle();
      expect(find.text('已选 1'), findsOneWidget);
      expect(tester.widget<GridView>(find.byType(GridView)).controller, same(controller));
      expect(controller.offset, 180);
    }
    expect(tester.takeException(), isNull);
  });
}
