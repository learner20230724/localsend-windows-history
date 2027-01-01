import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/nearby_devices_state.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/tabs/send_tab.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/dialogs/add_file_dialog.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

const _receiver = Device(
  signalingId: null,
  ip: '192.0.2.5',
  version: '2.2',
  port: 53317,
  https: true,
  fingerprint: 'receiver',
  alias: 'Test Laptop',
  deviceModel: null,
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

class _Preferences extends Fake implements PersistenceService {
  @override
  List<FavoriteDevice> getFavorites() => [];
}

class _Settings extends Fake implements SettingsState {
  @override
  SendMode get sendMode => SendMode.single;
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

class _NoIsolates extends Fake implements IsolateController {}

class _Nearby extends NearbyDevicesService {
  _Nearby(FavoritesService favorites)
      : super(isolateController: _NoIsolates(), favoriteService: favorites, discoveryLogs: DiscoveryLogger());

  @override
  NearbyDevicesState init() => const NearbyDevicesState(
    runningFavoriteScan: false,
    runningIps: {},
    devices: {'receiver': _receiver},
    signalingDevices: {},
  );
}

class _Sender extends SendNotifier {
  final calls = <({Device target, List<CrossFile> files, bool background})>[];

  @override
  Future<void> startSession({required Device target, required List<CrossFile> files, required bool background}) async {
    calls.add((target: target, files: files, background: background));
  }
}

CrossFile _image(String name) => CrossFile(
  name: name,
  fileType: FileType.image,
  size: 32,
  path: null,
  asset: null,
  thumbnail: null,
  bytes: null,
  lastModified: null,
  lastAccessed: null,
);

void main() {
  for (final cancel in [false, true]) {
    testWidgets(cancel ? 'Send tab cancels a queued recipient' : 'Send tab sends one complete batch after an immediate device tap', (tester) async {
      final preferences = _Preferences();
      final sender = _Sender();
      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            tvProvider.overrideWithValue(false),
            animationProvider.overrideWithBuilder((_) => false),
            persistenceProvider.overrideWithValue(preferences),
            settingsProvider.overrideWithNotifier((_) => _SettingsService(preferences)),
            localIpProvider.overrideWithNotifier((ref) => _LocalIps(ref.notifier(settingsProvider))),
            nearbyDevicesProvider.overrideWithNotifier((ref) => _Nearby(ref.notifier(favoritesProvider))),
            sendProvider.overrideWithNotifier((_) => sender),
          ],
          child: MaterialApp(
            theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.grey)),
            home: const Scaffold(body: SendTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final ref = tester.element(find.byType(SendTab)).ref;
      final first = _image('first.jpg');
      final last = _image('last.jpg');
      final gate = Completer<CrossFile>();
      // Hold the second image back as if the gallery were still resolving its original file.
      final preparing = MediaPreparation.prepare(ref, [0, 1], (i) => i == 0 ? Future.value(first) : gate.future);
      await tester.pumpAndSettle();
      expect(find.textContaining('1/2'), findsOneWidget);
      await tester.tap(find.text(_receiver.alias));
      await tester.pumpAndSettle();
      expect(find.byType(AddFileDialog), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(sender.calls, isEmpty);
      if (cancel) {
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
        await tester.pumpAndSettle();
      }
      gate.complete(last);
      await tester.pumpAndSettle();
      await preparing;
      expect(find.byType(AlertDialog), findsNothing);
      expect(ref.read(selectedSendingFilesProvider), [first, last]);
      if (cancel) {
        expect(sender.calls, isEmpty);
      } else {
        expect(sender.calls, hasLength(1));
        expect(sender.calls.single.target, same(_receiver));
        expect(sender.calls.single.files, [first, last]);
        expect(sender.calls.single.background, isFalse);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
