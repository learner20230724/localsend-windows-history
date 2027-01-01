import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/widget/android_keyboard_insets.dart';

const _screen = Size(1264, 2800);
const _scale = 3.5;
const _height = 2800 / _scale;
const _keyboard = 1291 / _scale;
const _viewPadding = EdgeInsets.fromLTRB(11, 34, 17, 24);
const _safe = EdgeInsets.fromLTRB(8, 34, 12, 24);
const _sides = EdgeInsets.fromLTRB(3, 0, 5, 0);
const _actions = Key('actions');

/// An ordinary page keeps its actions at the bottom of the safe area.
/// The home page also reserves space for a Material navigation bar.
Widget _page({bool home = false}) {
  return Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          if (!home) const TextField(showCursor: false),
          const Spacer(),
          const SizedBox(key: _actions, width: double.infinity, height: 52, child: Center(child: Text('Send'))),
        ],
      ),
    ),
    bottomNavigationBar: home
        ? NavigationBar(
            destinations: const [
              NavigationDestination(icon: Icon(Icons.download), label: 'Receive'),
              NavigationDestination(icon: Icon(Icons.upload), label: 'Send'),
            ],
          )
        : null,
  );
}

Future<ValueNotifier<double>> _mount(WidgetTester tester, {bool home = false, double bottom = 0}) async {
  tester.view.devicePixelRatio = _scale;
  tester.view.physicalSize = _screen;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final reportedBottom = ValueNotifier<double>(bottom);
  addTearDown(reportedBottom.dispose);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: reportedBottom,
        child: child,
        builder: (context, inset, navigator) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            viewPadding: _viewPadding,
            viewInsets: _sides.copyWith(bottom: inset),
            padding: _safe.copyWith(bottom: inset == 0 ? _safe.bottom : 0),
          ),
          child: AndroidKeyboardInsets(child: navigator!),
        ),
      ),
      home: _page(home: home),
    ),
  );
  await tester.pumpAndSettle();
  return reportedBottom;
}

double _actionBottom(WidgetTester tester) => tester.getBottomLeft(find.byKey(_actions)).dy;

void _expectMetrics(WidgetTester tester, {bool editing = false}) {
  // Inspect the route's input, before Scaffold and SafeArea consume any padding.
  final metrics = tester.element(find.byType(Scaffold)).getInheritedWidgetOfExactType<MediaQuery>()!.data;
  expect(metrics.size, _screen / _scale);
  expect(metrics.devicePixelRatio, _scale);
  expect(metrics.viewPadding, _viewPadding);
  expect(metrics.padding, editing ? _safe.copyWith(bottom: 0) : _safe);
  expect(metrics.viewInsets, editing ? _sides.copyWith(bottom: _keyboard) : _sides);
}

void main() {
  for (final home in [true, false]) {
    final layout = home ? 'home navigation' : 'bottom action row';
    testWidgets('a false keyboard inset leaves the $layout in place', (tester) async {
      final reported = await _mount(tester, home: home);
      _expectMetrics(tester);
      final normalBottom = _actionBottom(tester);
      if (home) {
        expect(normalBottom, closeTo(tester.getTopLeft(find.byType(NavigationBar)).dy, 0.01));
        expect(tester.getBottomLeft(find.byType(NavigationBar)).dy, closeTo(_height, 0.01));
      } else {
        expect(normalBottom, closeTo(_height - _safe.bottom, 0.01));
      }

      reported.value = _keyboard;
      await tester.pumpAndSettle();
      _expectMetrics(tester);
      expect(_actionBottom(tester), closeTo(normalBottom, 0.01));
      if (home) {
        expect(tester.getTopLeft(find.byType(NavigationBar)).dy, closeTo(normalBottom, 0.01));
      }

      reported.value = 0;
      await tester.pumpAndSettle();
      _expectMetrics(tester);
      expect(_actionBottom(tester), closeTo(normalBottom, 0.01));
    });
  }

  testWidgets('a real text field honors the IME until focus leaves, even if the reported inset stays stuck', (tester) async {
    await _mount(tester, bottom: _keyboard);
    _expectMetrics(tester);
    expect(_actionBottom(tester), closeTo(_height - _safe.bottom, 0.01));

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasPrimaryFocus, isTrue);
    _expectMetrics(tester, editing: true);
    expect(_actionBottom(tester), closeTo(_height - _keyboard, 0.01));

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    _expectMetrics(tester);
    expect(_actionBottom(tester), closeTo(_height - _safe.bottom, 0.01));
  });

  testWidgets('popping a focused editor restores home without waiting for another platform metrics event', (tester) async {
    final reported = await _mount(tester, home: true);
    final homeBottom = _actionBottom(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push<void>(MaterialPageRoute<void>(builder: (_) => _page())));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    reported.value = _keyboard;
    await tester.pumpAndSettle();
    _expectMetrics(tester, editing: true);
    expect(_actionBottom(tester), closeTo(_height - _keyboard, 0.01));

    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    _expectMetrics(tester);
    expect(_actionBottom(tester), closeTo(homeBottom, 0.01));
  });
}
