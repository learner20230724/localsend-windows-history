import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart' as android;
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/widget/media_preparation_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:refena_flutter/refena_flutter.dart';

CrossFile _image(String name) => CrossFile(
  name: name,
  fileType: FileType.image,
  size: 20,
  path: name,
  asset: null,
  thumbnail: null,
  bytes: null,
  lastModified: null,
  lastAccessed: null,
);

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext host;
  await tester.pumpWidget(
    RefenaScope(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              host = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    ),
  );
  return host;
}

Future<void> _unexpectedPicker() async => fail('The picker must not reopen while preparing a batch');

void main() {
  testWidgets('a fast device tap waits for every image and rejects duplicate taps', (tester) async {
    final host = await _host(tester);
    final last = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [0, 1], (i) => i == 0 ? Future.value(_image('first')) : last.future);
    final pending = resolveSendFiles(host, pick: _unexpectedPicker, target: 'Receiver');
    await tester.pumpAndSettle();
    expect(find.text('Receiver'), findsOneWidget);
    expect(find.textContaining('1/2'), findsOneWidget);
    expect(host.ref.read(selectedSendingFilesProvider), isEmpty);
    expect(await resolveSendFiles(host, pick: _unexpectedPicker), isNull);
    last.complete(_image('last'));
    await tester.pumpAndSettle();
    await preparing;
    expect((await pending)!.map((f) => f.name), ['first', 'last']);
    expect(host.ref.read(mediaPreparationProvider), isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('device first, then picker, also waits for the complete selection', (tester) async {
    final host = await _host(tester);
    final gate = Completer<CrossFile>();
    final pending = resolveSendFiles(
      host,
      pick: () async {
        unawaited(MediaPreparation.prepare(host.ref, [1], (_) => gate.future));
      },
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    gate.complete(_image('new'));
    await tester.pumpAndSettle();
    expect((await pending)!.single.name, 'new');
    expect((await resolveSendFiles(host, pick: _unexpectedPicker))!.single.name, 'new');
  });

  testWidgets('cancel withdraws the target and leaves the prepared batch available', (tester) async {
    final host = await _host(tester);
    final gate = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [1], (_) => gate.future);
    final pending = resolveSendFiles(host, pick: _unexpectedPicker);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(await pending, isNull);
    gate.complete(_image('still selected'));
    await tester.pumpAndSettle();
    await preparing;
    expect(host.ref.read(selectedSendingFilesProvider).single.name, 'still selected');
  });

  testWidgets('a failed append cannot send either partial files or the old selection', (tester) async {
    final host = await _host(tester);
    host.ref.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'existing'));
    final initial = host.ref.read(selectedSendingFilesProvider);
    final last = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [0, 1], (i) => i == 0 ? Future.value(_image('first')) : last.future);
    final pending = resolveSendFiles(host, pick: _unexpectedPicker);
    await tester.pumpAndSettle();
    last.completeError(StateError('unreadable'));
    await tester.pumpAndSettle();
    await preparing;
    expect(await pending, isNull);
    expect(host.ref.read(selectedSendingFilesProvider), same(initial));
    expect(await resolveSendFiles(host, pick: _unexpectedPicker), isNull);
    final batch = host.ref.read(mediaPreparationProvider)!;
    expect(batch.failed, isTrue);
    batch.cancel(host.ref);
    expect(await resolveSendFiles(host, pick: _unexpectedPicker), same(initial));
  });

  testWidgets('cancelling preparation discards late results without touching a replacement', (tester) async {
    final host = await _host(tester);
    final gate = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [1], (_) => gate.future);
    await tester.pump();
    host.ref.read(mediaPreparationProvider)!.cancel(host.ref);
    await MediaPreparation.prepare(host.ref, [1], (_) async => _image('replacement'));
    gate.complete(_image('discarded'));
    await tester.pumpAndSettle();
    await preparing;
    expect(host.ref.read(selectedSendingFilesProvider).single.name, 'replacement');
  });

  testWidgets('the system picker publishes URIs before document metadata is available', (tester) async {
    final host = await _host(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    const picker = MethodChannel('org.localsend.localsend_app/localsend');
    const metadata = MethodChannel('org.localsend.localsend_app/localsend/metadata');
    const uri = 'content://test/document/photo';
    final gate = Completer<void>();
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'pickFiles');
      return {'flags': 1, 'uris': [uri]};
    });
    MethodCall? request;
    messenger.setMockMethodCallHandler(metadata, (call) async {
      request = call;
      await gate.future;
      return {'name': 'photo.jpg', 'size': 42, 'uri': uri, 'lastModified': null};
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(picker, null);
      messenger.setMockMethodCallHandler(metadata, null);
    });
    final picked = await android.pickFilesAndroid();
    expect(picked!.single, (uri: uri, flags: 1));
    Object? failure;
    final preparing = MediaPreparation.prepare(host.ref, picked, (document) async {
      try {
        return await CrossFileConverters.convertPickedDocument(document);
      } catch (error) {
        failure = error;
        rethrow;
      }
    });
    final pending = resolveSendFiles(host, pick: _unexpectedPicker);
    await tester.pumpAndSettle();
    expect(failure, isNull);
    expect(request?.method, 'readPickedFile');
    expect(request?.arguments, {'flags': 1, 'uri': uri});
    expect(find.textContaining('0/1'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    await preparing;
    expect(failure, isNull);
    final file = (await pending)!.single;
    expect(file.path, uri);
    expect(file.size, 42);
  });

  testWidgets('a shared caption cannot be sent before its attachments', (tester) async {
    final host = await _host(tester);
    final gate = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [1], (_) => gate.future, caption: 'caption');
    final pending = resolveSendFiles(host, pick: _unexpectedPicker);
    await tester.pumpAndSettle();
    expect(host.ref.read(selectedSendingFilesProvider), isEmpty);
    gate.complete(_image('shared'));
    await tester.pumpAndSettle();
    await preparing;
    final files = (await pending)!;
    expect(files.map((f) => f.fileType), [FileType.text, FileType.image]);
    expect(files.last.name, 'shared');
  });

  testWidgets('a replacement share cannot inherit the previous recipient', (tester) async {
    final host = await _host(tester);
    final gate = Completer<CrossFile>();
    final preparing = MediaPreparation.prepare(host.ref, [1], (_) => gate.future, caption: 'cancelled');
    final pending = resolveSendFiles(host, pick: _unexpectedPicker);
    await tester.pumpAndSettle();
    host.ref.read(mediaPreparationProvider)!.cancel(host.ref);
    await MediaPreparation.prepare(host.ref, [2], (_) async => _image('other'));
    gate.complete(_image('old'));
    await tester.pumpAndSettle();
    await preparing;
    expect(await pending, isNull);
    expect(host.ref.read(selectedSendingFilesProvider).single.name, 'other');
  });

  testWidgets('an empty selection still opens the picker, and dismissing it does not send', (tester) async {
    final host = await _host(tester);
    var calls = 0;
    final result = await resolveSendFiles(host, pick: () async { calls++; });
    expect(result, isNull);
    expect(calls, 1);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
