part of 'receive_history_page.dart';

class WindowsHistory extends StatefulWidget {
  final bool compact;
  const WindowsHistory({super.key, required this.compact});
  static final showNames = ValueNotifier<bool>(false);
  static Future<void> setShowNames(bool value) async {
    showNames.value = value;
    await (await SharedPreferences.getInstance()).setBool('history_show_names', value);
  }
  static bool exporting = false;
  @override
  State<WindowsHistory> createState() => _WindowsHistoryState();
}

class _WindowsHistoryState extends State<WindowsHistory> {
  static const shell = MethodChannel('localsend/history');
  final viewportKey = GlobalKey();
  final actionsKey = GlobalKey();
  final zoomKey = GlobalKey();
  Rect viewport = Rect.zero;
  double anchorY = 0;
  int? activePointer;
  final focus = FocusNode();
  final scroll = ScrollController();
  final selected = <String>{};
  String? anchor, pressed, lastClick;
  DateTime lastTime = DateTime(2000);
  Offset? start, pointer;
  Rect? marquee;
  Timer? timer;
  var initial = <String>{};
  bool collapse = false, grid = true;
  double size = 122;
  int columns = 1;
  double cellWidth = 1, cellHeight = 1;
  List<ReceiveHistoryEntry> entries = [];
  String get keyName => 'history_grid_${widget.compact}';
  bool get ctrl => HardwareKeyboard.instance.isControlPressed;
  bool get shift => HardwareKeyboard.instance.isShiftPressed;
  List<ReceiveHistoryEntry> get picked => entries.where((e) => selected.contains(e.id)).toList();

  @override
  void initState() {
    super.initState();
    WindowsHistory.showNames.addListener(namesChanged);
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        grid = prefs.getBool(keyName) ?? true;
        size = prefs.getDouble('history_zoom') ?? 122;
        WindowsHistory.showNames.value = prefs.getBool('history_show_names') ?? false;
      });
    });
  }

  void namesChanged() => setState(() {});

  @override
  void dispose() {
    WindowsHistory.showNames.removeListener(namesChanged);
    timer?.cancel();
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  void reset() {
    timer?.cancel();
    timer = null;
    activePointer = null;
    start = pointer = null;
    marquee = null;
    pressed = null;
    collapse = false;
  }

  Rect bounds(int i) => Rect.fromLTWH((i % columns) * cellWidth, (i ~/ columns) * cellHeight,
      cellWidth, cellHeight).deflate(4);

  void down(PointerDownEvent e) {
    if (e.buttons != 1 && e.buttons != 2) return;
    if (WindowsHistory.exporting || !scroll.hasClients || activePointer != null) return;
    // Measure the real viewport so padding, header height and DPI are never guessed.
    Rect region(GlobalKey key) {
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return Rect.zero;
      return (box.localToGlobal(Offset.zero) - e.position + e.localPosition) & box.size;
    }
    if (region(actionsKey).contains(e.localPosition) || region(zoomKey).contains(e.localPosition)) return;
    viewport = region(viewportKey);
    if (viewport.isEmpty) return;
    if (scroll.position.maxScrollExtent > 0 && viewport.contains(e.localPosition) &&
        e.localPosition.dx >= viewport.right - 10) return;
    focus.requestFocus();
    reset();
    activePointer = e.pointer;
    final p = e.localPosition - viewport.topLeft + Offset(0, scroll.offset);
    final i = (p.dy / cellHeight).floor() * columns + (p.dx / cellWidth).floor();
    final hit = viewport.contains(e.localPosition) && i >= 0 && i < entries.length && bounds(i).contains(p);
    final right = e.buttons == 2;
    if (!right) {
      start = p;
      anchorY = p.dy.clamp(scroll.offset, scroll.offset + viewport.height).toDouble();
    }
    if (!hit) {
      lastClick = null;
      initial = ctrl || shift ? {...selected} : {};
      setState(() => selected..clear()..addAll(initial));
      return;
    }
    final id = entries[i].id;
    pressed = id;
    final from = entries.indexWhere((v) => v.id == anchor);
    setState(() {
      if (!right && shift && from >= 0) {
        if (!ctrl) selected.clear();
        selected.addAll(entries.getRange(math.min(i, from), math.max(i, from)+1).map((v) => v.id));
      } else {
        anchor = id;
        if (!right && ctrl) {
          if (!selected.add(id)) selected.remove(id);
        } else if (!selected.contains(id)) {
          selected..clear()..add(id);
        } else {
          collapse = !right;
        }
      }
    });
    if (right) menu(e.position, entries[i]);
  }

  void move(PointerMoveEvent e) {
    if (e.pointer != activePointer || start == null || e.buttons != 1) return;
    pointer = e.localPosition - viewport.topLeft;
    if (marquee == null && (pointer! + Offset(0, scroll.offset) - start!).distance < 5) return;
    lastClick = null;
    if (pressed != null) {
      final drag = selected.contains(pressed);
      reset();
      if (drag) export(true);
      return;
    }
    updateBox();
    timer ??= Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (!scroll.hasClients || pointer == null) return;
      final dy = pointer!.dy;
      final delta = dy < 18 ? -14 : dy > scroll.position.viewportDimension - 18 ? 14 : 0;
      if (delta == 0) return;
      final next = (scroll.offset + delta).clamp(0.0, scroll.position.maxScrollExtent).toDouble();
      if (next != scroll.offset) {
        scroll.jumpTo(next);
        updateBox();
      }
    });
  }

  void updateBox() {
    final rect = Rect.fromPoints(start!, pointer! + Offset(0, scroll.offset));
    // The header is a valid starting point, but must never select hidden rows.
    // Keep rows already swept across as the viewport auto-scrolls.
    final swept = Rect.fromPoints(Offset(start!.dx, anchorY),
      Offset(pointer!.dx, scroll.offset + pointer!.dy.clamp(0.0, viewport.height)));
    setState(() {
      marquee = rect.shift(viewport.topLeft - Offset(0, scroll.offset));
      selected..clear()..addAll(initial);
      for (int i = 0; i < entries.length; i++) {
        if (!swept.isEmpty && swept.overlaps(bounds(i))) selected.add(entries[i].id);
      }
    });
  }

  void up(PointerUpEvent e) {
    if (e.pointer != activePointer) return;
    final id = pressed;
    if (start != null && id != null && !ctrl && !shift) {
      if (collapse) selected..clear()..add(id);
      final now = DateTime.now();
      if (lastClick == id && now.difference(lastTime).inMilliseconds < 450) {
        final index = entries.indexWhere((v) => v.id == id);
        if (index >= 0) open(entries[index]);
        lastClick = null;
      } else {
        lastClick = id;
        lastTime = now;
      }
    } else {
      lastClick = null;
    }
    setState(reset);
  }

  void notice(String message) {
    if (mounted) ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> export(bool drag) async {
    final items = picked;
    if (items.isEmpty || WindowsHistory.exporting) return;
    if (items.every((e) => e.isMessage)) {
      final text = items.map((e) => e.fileName).join('\n');
      if (!drag) {
        await Clipboard.setData(ClipboardData(text: text));
        return;
      }
      WindowsHistory.exporting = true;
      try {
        await shell.invokeMethod<void>('text', text);
      } on PlatformException {
        notice('无法拖出文字');
      } finally {
        WindowsHistory.exporting = false;
      }
      return;
    }
    final paths = items.where((e) => !e.isMessage).map((e) => e.path).whereType<String>().map(path.windows.normalize).toSet().toList();
    if (paths.isEmpty || items.any((e) => !e.isMessage && e.path == null)) return notice('文件没有本地路径');
    if (items.any((e) => e.isMessage)) notice('仅${drag ? "拖出" : "复制"}所选文件，文字保留在历史中');
    WindowsHistory.exporting = drag;
    try {
      await shell.invokeMethod<void>(drag ? 'drag' : 'copy', paths);
    } on PlatformException {
      notice('无法读取所选文件，请检查文件是否已移动或删除');
    } finally {
      WindowsHistory.exporting = false;
    }
  }

  Future<void> open(ReceiveHistoryEntry e) async {
    if (e.isMessage) {
      await showDialog<void>(context: context, builder: (c) => AlertDialog(
        title: Text(e.senderAlias),
        content: SingleChildScrollView(child: SelectableText(e.fileName)),
        actions: [
          TextButton(onPressed: () => Clipboard.setData(ClipboardData(text: e.fileName)), child: const Text('复制')),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭')),
        ],
      ));
    } else {
      await const ReceiveHistoryPage()._openFile(context, e, context.redux(receiveHistoryProvider));
    }
  }

  Future<void> menu(Offset point, ReceiveHistoryEntry e) async {
    final action = await showMenu<String>(context: context,
      position: RelativeRect.fromSize(point & Size.zero, MediaQuery.sizeOf(context)),
      items: [
        const PopupMenuItem(value:'open', child: Text('打开')),
        const PopupMenuItem(value:'copy', child: Text('复制    Ctrl+C')),
        if (!e.isMessage && e.path != null) const PopupMenuItem(value:'folder', child: Text('在文件夹中显示')),
        const PopupMenuItem(value:'info', child: Text('详细信息')),
        const PopupMenuItem(value:'remove', child: Text('从历史移除此条')),
      ]);
    if (!mounted) return;
    switch (action) {
      case 'open': await open(e);
      case 'copy': await export(false);
      case 'folder': await openFolder(folderPath: File(e.path!).parent.path, fileName: path.basename(e.path!));
      case 'info': await showDialog<void>(context: context, builder: (_) => FileInfoDialog(entry: e));
      case 'remove': await context.redux(receiveHistoryProvider).dispatchAsync(RemoveHistoryEntryAction(e.id));
    }
  }

  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (ctrl && k == LogicalKeyboardKey.keyA) {
      setState(() => selected.addAll(entries.map((e) => e.id)));
    } else if (ctrl && k == LogicalKeyboardKey.keyC) {
      export(false);
    } else if (k == LogicalKeyboardKey.escape) {
      setState(() { reset(); selected.clear(); });
    } else if (k == LogicalKeyboardKey.enter && picked.length == 1) {
      open(picked.first);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }
  Widget tile(BuildContext context, int i) {
    final e = entries[i];
    final colors = Theme.of(context).colorScheme;
    final active = selected.contains(e.id);
    final fallback = Icon(e.isMessage ? Icons.chat_bubble_outline : e.fileType.icon,
        size: grid ? math.min(size * .4, 36.0) : 24, color: colors.primary);
    final names = WindowsHistory.showNames.value;
    final preview = !e.isMessage && e.fileType == FileType.image && e.path != null
        ? Image.file(File(e.path!), cacheWidth: grid ? (size * 2).round() : 96, fit: BoxFit.contain,
            errorBuilder: (_,__,___) => fallback)
        : e.fileType == FileType.video && e.path != null
          ? _VideoFrame(key: ValueKey(e.path), file: e.path!, fallback: fallback)
          : fallback;
    final title = Text(e.fileName, overflow: TextOverflow.ellipsis, maxLines: grid ? 2 : 1,
        textAlign: grid ? TextAlign.center : TextAlign.left);
    final detail = [e.senderAlias, e.timestampString(context), if (!e.isMessage) e.fileSize.asReadableFileSize].join(' · ');
    return Padding(padding: const EdgeInsets.all(4), child: Tooltip(
      message: e.isMessage ? detail : e.fileName + "\n" + detail, waitDuration: const Duration(milliseconds: 700),
      child: DecoratedBox(decoration: BoxDecoration(
        color: active ? colors.primary.withValues(alpha: .20) : colors.surfaceContainerLow,
        border: Border.all(color: active ? colors.primary : Colors.transparent),
        borderRadius: BorderRadius.circular(9)),
        child: Padding(padding: EdgeInsets.all(grid && !names ? 2 : 6),
          child: grid && e.isMessage ? Center(child: Text(e.fileName, maxLines: math.max(1, (cellHeight / 24).floor()-1),
            overflow: TextOverflow.ellipsis)) : grid ? Column(children: [
            Expanded(child: SizedBox.expand(child: preview)),
            if (names) ...[const SizedBox(height: 4), title],
          ]) : Row(children: [
            SizedBox(width: 46, height: 46, child: preview),
            const SizedBox(width: 8),
            Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (names || e.isMessage) title, Text(detail, maxLines: names || e.isMessage ? 1 : 2, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall),
              ])),
          ])),
      )));
  }

  Widget browser(BuildContext context, BoxConstraints box) {
    columns = grid ? math.max(1, (box.maxWidth / size).floor()) : 1;
    cellWidth = box.maxWidth / columns;
    cellHeight = grid ? math.min(size, cellWidth) + (WindowsHistory.showNames.value ? 32 : 0) : 72;
    return GridView.builder(key: viewportKey, controller: scroll, primary: false,
          padding: EdgeInsets.zero, itemCount: entries.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns, mainAxisExtent: cellHeight),
          itemBuilder: (context, i) => Listener(
            onPointerSignal: (event) {
              if (event is! PointerScrollEvent || !grid || !ctrl) return;
              GestureBinding.instance.pointerSignalResolver.register(event, (_) async {
                setState(() => size = (size - event.scrollDelta.dy.sign * 12).clamp(56.0, 480.0).toDouble());
                (await SharedPreferences.getInstance()).setDouble('history_zoom', size);
              });
            }, child: tile(context, i)));
  }

  Future<void> clear() async {
    final ok = await showDialog<bool>(context: context, builder: (_) => const HistoryClearDialog());
    if (mounted && ok == true) {
      await context.redux(receiveHistoryProvider).dispatchAsync(RemoveAllHistoryEntriesAction());
    }
  }

  @override
  Widget build(BuildContext context) {
    entries = context.watch(receiveHistoryProvider);
    final ids = entries.map((e) => e.id).toSet();
    selected.removeWhere((id) => !ids.contains(id));
    final color = Theme.of(context).colorScheme.primary;
    return Focus(focusNode: focus, onKeyEvent: onKey, child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: down, onPointerMove: move, onPointerUp: up,
      onPointerCancel: (event) {
        if (event.pointer == activePointer) setState(reset);
      },
      child: Stack(fit: StackFit.expand, children: [
      Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4), child: Column(children: [
        Row(children: [
          Expanded(child: Text(selected.isNotEmpty ? '已选 ' + selected.length.toString() :
              widget.compact ? '最近接收' : entries.length.toString() + ' 条记录',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium)),
          Row(key: actionsKey, mainAxisSize: MainAxisSize.min, children: [
          if (!widget.compact) ...[
            IconButton(tooltip: '打开接收文件夹', icon: const Icon(Icons.folder_open),
              onPressed: () async {
                final dest = context.read(settingsProvider).destination ?? await getDefaultDestinationDirectory();
                await openFolder(folderPath: dest);
              }),
            IconButton(tooltip: '清空历史', icon: const Icon(Icons.delete_outline), onPressed: entries.isEmpty ? null : clear),
          ],
          IconButton(tooltip: grid ? '列表' : '缩略图', icon: Icon(grid ? Icons.view_list_outlined : Icons.grid_view),
            onPressed: () async {
              setState(() { grid = !grid; reset(); });
              (await SharedPreferences.getInstance()).setBool(keyName, grid);
            }),
          if (widget.compact) IconButton(tooltip: '全部历史', icon: const Icon(Icons.open_in_full, size: 19),
            onPressed: () => context.push(() => const ReceiveHistoryPage())),
          ]),
        ]),
        Expanded(child: entries.isEmpty ? Center(child: Text(t.receiveHistoryPage.empty)) :
          Padding(padding: const EdgeInsets.symmetric(horizontal: 5), child: LayoutBuilder(builder: browser))),
        if (grid && entries.isNotEmpty) SizedBox(key: zoomKey, height: 32, child: Row(children: [
          const Icon(Icons.photo_size_select_small, size: 17),
          Expanded(child: Slider(min: 56, max: 480, value: size,
            onChanged: (v) => setState(() => size = v),
            onChangeEnd: (v) async => (await SharedPreferences.getInstance()).setDouble('history_zoom', v))),
          const Icon(Icons.photo_outlined, size: 20),
        ])),
      ])),
      if (marquee != null) Positioned.fromRect(rect: marquee!,
        child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(
          color: color.withValues(alpha: .14), border: Border.all(color: color))))),
    ])));
  }
}

class _VideoFrame extends StatefulWidget {
  final String file;
  final Widget fallback;
  const _VideoFrame({super.key, required this.file, required this.fallback});
  @override
  State<_VideoFrame> createState() => _VideoFrameState();
}

class _VideoFrameState extends State<_VideoFrame> {
  late final frame = _WindowsHistoryState.shell.invokeMethod<Uint8List>('frame', path.windows.normalize(widget.file));
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: frame,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null || bytes.isEmpty) return widget.fallback;
      return Stack(fit: StackFit.expand, children: [
        Image.memory(bytes, fit: BoxFit.contain, errorBuilder: (_,__,___) => widget.fallback),
        const Align(alignment: Alignment.bottomLeft, child: Icon(Icons.play_circle_fill, color: Colors.white,
          size: 20, shadows: [Shadow(blurRadius: 4)])),
      ]);
    },
  );
}
