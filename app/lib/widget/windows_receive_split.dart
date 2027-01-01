import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The divider owns its entire hit area. All whitespace inside [history]
/// remains available for starting a marquee.
class WindowsReceiveSplit extends StatefulWidget {
  final Widget panel;
  final Widget history;

  const WindowsReceiveSplit({required this.panel, required this.history, super.key});

  @override
  State<WindowsReceiveSplit> createState() => _WindowsReceiveSplitState();
}

class _WindowsReceiveSplitState extends State<WindowsReceiveSplit> {
  static const _key = 'history_panel_width';
  static const _minimum = 280.0;
  static const _handle = 9.0;
  double? _preferred;
  double? _drag;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getDouble(_key);
      if (mounted && saved != null && saved.isFinite) setState(() => _preferred = saved);
    });
  }

  Future<void> _commit(double? width) async {
    setState(() {
      _preferred = width;
      _drag = null;
    });
    final prefs = await SharedPreferences.getInstance();
    if (width == null) {
      await prefs.remove(_key);
    } else {
      await prefs.setDouble(_key, width);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 570;
      final maximum = wide ? box.maxWidth - _minimum - _handle : _minimum;
      double fit(double width) => width.clamp(_minimum, maximum).toDouble();
      final automatic = (box.maxWidth * .47).clamp(_minimum, 620.0).toDouble();
      final width = fit(_drag ?? _preferred ?? automatic);
      final active = _hovering || _drag != null;

      // Keep the same element tree when stacking the panels. Otherwise a
      // narrow window would discard the current history selection and scroll.
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: widget.panel),
          MouseRegion(
            cursor: wide ? SystemMouseCursors.resizeLeftRight : MouseCursor.defer,
            onEnter: (_) => setState(() => _hovering = true),
            onExit: (_) => setState(() => _hovering = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onDoubleTap: wide ? () => _commit(null) : null,
              onHorizontalDragStart: wide ? (_) => setState(() => _drag = width) : null,
              onHorizontalDragUpdate: wide
                  ? (details) {
                      final dx = details.delta.dx;
                      // Clamp every step so reversing at the edge responds immediately.
                      setState(() => _drag = fit((_drag ?? width) + (rtl ? dx : -dx)));
                    }
                  : null,
              onHorizontalDragEnd: wide ? (_) => _commit(_drag) : null,
              onHorizontalDragCancel: wide ? () => setState(() => _drag = null) : null,
              child: wide
                  ? VerticalDivider(width: _handle, thickness: active ? 3 : 1, color: active ? colors.primary : null)
                  : const Divider(height: 1),
            ),
          ),
          SizedBox(
            width: wide ? width : null,
            height: wide ? null : (box.maxHeight - 1).clamp(0.0, double.infinity) * 4 / 9,
            child: widget.history,
          ),
        ],
      );
    });
  }
}
