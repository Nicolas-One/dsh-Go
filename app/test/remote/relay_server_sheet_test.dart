// Server switching from the Remote page: the signed-in account card and the
// signed-out login card both open the switch list, switch servers without
// signing out of the other one, and add a new server through the email form.
import 'dart:convert';

import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/remote/relay_login_sheet.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:dsh_app/ui/remote/server_switch_sheet.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';

const _saved = 'https://relay.example.com';

class _Fixture {
  _Fixture(this.container, this.backends);

  final ProviderContainer container;
  final Map<String, FakeRelayBackend> backends;
}

Future<void> _frames(WidgetTester tester, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<_Fixture> _pump(WidgetTester tester, {bool signedIn = true, List<String> saved = const [_saved]}) async {
  SharedPreferences.setMockInitialValues({if (saved.isNotEmpty) RelayServersController.prefsKey: jsonEncode(saved)});
  usePhoneSurface(tester);
  final backends = <String, FakeRelayBackend>{};
  await tester.pumpWidget(
    goldenApp(
      home: const RemoteScreen(),
      brightness: Brightness.light,
      overrides: [
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        relayBackendProvider.overrideWith((ref) {
          final origin = ref.watch(relayServerProvider) ?? defaultRelayServer;
          return backends[origin] ??= FakeRelayBackend(
            user: signedIn && origin == defaultRelayServer ? sampleRelayUser : null,
          );
        }),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
        localRuntimeProvider.overrideWith(
          () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
        ),
      ],
    ),
  );
  await _frames(tester);
  final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  return _Fixture(container, backends);
}

void main() {
  testWidgets('signed-in account opens the switch sheet and switches without signing out', (tester) async {
    final f = await _pump(tester);
    expect(find.byKey(const ValueKey('remote-account')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-server-switch')));
    await _frames(tester);
    expect(find.byType(RelayServerSheet), findsOneWidget);
    final official = find.byKey(const ValueKey('relay-server-$defaultRelayServer'));
    final saved = find.byKey(const ValueKey('relay-server-$_saved'));
    expect(official, findsOneWidget);
    expect(saved, findsOneWidget);
    expect(find.byKey(const ValueKey('relay-server-add')), findsOneWidget);
    final sheet = find.byType(RelayServerSheet);
    expect(find.descendant(of: sheet, matching: find.text('官方服务器')), findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('已登录')),
      findsOneWidget,
      reason: 'the selected server shows its account state',
    );
    expect(
      find.descendant(of: sheet, matching: find.text('未登录')),
      findsOneWidget,
      reason: 'a saved server without credentials is probed',
    );
    expect(find.descendant(of: official, matching: find.byIcon(AppIcons.selected)), findsOneWidget);
    expect(find.descendant(of: saved, matching: find.byIcon(AppIcons.selected)), findsNothing);

    await tester.tap(saved);
    await _frames(tester);
    expect(find.byType(RelayServerSheet), findsNothing);
    expect(f.container.read(relayServerProvider), _saved);
    expect(f.container.read(relayServersProvider), [_saved]);
    expect(f.backends[defaultRelayServer]!.user, isNotNull, reason: 'switching never signs out the other server');
    expect((await f.container.read(relayAccountProvider.future)).signedIn, isFalse);

    // Signed out on the saved server: the login card still offers the list,
    // and switching back to the signed-in official server needs no new login.
    expect(find.byKey(const ValueKey('remote-server-switch')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-server-switch')));
    await _frames(tester);
    expect(find.byType(RelayServerSheet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('relay-server-$defaultRelayServer')));
    await _frames(tester);
    expect(find.byType(RelayServerSheet), findsNothing);
    expect(f.container.read(relayServerProvider), isNull);
    expect((await f.container.read(relayAccountProvider.future)).signedIn, isTrue);
    expect(find.text(sampleRelayUser.displayName), findsOneWidget);
  });

  testWidgets('the sheet adds a server through the email form and switches to it', (tester) async {
    final f = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('remote-server-switch')));
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('relay-server-add')));
    await _frames(tester);
    expect(find.byType(SelfHostedLoginSheet), findsOneWidget);
    final fields = find.descendant(of: find.byType(SelfHostedLoginSheet), matching: find.byType(TextField));
    expect(fields, findsNWidgets(3));
    await tester.enterText(fields.at(0), 'new.example.com');
    await tester.enterText(fields.at(1), 'me@example.com');
    await tester.enterText(fields.at(2), 'pw');
    await tester.tap(
      find.descendant(of: find.byType(SelfHostedLoginSheet), matching: find.widgetWithText(FilledButton, '登录')),
    );
    await _frames(tester);
    expect(find.byType(SelfHostedLoginSheet), findsNothing);
    expect(find.byType(RelayServerSheet), findsNothing, reason: 'the switch list closes after picking the new server');
    expect(f.container.read(relayServerProvider), 'https://new.example.com');
    expect(f.container.read(relayServersProvider), [_saved, 'https://new.example.com']);
    expect(f.backends['https://new.example.com']!.passwordLogins, [('me@example.com', 'pw')]);
    expect((await f.container.read(relayAccountProvider.future)).signedIn, isTrue);
  });

  testWidgets('signed-out login card lists saved servers', (tester) async {
    final f = await _pump(tester, signedIn: false);
    expect(find.byKey(const ValueKey('remote-server-switch')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-server-switch')));
    await _frames(tester);
    expect(find.byType(RelayServerSheet), findsOneWidget);
    expect(find.byKey(const ValueKey('relay-server-$_saved')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('relay-server-$_saved')));
    await _frames(tester);
    expect(f.container.read(relayServerProvider), _saved);
    expect(find.byType(RelayServerSheet), findsNothing);
  });

  testWidgets('signed-out without saved servers keeps the original login card', (tester) async {
    await _pump(tester, signedIn: false, saved: const []);
    expect(find.byKey(const ValueKey('remote-server-switch')), findsNothing);
    expect(find.text('自建服务端 · 邮箱登录'), findsOneWidget);
  });
}
