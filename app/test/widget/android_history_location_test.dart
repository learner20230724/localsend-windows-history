import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/pages/receive_history_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:system_date_time_format/system_date_time_format.dart';

import '../mocks.mocks.dart';

ReceiveHistoryEntry _entry(String name, {String? path, bool gallery = false, bool text = false}) {
  return ReceiveHistoryEntry(
    id: name,
    fileName: name,
    fileType: gallery ? FileType.image : (text ? FileType.text : FileType.other),
    path: path,
    savedToGallery: gallery,
    isMessage: text,
    fileSize: 1024,
    senderAlias: 'Test',
    timestamp: DateTime.utc(2026),
  );
}

void main() {
  testWidgets('Android history shows actual destinations and keeps the full path in file info', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const file = '/storage/emulated/0/Download/sample.bin';
    final store = MockPersistenceService();
    when(store.getReceiveHistory()).thenReturn([
      _entry('sample.bin', path: file),
      _entry('image.jpg', gallery: true),
      _entry('note', text: true),
      _entry('sample.pdf', path: '/storage/emulated/10/Documents/Books/sample.pdf'),
      _entry('example.bin', path: 'content://com.android.externalstorage.documents/tree/primary%3AFolder/'
          'document/primary%3AFolder%2FSub%20folder%2Fexample.bin'),
      _entry('other.bin', path: 'content://example.org/document/1234'),
    ]);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('system_date_time_format'),
      (call) async => call.method == 'getDateFormat' ? 'dd/MM/y' : 'HH:mm',
    );
    await tester.runAsync(() => LocaleSettings.setLocale(AppLocale.zhCn));
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(false), persistenceProvider.overrideWithValue(store)],
        child: SDTFScope(
          child: MaterialApp(
            theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.grey)),
            home: const ReceiveHistoryPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Download (下载)'), findsOneWidget);
    expect(find.text('已保存到相册'), findsOneWidget);
    expect(find.text('Documents/Books'), findsOneWidget);
    expect(find.text('Folder/Sub folder'), findsOneWidget);
    expect(find.text('note'), findsOneWidget);
    expect(find.textContaining('content://'), findsNothing);
    expect(find.text('other.bin'), findsOneWidget);
    expect(find.text(file), findsNothing);
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('信息'));
    await tester.pumpAndSettle();
    expect(find.text(file), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
