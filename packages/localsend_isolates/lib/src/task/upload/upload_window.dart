import 'dart:async';
import 'dart:math';

final _batchId = RegExp(r'^lsf1-([1-9][0-9]{0,2})-1-[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');

/// Only a negotiated batch can use more than the stock two uploads.
/// The receiver may accept a subset of the original offer.
int uploadLimit(String? id, int files) {
  final match = id == null ? null : _batchId.firstMatch(id);
  final cap = match == null ? 2 : int.parse(match.group(1)!);
  return min(files, cap >= 2 && cap <= 128 ? cap : 2);
}

/// Probe a wider window only while aggregate goodput improves. One sample
/// spans a window of completions, without waiting for any individual file.
/// Saturation freezes the best window for the rest of this batch.
class UploadWindow {
  final int limit;
  int width;
  int _start = 0;
  int _bytes = 0;
  int _count = 0;
  int _previousWidth = 0;
  double _rate = 0;
  bool _probing = true;

  UploadWindow(this.limit) : width = min(8, limit);

  void record(int? bytes, int micros) {
    if (limit <= 2) return;
    if (bytes == null) {
      width = max(2, width ~/ 2);
      _probing = false;
      return;
    }
    if (!_probing) return;
    _bytes += bytes;
    if (++_count < width || micros <= _start) return;
    final rate = _bytes / (micros - _start);
    if (_rate > 0 && rate <= _rate * 1.05) {
      width = _previousWidth;
      _probing = false;
    } else if (width == limit || rate == 0) {
      _probing = false;
    } else {
      _previousWidth = width;
      width = min(width * 2, limit);
      _rate = rate;
      _start = micros;
      _bytes = 0;
      _count = 0;
    }
  }
}

/// The callback returns bytes delivered, or null for a reported failure.
/// A cancelled task drains its running uploads without starting new ones.
Future<void> runUploads<T>({
  required String? sessionId,
  required List<T> files,
  required bool Function() cancelled,
  required Future<int?> Function(T) upload,
}) async {
  final window = UploadWindow(uploadLimit(sessionId, files.length));
  final timer = Stopwatch()..start();
  final done = Completer<void>();
  var next = 0;
  var active = 0;
  Object? error;
  StackTrace? trace;

  void pump() {
    while (active < window.width && next < files.length && error == null && !cancelled()) {
      active++;
      final file = files[next++];
      Future.sync(() => upload(file)).then<void>((bytes) {
        window.record(bytes, timer.elapsedMicroseconds);
      }, onError: (Object e, StackTrace stack) {
        error ??= e;
        trace ??= stack;
      }).whenComplete(() {
        active--;
        pump();
      });
    }
    if (active == 0) {
      if (error == null) {
        done.complete();
      } else {
        done.completeError(error!, trace);
      }
    }
  }

  pump();
  await done.future;
}
