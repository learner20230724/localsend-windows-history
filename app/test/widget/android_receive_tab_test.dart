import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/receive_history_page.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/android_keyboard_insets.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  String get alias => 'Test Phone';

  @override
  bool get enableAnimations => false;
}

class _SettingsService extends SettingsService {
  _SettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _Offline extends InitLocalIpAction {
  @override
  NetworkState reduce() => state;

  @override
  void after() {}
}

class _LocalIps extends LocalIpService {
  _LocalIps(super.settingsService);

  @override
  InitLocalIpAction get initialAction => _Offline();
}

void main() {
  testWidgets('Android Receive tab keeps the link button reachable and opens history with a stale IME inset', (tester) async {
    tester.view.devicePixelRatio = 3.5;
    tester.view.physicalSize = const Size(1264, 2800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MockPersistenceService();
    when(store.getReceiveHistory()).thenReturn([]);
    await tester.runAsync(() => LocaleSettings.setLocale(AppLocale.zhCn));
    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          tvProvider.overrideWithValue(false),
          animationProvider.overrideWithBuilder((_) => false),
          persistenceProvider.overrideWithValue(store),
          settingsProvider.overrideWithNotifier((_) => _SettingsService(store)),
          localIpProvider.overrideWithNotifier((ref) => _LocalIps(ref.notifier(settingsProvider))),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewPadding: const EdgeInsets.only(top: 32, bottom: 24),
              padding: const EdgeInsets.only(top: 32),
              viewInsets: const EdgeInsets.only(bottom: 1291 / 3.5),
            ),
            child: AndroidKeyboardInsets(child: child!),
          ),
          home: Scaffold(
            body: const SafeArea(child: ReceiveTab()),
            bottomNavigationBar: NavigationBar(
              destinations: HomeTab.values.map((tab) => NavigationDestination(icon: Icon(tab.icon), label: tab.label)).toList(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // No scrolling: the entire button must fit above navigation, inside the previously lost area.
    final label = find.text('通过链接接收');
    expect(label.hitTestable(), findsOneWidget);
    final button = find.ancestor(of: label, matching: find.byWidgetPredicate((widget) => widget is OutlinedButton));
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    final rect = tester.getRect(button);
    expect(rect.top, greaterThan((2800 - 1291) / 3.5));
    expect(rect.bottom, lessThan(tester.getTopLeft(find.byType(NavigationBar)).dy));

    await tester.tap(find.byIcon(Icons.history));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiveHistoryPage), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
