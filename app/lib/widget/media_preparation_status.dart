import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Resolve the actual selection at tap time, including a batch just chosen
/// in the add-file sheet. Never send a stale snapshot from the previous frame.
Future<List<CrossFile>?> resolveSendFiles(
  BuildContext context, {
  required Future<void> Function() pick,
  String? target,
}) async {
  final ref = context.ref;
  if (ref.read(mediaPreparationProvider) == null && ref.read(selectedSendingFilesProvider).isEmpty) {
    await pick();
    if (!context.mounted) return null;
  }
  final batch = ref.read(mediaPreparationProvider);
  if (batch == null) {
    final files = ref.read(selectedSendingFilesProvider);
    return files.isEmpty ? null : files;
  }
  if (batch.waiting || batch.failed) return null;

  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<List<CrossFile>>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: target == null ? null : Text(target, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: MediaPreparationStatus(batch: batch, waiting: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(t.general.cancel)),
      ],
    ),
  );
  var dismissed = false;
  batch.waiting = true;
  try {
    final waiting = navigator.push(route);
    unawaited(batch.ready.then((files) {
      // Back or Cancel only withdraws the send. Keep the selection for later.
      if (!dismissed && navigator.mounted && route.isActive) navigator.removeRoute(route, files);
    }));
    final files = await waiting;
    if (!context.mounted || files == null || files.isEmpty || !identical(files, ref.read(selectedSendingFilesProvider))) return null;
    return files;
  } finally {
    dismissed = true;
    batch.waiting = false;
  }
}

class MediaPreparationStatus extends StatelessWidget {
  final MediaPreparation batch;
  final bool waiting;

  const MediaPreparationStatus({required this.batch, this.waiting = false, super.key});

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return ValueListenableBuilder<int>(
      valueListenable: batch,
      builder: (context, count, _) {
        final title = batch.failed
            ? (zh ? '无法读取所选媒体，请重新选择' : 'Could not read the selected media. Choose again.')
            : '${zh ? '正在准备媒体' : 'Preparing media'}  $count/${batch.total}';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(title)),
                if (!waiting)
                  IconButton(
                    tooltip: batch.failed ? t.general.close : t.general.cancel,
                    onPressed: () => batch.cancel(context.ref),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
            if (!batch.failed) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: count / batch.total),
              const SizedBox(height: 10),
              Text(
                waiting
                    ? (zh ? '准备完成后自动继续' : 'Continuing automatically when ready')
                    : (zh ? '现在就可以选择接收设备' : 'Choose a receiving device now'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        );
      },
    );
  }
}
