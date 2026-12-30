// Real DshRemoteRelayBackend against loopback FakeRemoteServers: switching
// between two servers never signs out of the other server, each origin's
// stored sign-in is restored when it becomes active again, and the switch
// sheet's sign-in probe sees the inactive server's saved sign-in.

@Timeout(Duration(minutes: 3))
library;

import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../packages/dsh_remote/test/support/fake_remote.dart';

class _NoLocal extends LocalConnectionController {
  @override
  Future<HostConnection?> build() async => null;
}

int _logins(FakeRemoteServer server) => server.requests.where((request) => request == 'POST /api/v1/auth/login').length;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<(ProviderContainer, FakeRemoteServer, FakeRemoteServer)> start() async {
    final a = await FakeRemoteServer.start();
    final b = await FakeRemoteServer.start();
    final container = ProviderContainer(
      overrides: [
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        localConnectionProvider.overrideWith(_NoLocal.new),
        networkKicksProvider.overrideWithValue(const Stream<void>.empty()),
        urlOpenerProvider.overrideWithValue((_) async => true),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(a.close);
    addTearDown(b.close);
    return (container, a, b);
  }

  test('A -> B -> A keeps A signed in without signing out', () async {
    final (container, a, b) = await start();
    final server = container.read(relayServerProvider.notifier);
    await server.loginWithPassword(
      server: a.url.origin,
      email: FakeRemoteServer.account,
      password: FakeRemoteServer.password,
    );
    expect(container.read(relayServerProvider), a.url.origin);
    expect(container.read(relayServersProvider), [a.url.origin]);
    expect((await container.read(relayAccountProvider.future)).signedIn, isTrue);
    expect(_logins(a), 1);

    // Switching to B does not sign out of A and leaves A's credentials in place.
    await server.useServer(b.url.origin);
    expect(container.read(relayServerProvider), b.url.origin);
    expect((await container.read(relayAccountProvider.future)).signedIn, isFalse);
    expect(container.read(relayServersProvider), [a.url.origin, b.url.origin]);
    expect(await container.read(relayServerSignedInProvider(a.url.origin).future), isTrue);
    expect(await container.read(relayServerSignedInProvider(b.url.origin).future), isFalse);

    // Back on A: the stored sign-in comes back without another login.
    await server.useServer(a.url.origin);
    expect((await container.read(relayAccountProvider.future)).signedIn, isTrue);
    expect(_logins(a), 1);
    expect(container.read(relayServersProvider), [a.url.origin, b.url.origin]);
  });

  test('each server keeps its own sign-in', () async {
    final (container, a, b) = await start();
    final server = container.read(relayServerProvider.notifier);
    await server.loginWithPassword(
      server: a.url.origin,
      email: FakeRemoteServer.account,
      password: FakeRemoteServer.password,
    );
    await server.loginWithPassword(
      server: b.url.origin,
      email: FakeRemoteServer.account,
      password: FakeRemoteServer.password,
    );
    expect(_logins(a), 1);
    expect(_logins(b), 1);
    expect((await container.read(relayAccountProvider.future)).signedIn, isTrue);
    expect(await container.read(relayServerSignedInProvider(a.url.origin).future), isTrue);
    expect(await container.read(relayServerSignedInProvider(b.url.origin).future), isTrue);

    await server.useServer(a.url.origin);
    expect((await container.read(relayAccountProvider.future)).signedIn, isTrue);
    await server.useServer(b.url.origin);
    expect((await container.read(relayAccountProvider.future)).signedIn, isTrue);
    expect(_logins(a), 1);
    expect(_logins(b), 1);
    expect(container.read(relayServersProvider), [a.url.origin, b.url.origin]);
  });

  test('switching does not present the previous server account as the current one', () async {
    final (container, a, b) = await start();
    final server = container.read(relayServerProvider.notifier);
    await server.loginWithPassword(
      server: a.url.origin,
      email: FakeRemoteServer.account,
      password: FakeRemoteServer.password,
    );
    final aAccount = await container.read(relayAccountProvider.future);
    expect(aAccount.signedIn, isTrue);
    await server.useServer(b.url.origin);
    final immediate = container.read(currentRelayAccountProvider).value;
    // B has not loaded yet: A's account (signed in, with A's hosts) must
    // never be handed out as the state of the newly selected server.
    expect(immediate?.signedIn ?? false, isFalse);
    // The underlying provider still keeps it only as loading's previous value.
    expect(container.read(currentRelayAccountProvider).isLoading, isTrue);
    final bAccount = await container.read(relayAccountProvider.future);
    expect(bAccount.signedIn, isFalse);
  });
}
