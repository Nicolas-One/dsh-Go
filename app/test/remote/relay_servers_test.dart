// Saved DSH Remote servers: selecting a server registers it in the switch
// list, the list persists across restarts, the legacy single-server
// preference migrates into it, and returning to the hosted server keeps it.
import 'dart:convert';

import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_relay.dart';

const _a = 'https://a.example.com';
const _b = 'https://b.example.com';

class _NoLocal extends LocalConnectionController {
  @override
  Future<HostConnection?> build() async => null;
}

class _FailingLogin extends FakeRelayBackend {
  @override
  Future<RelayUser> loginWithPassword(String email, String password) async {
    passwordLogins.add((email, password));
    throw const HostLinkError(HostLinkErrorKind.authFailed, '邮箱或密码不正确');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemorySecretStore secrets;

  ProviderContainer container({FakeRelayBackend? relay}) {
    final c = ProviderContainer(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        localConnectionProvider.overrideWith(_NoLocal.new),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
        urlOpenerProvider.overrideWithValue((_) async => true),
        relayBackendProvider.overrideWithValue(relay ?? FakeRelayBackend(user: sampleRelayUser)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<ProviderContainer> started({FakeRelayBackend? relay}) async {
    final c = container(relay: relay);
    c.read(relayServerProvider);
    await pumpEventQueue();
    await c.read(relayServersProvider.notifier).ready;
    await pumpEventQueue();
    return c;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secrets = MemorySecretStore();
  });

  test('switching to a server records it and a restart restores the list', () async {
    final c = await started();
    await c.read(relayServerProvider.notifier).useServer(' $_a/ ');
    expect(c.read(relayServerProvider), _a);
    expect(c.read(relayServersProvider), [_a]);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(RelayServersController.prefsKey)!), [_a]);

    final again = await started();
    expect(again.read(relayServerProvider), _a);
    expect(again.read(relayServersProvider), [_a]);
  });

  test('a legacy single-server selection migrates into the saved list', () async {
    SharedPreferences.setMockInitialValues({RelayServerController.prefsKey: _b});
    final c = await started();
    expect(c.read(relayServerProvider), _b);
    expect(c.read(relayServersProvider), [_b]);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(RelayServersController.prefsKey)!), [_b]);
  });

  test('a legacy server is merged with an existing saved list', () async {
    SharedPreferences.setMockInitialValues({
      RelayServersController.prefsKey: jsonEncode([_b]),
      RelayServerController.prefsKey: _a,
    });
    final c = await started();
    expect(c.read(relayServersProvider), [_b, _a]);
  });

  test('the official server is never stored as a custom server and duplicates collapse', () async {
    final c = await started();
    final server = c.read(relayServerProvider.notifier);
    await server.useServer(defaultRelayServer);
    expect(c.read(relayServerProvider), isNull);
    expect(c.read(relayServersProvider), isEmpty);
    await server.useServer(_a);
    await server.useServer('$_a/');
    expect(c.read(relayServersProvider), [_a]);
  });

  test('returning to the official server keeps the saved servers', () async {
    final c = await started();
    final server = c.read(relayServerProvider.notifier);
    await server.useServer(_a);
    await server.useServer(_b);
    expect(c.read(relayServersProvider), [_a, _b]);

    await server.useDefault();
    expect(c.read(relayServerProvider), isNull);
    expect(c.read(relayServersProvider), [_a, _b]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(RelayServerController.prefsKey), isNull);
    expect(jsonDecode(prefs.getString(RelayServersController.prefsKey)!), [_a, _b]);
  });

  test('an invalid server is rejected without touching the saved list', () async {
    final c = await started();
    await expectLater(
      c.read(relayServerProvider.notifier).useServer('http://public.example.com'),
      throwsA(isA<HostLinkError>()),
    );
    expect(c.read(relayServerProvider), isNull);
    expect(c.read(relayServersProvider), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(RelayServersController.prefsKey), isNull);
  });

  test('password sign-in registers the target server', () async {
    final relay = FakeRelayBackend();
    final c = await started(relay: relay);
    await c
        .read(relayServerProvider.notifier)
        .loginWithPassword(server: ' $_b/ ', email: 'me@example.com', password: 'pw');
    expect(c.read(relayServerProvider), _b);
    expect(c.read(relayServersProvider), [_b]);
    expect(relay.passwordLogins, [('me@example.com', 'pw')]);
  });

  test('a failed password sign-in still leaves its server in the saved list', () async {
    final relay = _FailingLogin();
    final c = await started(relay: relay);
    await expectLater(
      c.read(relayServerProvider.notifier).loginWithPassword(server: _b, email: 'me@example.com', password: 'wrong'),
      throwsA(isA<HostLinkError>()),
    );
    expect(c.read(relayServerProvider), _b);
    expect(c.read(relayServersProvider), [_b]);
  });
}
