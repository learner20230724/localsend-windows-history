import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/src/task/upload/upload_window.dart';

const uuid = 'fe1a0e98-739f-47ba-b825-d45e72fde829';
const fast = 'lsf1-128-1-$uuid';

void main() {
  test('only a v1 batch enables higher parallelism', () {
    for (final id in [null, uuid, 'lsf1-129-1-$uuid', 'lsf1-4-4-$uuid', 'lsf1-3-1-invalid']) {
      expect(uploadLimit(id, 512), 2);
    }
    expect(uploadLimit(fast, 3), 3);
    expect(uploadLimit(fast, 512), 128);
    expect(uploadLimit('lsf1-6-1-$uuid', 512), 6);
  });

  test('growing goodput opens 32, 64 and 128, saturation and failures back off', () {
    final window = UploadWindow(128);
    var now = 0;
    for (final width in [8, 16, 32, 64, 128]) {
      expect(window.width, width);
      for (var i = 0; i < width; i++) {
        window.record(1000, now += 1024 ~/ (width == 128 ? 64 : width));
      }
    }
    expect(window.width, 64);
    window.record(null, ++now);
    expect(window.width, 32);
  });

  test('keeps stock and negotiated limits, scheduling every file once', () async {
    for (final id in [uuid, 'lsf1-6-1-$uuid']) {
      final seen = <int>[];
      var peak = 0;
      var active = 0;
      await runUploads<int>(
        sessionId: id,
        files: List.generate(80, (i) => i),
        cancelled: () => false,
        upload: (i) async {
          seen.add(i);
          if (++active > peak) peak = active;
          await Future<void>.delayed(Duration.zero);
          active--;
          return 1024;
        },
      );
      expect(peak, id == uuid ? 2 : 6);
      expect(seen, List.generate(80, (i) => i));
    }
  });

  test('cancel drains the current window and drops the remaining queue', () async {
    final gate = Completer<void>();
    var count = 0;
    var cancel = false;
    final result = runUploads<int>(
      sessionId: fast,
      files: List.generate(150, (i) => i),
      cancelled: () => cancel,
      upload: (_) async {
        count++;
        await gate.future;
        return 100;
      },
    );
    expect(count, 8);
    cancel = true;
    gate.complete();
    await result;
    expect(count, 8);
  });
}
