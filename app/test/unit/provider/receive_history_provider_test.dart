import 'dart:async';
import 'dart:io';

import 'package:intl/date_symbol_data_local.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/provider/receive_history_provider.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_file.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

void main() {
  late MockPersistenceService persistenceService;

  setUpAll(() async {
    await initializeDateFormatting();
  });

  setUp(() {
    persistenceService = MockPersistenceService();
    when(persistenceService.isSaveToHistory()).thenReturn(true);
  });

  test('Should add an entry', () async {
    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
    );

    final entry = _createEntry('1');

    await service.dispatchAsync(
      AddHistoryEntryAction(
        entryId: entry.id,
        fileName: entry.fileName,
        fileType: entry.fileType,
        path: entry.path,
        savedToGallery: entry.savedToGallery,
        isMessage: entry.isMessage,
        fileSize: entry.fileSize,
        senderAlias: entry.senderAlias,
        timestamp: entry.timestamp,
      ),
    );

    expect(service.state, [entry]);
    verify(persistenceService.setReceiveHistory([entry]));
  });

  test('Should not add an entry if disabled', () async {
    when(persistenceService.isSaveToHistory()).thenReturn(false);

    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
    );

    final entry = _createEntry('1');

    await service.dispatchAsync(
      AddHistoryEntryAction(
        entryId: entry.id,
        fileName: entry.fileName,
        fileType: entry.fileType,
        path: entry.path,
        savedToGallery: entry.savedToGallery,
        isMessage: entry.isMessage,
        fileSize: entry.fileSize,
        senderAlias: entry.senderAlias,
        timestamp: entry.timestamp,
      ),
    );

    expect(service.state, []);
    verifyNever(persistenceService.setReceiveHistory(any));
  });

  test('Should remove the oldest entry at capacity when adding another', () async {
    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
      initialState: List.generate(historyLimit, (index) => _createEntry(index.toString())),
    );

    expect(service.state.length, historyLimit);
    expect(service.state.first, _createEntry('0'));
    expect(service.state.last, _createEntry((historyLimit - 1).toString()));

    final entry = _createEntry('AAA');

    await service.dispatchAsync(
      AddHistoryEntryAction(
        entryId: entry.id,
        fileName: entry.fileName,
        fileType: entry.fileType,
        path: entry.path,
        savedToGallery: entry.savedToGallery,
        isMessage: entry.isMessage,
        fileSize: entry.fileSize,
        senderAlias: entry.senderAlias,
        timestamp: entry.timestamp,
      ),
    );

    expect(service.state.length, historyLimit);
    expect(service.state.first, entry);
    expect(service.state.first, _createEntry('AAA'));
    expect(service.state[1], _createEntry('0'));
    expect(service.state.last, _createEntry((historyLimit - 2).toString()));
  });

  test('Should remove an entry', () async {
    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
      initialState: [
        _createEntry('1'),
        _createEntry('2'),
        _createEntry('3'),
      ],
    );

    expect(service.state.length, 3);

    await service.dispatchAsync(RemoveHistoryEntryAction('2'));

    expect(service.state.length, 2);
    expect(service.state, [
      _createEntry('1'),
      _createEntry('3'),
    ]);
    verify(
      persistenceService.setReceiveHistory([
        _createEntry('1'),
        _createEntry('3'),
      ]),
    );
  });

  test('Should not remove an entry if not found', () async {
    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
      initialState: [
        _createEntry('1'),
        _createEntry('2'),
        _createEntry('3'),
      ],
    );

    expect(service.state.length, 3);

    await service.dispatchAsync(RemoveHistoryEntryAction('4'));

    expect(service.state.length, 3);
    expect(service.state, [
      _createEntry('1'),
      _createEntry('2'),
      _createEntry('3'),
    ]);
    verifyNever(persistenceService.setReceiveHistory(any));
  });

  test('Should remove all entries', () async {
    final service = ReduxNotifier.test(
      redux: ReceiveHistoryService(persistenceService),
      initialState: [
        _createEntry('1'),
        _createEntry('2'),
        _createEntry('3'),
      ],
    );

    expect(service.state.length, 3);

    await service.dispatchAsync(RemoveAllHistoryEntriesAction());

    expect(service.state.length, 0);
    verify(persistenceService.setReceiveHistory([]));
  });

  group('batched history', () {
    late Directory directory;
    late File journal;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('localsend_history_');
      journal = File(p.join(directory.path, 'settings.json.history-pending'));
    });

    tearDown(() => directory.deleteSync(recursive: true));

    test('a file snapshot preserves adjacent preferences when replacing history', () async {
      final file = File(p.join(directory.path, 'settings.json'));
      final store = SharedPreferencesFile(filePath: file.path, beautify: true);
      await store.setValue('String', 'flutter.alias', 'sample');
      await store.setValue('StringList', 'flutter.history', ['first']);
      await store.setValue('StringList', 'flutter.history', ['second']);
      final reopened = SharedPreferencesFile(filePath: file.path);
      expect(await reopened.getAll(), {'flutter.alias': 'sample', 'flutter.history': ['second']});
      expect(directory.listSync().map((f) => f.path), [file.path]);
    });

    if (Platform.isWindows) {
      test('a read-only destination retains the previous file and in-memory snapshot', () async {
        final file = File(p.join(directory.path, 'settings.json'));
        final store = SharedPreferencesFile(filePath: file.path);
        await store.setValue('String', 'flutter.alias', 'original');
        final snapshot = file.readAsStringSync();
        expect(Process.runSync('attrib.exe', ['+R', file.path]).exitCode, 0);
        try {
          expect(() => store.setValue('String', 'flutter.alias', 'replacement'), throwsA(isA<FileSystemException>()));
          expect(file.readAsStringSync(), snapshot);
          expect((await store.getAll())['flutter.alias'], 'original');
          expect(directory.listSync().map((f) => f.path), [file.path]);
        } finally {
          Process.runSync('attrib.exe', ['-R', file.path]);
        }
      });
    }

    test('a blocked journal falls back to an immediate full save', () async {
      Directory(journal.path).createSync();
      final history = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: history);
      await service.dispatchAsync(_add('photo'));
      expect(service.state, [_createEntry('photo')]);
      verify(persistenceService.setReceiveHistory([_createEntry('photo')])).called(1);
    });

    test('accepts a concurrent burst in order with one full save', () async {
      final history = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: history);
      const count = 128;
      await Future.wait([for (var i = 0; i < count; i++) service.dispatchAsync(_add(i.toString()))]);
      final expected = List.generate(historyLimit < count ? historyLimit : count, (i) => _createEntry((count - i - 1).toString()));
      expect(service.state, expected);
      await history.flush();
      verify(persistenceService.setReceiveHistory(expected)).called(1);
      expect(journal.existsSync(), isFalse);
    });

    test('restores an interrupted batch and never duplicates a checkpoint', () async {
      when(persistenceService.getReceiveHistory()).thenReturn([_createEntry('old')]);
      final first = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: first);
      await service.dispatchAsync(_add('photo'));
      await service.dispatchAsync(_add('video'));
      final backup = journal.copySync(p.join(directory.path, 'interrupted'));
      await first.flush();
      final bytes = backup.readAsBytesSync();
      backup.writeAsStringSync('\n{"partial":', mode: FileMode.append);
      final restored = ReceiveHistoryService(persistenceService, journal: backup);
      final second = ReduxNotifier.test(redux: restored);
      expect(second.state, service.state);
      await restored.flush();
      expect(backup.existsSync(), isFalse);

      // A crash between writing preferences and unlinking the pending data.
      journal.writeAsBytesSync(bytes);
      when(persistenceService.getReceiveHistory()).thenReturn(second.state);
      final third = ReceiveHistoryService(persistenceService, journal: journal);
      expect(ReduxNotifier.test(redux: third).state, service.state);
      await third.flush();
    });

    test('delete and clear serialize with a checkpoint in flight', () async {
      final history = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: history);
      final gate = Completer<void>();
      final started = Completer<void>();
      when(persistenceService.setReceiveHistory(any)).thenAnswer((_) async {
        if (!started.isCompleted) started.complete();
        await gate.future;
      });
      await service.dispatchAsync(_add('old'));
      final first = history.flush();
      await started.future;
      final add = service.dispatchAsync(_add('new'));
      final remove = service.dispatchAsync(RemoveHistoryEntryAction('old'));
      gate.complete();
      await first;
      await add;
      await remove;
      expect(service.state, [_createEntry('new')]);
      expect(journal.existsSync(), isFalse);
      await service.dispatchAsync(_add('third'));
      await service.dispatchAsync(RemoveAllHistoryEntriesAction());
      await history.flush();
      expect(service.state, isEmpty);
      expect(journal.existsSync(), isFalse);
      verifyInOrder([
        persistenceService.setReceiveHistory([_createEntry('old')]),
        persistenceService.setReceiveHistory([_createEntry('new')]),
        persistenceService.setReceiveHistory([]),
      ]);
    });

    test('a failed checkpoint retains data until the next successful save', () async {
      final history = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: history);
      await service.dispatchAsync(_add('first'));
      when(persistenceService.setReceiveHistory(any)).thenThrow(StateError('failed save'));
      await expectLater(history.flush(), throwsStateError);
      expect(journal.existsSync(), isTrue);
      when(persistenceService.setReceiveHistory(any)).thenAnswer((_) async {});
      await service.dispatchAsync(_add('second'));
      await history.flush();
      verify(persistenceService.setReceiveHistory([_createEntry('second'), _createEntry('first')]));
      expect(journal.existsSync(), isFalse);
    });

    test('disabled history does not create any files', () async {
      when(persistenceService.isSaveToHistory()).thenReturn(false);
      final history = ReceiveHistoryService(persistenceService, journal: journal);
      final service = ReduxNotifier.test(redux: history);
      await service.dispatchAsync(_add('ignored'));
      await history.flush();
      expect(journal.existsSync(), isFalse);
      verifyNever(persistenceService.setReceiveHistory(any));
    });
  });
}

AddHistoryEntryAction _add(String id) {
  final entry = _createEntry(id);
  return AddHistoryEntryAction(
    entryId: id,
    fileName: entry.fileName,
    fileType: entry.fileType,
    path: entry.path,
    savedToGallery: entry.savedToGallery,
    isMessage: entry.isMessage,
    fileSize: entry.fileSize,
    senderAlias: entry.senderAlias,
    timestamp: entry.timestamp,
  );
}

ReceiveHistoryEntry _createEntry(String id) {
  return ReceiveHistoryEntry(
    id: id,
    fileName: 'fileName',
    fileType: FileType.image,
    path: 'path',
    savedToGallery: true,
    isMessage: false,
    fileSize: 123,
    senderAlias: 'senderAlias',
    timestamp: DateTime.utc(2021, 1, 1),
  );
}
