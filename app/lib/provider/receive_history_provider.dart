import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final historyLimit = Platform.isWindows ? 2000 : 30;

/// This provider stores the history of received files.
/// It automatically saves the history to the device's storage.
final receiveHistoryProvider = ReduxProvider<ReceiveHistoryService, List<ReceiveHistoryEntry>>((ref) {
  final persistence = ref.read(persistenceProvider);
  return ReceiveHistoryService(persistence, journal: persistence.pendingHistoryFile);
});

class ReceiveHistoryService extends ReduxNotifier<List<ReceiveHistoryEntry>> {
  final PersistenceService _persistence;

  final File? _journal;
  Timer? _timer;
  Future<void> _tail = Future.value();
  List<ReceiveHistoryEntry>? _latest;

  ReceiveHistoryService(this._persistence, {File? journal}) : _journal = journal;

  @override
  List<ReceiveHistoryEntry> init() {
    var entries = _persistence.getReceiveHistory();
    final file = _journal;
    if (file == null || !file.existsSync()) return entries;

    // Each addition is a JSON object, a deletion is its ID, and null clears the list.
    // Replaying after the snapshot succeeded but before unlink must not duplicate entries.
    final lines = const LineSplitter().convert(utf8.decode(file.readAsBytesSync(), allowMalformed: true));
    for (final line in lines) {
      if (line.isEmpty) continue;
      dynamic record;
      try {
        record = jsonDecode(line);
      } on FormatException {
        // A process terminated during an append can leave a partial final record.
        continue;
      }
      if (record is Map<String, dynamic>) {
        final entry = ReceiveHistoryEntry.fromJson(record);
        if (!entries.contains(entry)) entries = _prepend(entries, entry);
      } else if (record is String) {
        entries = _remove(entries, record);
      } else if (record == null) {
        entries = [];
      }
    }
    _latest = entries;
    _schedule();
    return entries;
  }

  // Refena may start the next async reducer before it has published the last
  // result. Queue the entire read/modify/write and keep its committed head.
  Future<T> _ordered<T>(Future<T> Function() work) {
    final next = _tail.then((_) => work());
    // Give Refena a turn to publish this result before the next reducer
    // finishes. Synchronously cascading futures can otherwise publish in
    // reverse order, leaving the first entry on screen after a burst.
    _tail = next.then<void>((_) => Future<void>.microtask(() {}), onError: (Object _) {});
    return next;
  }

  List<ReceiveHistoryEntry> _prepend(List<ReceiveHistoryEntry> items, ReceiveHistoryEntry entry) =>
      [entry, ...items.take(historyLimit - 1)];

  List<ReceiveHistoryEntry> _remove(List<ReceiveHistoryEntry> items, String id) {
    final i = items.indexWhere((e) => e.id == id);
    return i < 0 ? items : ([...items]..removeAt(i));
  }

  Future<List<ReceiveHistoryEntry>> _change({ReceiveHistoryEntry? add, String? remove}) => _ordered(() async {
    final current = _latest ?? state;
    if (add != null && !_persistence.isSaveToHistory()) return current;
    final updated = add != null ? _prepend(current, add) : remove != null ? _remove(current, remove) : <ReceiveHistoryEntry>[];
    if (identical(current, updated)) return current;

    final file = _journal;
    if (file == null) {
      await _persistence.setReceiveHistory(updated);
    } else {
      // Commit the small change before returning; a process exit never needs
      // to wait for a debounce timer. File.close hands the bytes to the OS.
      try {
        file.writeAsStringSync('\n' + jsonEncode(add?.toJson() ?? remove), mode: FileMode.append);
      } on FileSystemException {
        // An unavailable sidecar must not prevent a normal preferences save.
        await _persistence.setReceiveHistory(updated);
        if (file.existsSync()) file.deleteSync();
        return _latest = updated;
      }
      _latest = updated;
      if (add == null) {
        await _flush();
      } else {
        _schedule();
      }
    }
    return _latest = updated;
  });

  void _schedule() {
    // A fixed window also bounds delays during continuous transfers.
    _timer ??= Timer(const Duration(milliseconds: 250), () {
      _timer = null;
      unawaited(flush().catchError((Object error) {
        Logger('ReceiveHistoryService').warning('History checkpoint deferred (${error.runtimeType})');
      }));
    });
  }

  Future<void> flush() => _ordered(_flush);

  Future<void> _flush() async {
    _timer?.cancel();
    _timer = null;
    final file = _journal;
    if (file == null || _latest == null || !file.existsSync()) return;
    await _persistence.setReceiveHistory(_latest!);
    file.deleteSync();
  }
}

/// Adds a history entry.
class AddHistoryEntryAction extends AsyncReduxAction<ReceiveHistoryService, List<ReceiveHistoryEntry>> {
  final String entryId;
  final String fileName;
  final FileType fileType;
  final String? path;
  final bool savedToGallery;
  final bool isMessage;
  final int fileSize;
  final String senderAlias;
  final DateTime timestamp;

  AddHistoryEntryAction({
    required this.entryId,
    required this.fileName,
    required this.fileType,
    required this.path,
    required this.savedToGallery,
    required this.isMessage,
    required this.fileSize,
    required this.senderAlias,
    required this.timestamp,
  });

  @override
  Future<List<ReceiveHistoryEntry>> reduce() => notifier._change(
    add: ReceiveHistoryEntry(
      id: entryId,
      fileName: fileName,
      fileType: fileType,
      path: path,
      savedToGallery: savedToGallery,
      isMessage: isMessage,
      fileSize: fileSize,
      senderAlias: senderAlias,
      timestamp: timestamp,
    ),
  );
}

/// Removes a history entry.
class RemoveHistoryEntryAction extends AsyncReduxAction<ReceiveHistoryService, List<ReceiveHistoryEntry>> {
  final String entryId;

  RemoveHistoryEntryAction(this.entryId);

  @override
  Future<List<ReceiveHistoryEntry>> reduce() => notifier._change(remove: entryId);
}

/// Removes all history entries.
class RemoveAllHistoryEntriesAction extends AsyncReduxAction<ReceiveHistoryService, List<ReceiveHistoryEntry>> {
  @override
  Future<List<ReceiveHistoryEntry>> reduce() => notifier._change();
}
