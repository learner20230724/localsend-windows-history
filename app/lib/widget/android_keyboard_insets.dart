import 'package:flutter/widgets.dart';

/// Some Android keyboards leave their bottom inset behind after the editor loses focus.
/// Apply the correction above the Navigator so it also covers routes opened by plugins.
class AndroidKeyboardInsets extends StatelessWidget {
  final Widget child;

  const AndroidKeyboardInsets({super.key, required this.child});

  static bool _hasKeyboardTarget() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) {
      return false;
    }
    final editor = context.findAncestorWidgetOfExactType<EditableText>();
    return editor != null && !editor.readOnly && editor.keyboardType != TextInputType.none;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: FocusManager.instance,
      child: child,
      builder: (context, child) {
        var media = MediaQuery.of(context);
        if (media.viewInsets.bottom > 0 && !_hasKeyboardTarget()) {
          // Restore the navigation safe area that the reported keyboard obscured.
          media = media.copyWith(
            viewInsets: media.viewInsets.copyWith(bottom: 0),
            padding: media.padding.copyWith(bottom: media.viewPadding.bottom),
          );
        }
        return MediaQuery(data: media, child: child!);
      },
    );
  }
}
