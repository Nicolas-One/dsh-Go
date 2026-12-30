// Desktop DevicesPage RemoteAccountCard flows: signed-out server URL validation,
// OAuth start/reopen/cancel, dsh-pairing-v1 QR + 8-digit confirmation, email/password
// + inline 2FA, signed-in host online status, multi-host concurrent sibling Hive
// join/disconnect, hostOnly mode, logout, and older-host null tolerance.

import 'dart:async';

import 'package:dsh_app/desktop/this_computer.dart';
import 'package:dsh_app/desktop/ui/devices_page.dart';
import 'package:dsh_app/state/hosts_state.dart' show urlOpenerProvider;
import 'package:dsh_app/ui/common/status_dot.dart';
import 'package:dsh_app/ui/share/qr_code.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import '../shell/adaptive/support.dart';
import 'support.dart';

Future<void> _settle(WidgetTester tester, [int frames = 30]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

class _RemoteFakeComputer extends FakeComputer {
  _RemoteFakeComputer(
    super.initial, {
    this.providersResult = (
      providers: const [
        RemoteAccountProvider(id: 'zhihu', displayName: '知乎', supportsQrLogin: true),
        RemoteAccountProvider(id: 'github', displayName: 'GitHub', supportsQrLogin: true),
      ],
      supportsPairing: true,
    ),
    this.onProviders,
    this.onPasswordLogin,
  });

  ({List<RemoteAccountProvider> providers, bool supportsPairing}) providersResult;
  final Future<({List<RemoteAccountProvider> providers, bool supportsPairing})> Function(String? serverUrl)?
  onProviders;
  final Future<RemotePasswordLoginResult> Function(String email, String password, {String? serverUrl})?
  onPasswordLogin;

  final remoteCalls = <String>[];

  void setRemoteAccount(RemoteAccountState? next) {
    state = ThisComputer(phase: state.phase, gateway: state.gateway, remoteAccount: next);
  }

  RemoteAccountState get _remote => state.remoteAccount ?? const RemoteAccountState();

  /// Saved profiles stay intact across actions; an empty list keeps the old single-server host behavior.
  List<RemoteAccountServer> _profiles({
    required String serverUrl,
    required bool signedIn,
    String? account,
    String? provider,
    bool hostOnly = false,
  }) {
    final previous = _remote.servers;
    if (previous.isEmpty) return const [];
    final next = [
      for (final s in previous)
        if (s.serverUrl == serverUrl)
          RemoteAccountServer(
            serverUrl: s.serverUrl,
            signedIn: signedIn,
            account: signedIn ? (account ?? s.account) : null,
            provider: signedIn ? (provider ?? s.provider) : null,
            hostOnly: signedIn && hostOnly,
            active: true,
          )
        else
          RemoteAccountServer(
            serverUrl: s.serverUrl,
            signedIn: s.signedIn,
            account: s.account,
            provider: s.provider,
            hostOnly: s.hostOnly,
            active: false,
          ),
    ];
    if (!next.any((s) => s.serverUrl == serverUrl)) {
      next.add(
        RemoteAccountServer(
          serverUrl: serverUrl,
          signedIn: signedIn,
          account: account,
          provider: provider,
          hostOnly: signedIn && hostOnly,
          active: true,
        ),
      );
    }
    return next;
  }

  RemoteAccountState _stateFor({
    required String serverUrl,
    required bool signedIn,
    String? account,
    String? provider,
    RemoteAccountStatus? status,
    bool hostOnly = false,
    RemoteAccountOAuth? oauth,
    RemoteAccountPairing? pairing,
    List<RemoteAccountHost> hosts = const [],
    List<String> connectedHostIds = const [],
  }) => RemoteAccountState(
    serverUrl: serverUrl,
    activeServerUrl: serverUrl,
    signedIn: signedIn,
    account: signedIn ? account : null,
    provider: signedIn ? provider : null,
    hostOnly: hostOnly,
    status: status ?? (signedIn ? RemoteAccountStatus.connected : RemoteAccountStatus.off),
    oauth: oauth,
    pairing: pairing,
    hosts: hosts,
    connectedHostId: connectedHostIds.firstOrNull,
    connectedHostIds: connectedHostIds,
    servers: _profiles(
      serverUrl: serverUrl,
      signedIn: signedIn,
      account: account,
      provider: provider,
      hostOnly: hostOnly,
    ),
  );

  @override
  Future<({List<RemoteAccountProvider> providers, bool supportsPairing})> remoteAccountProviders({
    String? serverUrl,
  }) async {
    remoteCalls.add('providers:${serverUrl ?? ''}');
    if (onProviders != null) return onProviders!(serverUrl);
    return providersResult;
  }

  @override
  Future<void> remoteSetServer(String serverUrl) async {
    remoteCalls.add('set-server:$serverUrl');
    final previous = _remote;
    if (previous.servers.isEmpty) {
      setRemoteAccount(
        RemoteAccountState(
          serverUrl: serverUrl,
          activeServerUrl: serverUrl,
          signedIn: previous.signedIn,
          account: previous.account,
          status: previous.status,
          hosts: previous.hosts,
          connectedHostIds: previous.connectedHostIds,
        ),
      );
      return;
    }
    final target = previous.servers.where((s) => s.serverUrl == serverUrl).firstOrNull;
    final signedIn = target?.signedIn ?? false;
    setRemoteAccount(
      _stateFor(
        serverUrl: serverUrl,
        signedIn: signedIn,
        account: target?.account,
        provider: target?.provider,
        hostOnly: target?.hostOnly ?? false,
        status: signedIn ? RemoteAccountStatus.connected : RemoteAccountStatus.off,
        hosts: signedIn ? previous.hosts : const [],
        connectedHostIds: signedIn ? previous.connectedHostIds : const [],
      ),
    );
  }

  @override
  Future<void> remoteOAuthStart(String providerId, {String? serverUrl}) async {
    remoteCalls.add('oauth-start:$providerId');
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: false,
        oauth: RemoteAccountOAuth(
          providerId: providerId,
          loginUrl: 'https://dsh.r2049.cn/oauth/$providerId/start',
        ),
      ),
    );
  }

  @override
  Future<void> remoteOAuthCancel() async {
    remoteCalls.add('oauth-cancel');
    setRemoteAccount(RemoteAccountState(serverUrl: _remote.serverUrl, signedIn: false));
  }

  @override
  Future<RemotePasswordLoginResult> remoteLoginPassword(
    String email,
    String password, {
    String? serverUrl,
  }) async {
    remoteCalls.add('login-password:$email:${serverUrl ?? ''}');
    if (onPasswordLogin != null) {
      return onPasswordLogin!(email, password, serverUrl: serverUrl);
    }
    setRemoteAccount(
      _stateFor(
        serverUrl: serverUrl ?? _remote.serverUrl,
        signedIn: true,
        account: email,
        status: RemoteAccountStatus.connected,
      ),
    );
    return RemotePasswordSignedIn(state.remoteAccount!);
  }

  @override
  Future<void> remoteLogin2fa(String challengeToken, String code) async {
    remoteCalls.add('login-2fa:$challengeToken:$code');
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: true,
        account: 'alice@example.com',
        status: RemoteAccountStatus.connected,
      ),
    );
  }

  @override
  Future<void> remotePairStart({String? serverUrl}) async {
    remoteCalls.add('pair-start:${serverUrl ?? ''}');
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: serverUrl ?? _remote.serverUrl,
        signedIn: false,
        pairing: const RemoteAccountPairing(
          sessionId: 'pair-1',
          qrText: 'https://dsh.r2049.cn/pair#v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYX',
          fingerprint: '0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c4b5a69788796a5b4c3d2e1f0',
          status: 'claimed',
          mobileName: '小米 14',
        ),
      ),
    );
  }

  @override
  Future<void> remotePairConfirm(String code) async {
    remoteCalls.add('pair-confirm:$code');
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: true,
        hostOnly: true,
        account: '小米 14',
        status: RemoteAccountStatus.connected,
      ),
    );
  }

  @override
  Future<void> remotePairCancel() async {
    remoteCalls.add('pair-cancel');
    setRemoteAccount(RemoteAccountState(serverUrl: _remote.serverUrl, signedIn: false));
  }

  @override
  Future<void> remoteRefreshHosts() async {
    remoteCalls.add('refresh-hosts');
  }

  @override
  Future<void> remoteConnectHost(String hostId) async {
    remoteCalls.add('connect-host:$hostId');
    final nextIds = {..._remote.connectedHostIds, hostId}.toList();
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: true,
        account: _remote.account,
        status: _remote.status,
        connectedHostIds: nextIds,
        hosts: [
          for (final h in _remote.hosts)
            RemoteAccountHost(
              id: h.id,
              name: h.name,
              platform: h.platform,
              online: h.online,
              harnessVersion: h.harnessVersion,
              identityKey: h.identityKey,
              connected: nextIds.contains(h.id),
            ),
        ],
      ),
    );
  }

  @override
  Future<void> remoteDisconnectHost({String? hostId}) async {
    remoteCalls.add('disconnect-host:${hostId ?? '*'}');
    final nextIds = hostId == null
        ? const <String>[]
        : [
            for (final id in _remote.connectedHostIds)
              if (id != hostId) id,
          ];
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: true,
        account: _remote.account,
        status: _remote.status,
        connectedHostIds: nextIds,
        hosts: [
          for (final h in _remote.hosts)
            RemoteAccountHost(
              id: h.id,
              name: h.name,
              platform: h.platform,
              online: h.online,
              harnessVersion: h.harnessVersion,
              identityKey: h.identityKey,
              connected: nextIds.contains(h.id),
            ),
        ],
      ),
    );
  }

  @override
  Future<void> remoteRemoveHost(String hostId) async {
    remoteCalls.add('remove-host:$hostId');
    final nextIds = _remote.connectedHostIds.where((id) => id != hostId).toList();
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: _remote.serverUrl,
        signedIn: true,
        account: _remote.account,
        status: _remote.status,
        connectedHostIds: nextIds,
        hosts: [
          for (final h in _remote.hosts)
            if (h.id != hostId) h,
        ],
      ),
    );
  }

  @override
  Future<void> remoteLogout() async {
    remoteCalls.add('logout');
    setRemoteAccount(
      _stateFor(serverUrl: _remote.serverUrl, signedIn: false, status: RemoteAccountStatus.off),
    );
  }

  @override
  Future<void> remoteRemoveServer(String serverUrl) async {
    remoteCalls.add('remove-server:$serverUrl');
    final previous = _remote;
    setRemoteAccount(
      RemoteAccountState(
        serverUrl: previous.serverUrl,
        activeServerUrl: previous.activeServerUrl,
        signedIn: previous.signedIn,
        account: previous.account,
        provider: previous.provider,
        hostOnly: previous.hostOnly,
        status: previous.status,
        hosts: previous.hosts,
        connectedHostId: previous.connectedHostId,
        connectedHostIds: previous.connectedHostIds,
        servers: [
          for (final s in previous.servers)
            if (s.serverUrl != serverUrl) s,
        ],
      ),
    );
  }
}

Widget _harness(_RemoteFakeComputer fake, {List<Uri>? openedUrls, Brightness brightness = Brightness.light}) =>
    ProviderScope(
      overrides: [
        ...desktopOverrides(fake: fake),
        if (openedUrls != null)
          urlOpenerProvider.overrideWithValue((uri) async {
            openedUrls.add(uri);
            return true;
          }),
      ],
      child: testApp(const DevicesPage(), brightness: brightness),
    );

void main() {
  setUpAll(loadDesktopFonts);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });

  tearDown(thawClocks);

  test('ThisComputer equality includes remoteAccount', () {
    final g = sampleGateway(pairing: samplePairing());
    final a = ThisComputer(phase: ThisComputerPhase.ready, gateway: g);
    final b = ThisComputer(
      phase: ThisComputerPhase.ready,
      gateway: g,
      remoteAccount: const RemoteAccountState(signedIn: true, account: 'alice'),
    );
    expect(a, isNot(equals(b)));
    expect(a.hashCode, isNot(equals(b.hashCode)));
  });

  testWidgets('hides RemoteAccountCard cleanly when older host returns no remoteAccount state', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(phase: ThisComputerPhase.ready, gateway: sampleGateway(pairing: samplePairing())),
    );
    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    expect(find.byKey(const ValueKey('devices-relay-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-account-card')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-out flows: server validation, OAuth start/reopen/cancel, and dsh-pairing-v1 8-digit flow', (
    tester,
  ) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final opened = <Uri>[];
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(serverUrl: 'https://dsh.r2049.cn', signedIn: false),
      ),
    );

    await tester.pumpWidget(_harness(fake, openedUrls: opened));
    await _settle(tester);

    final card = find.byKey(const ValueKey('devices-remote-account-card'));
    expect(card, findsOneWidget);
    expect(tester.widget<GlassSurface>(card).tier, GlassTier.card);
    expect(tester.widget<GlassSurface>(card).borderRadius, AppShape.radiusXl);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-server-badge')), findsOneWidget);
    expect(find.text('dsh.r2049.cn'), findsOneWidget);

    // Expand login panel -> loads providers with GitHub ordered first + pairing button.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-expand')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-expand')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('providers:https://dsh.r2049.cn'));
    expect(find.byKey(const ValueKey('devices-remote-oauth-github')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-oauth-zhihu')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-pair-start')), findsOneWidget);

    // Reject public http:// server URL inline without calling host.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-server-input')), 'http://public.example.com');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-server-apply')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-apply')));
    await _settle(tester);
    expect(fake.remoteCalls.where((c) => c.startsWith('set-server:')), isEmpty);
    expect(find.textContaining('https://'), findsWidgets);

    // Accept valid custom https:// server URL and normalize trailing slash.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-server-input')), 'https://remote.example.com/');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-server-apply')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-apply')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('set-server:https://remote.example.com'));

    // Start OAuth -> opens browser URL, shows waiting card, Reopen opens again, Cancel clears it.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-oauth-github')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-oauth-github')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('oauth-start:github'));
    expect(opened, [Uri.parse('https://dsh.r2049.cn/oauth/github/start')]);
    expect(find.byKey(const ValueKey('devices-remote-oauth-waiting')), findsOneWidget);
    // Collapse toggle is hidden while OAuth is active (cancel button owns dismissal).
    expect(find.byKey(const ValueKey('devices-remote-expand')), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-oauth-reopen')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-oauth-reopen')));
    await _settle(tester);
    expect(opened, hasLength(2));

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-oauth-cancel')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-oauth-cancel')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('oauth-cancel'));
    expect(find.byKey(const ValueKey('devices-remote-oauth-waiting')), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-expand')), findsOneWidget);

    // Start dsh-pairing-v1 phone QR pairing -> shows QR, fingerprint, claimed mobile, 8-digit code confirm.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-pair-start')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-pair-start')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-pairing-active')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-expand')), findsNothing);
    expect(
      find.descendant(of: find.byKey(const ValueKey('devices-remote-pairing-active')), matching: find.byType(QrCodeView)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('devices-remote-pair-fingerprint')), findsOneWidget);
    expect(find.textContaining('小米 14'), findsWidgets);

    // Rejects short code without calling host.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-pair-code-input')), '1234');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-pair-confirm')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-pair-confirm')));
    await _settle(tester);
    expect(fake.remoteCalls.where((c) => c.startsWith('pair-confirm:')), isEmpty);

    // Valid 8-digit code confirms pairing and lands in hostOnly signed-in mode.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-pair-code-input')), '12345678');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-pair-confirm')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-pair-confirm')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('pair-confirm:12345678'));
    expect(find.byKey(const ValueKey('devices-remote-host-only-badge')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-refresh')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-out email + obscured password + inline 2FA transitions cleanly to signed-in', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(serverUrl: 'https://self.example.com', signedIn: false),
      ),
      providersResult: (providers: const [], supportsPairing: false),
      onPasswordLogin: (email, password, {serverUrl}) async => const RemotePasswordNeeds2fa(
        'tok-2fa-9',
        '请输入验证器中的 6 位验证码',
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-expand')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-expand')));
    await _settle(tester);

    final passwordField = tester.widget<TextField>(find.byKey(const ValueKey('devices-remote-password-input')));
    expect(passwordField.obscureText, isTrue);

    await tester.enterText(find.byKey(const ValueKey('devices-remote-email-input')), 'alice@example.com');
    await tester.enterText(find.byKey(const ValueKey('devices-remote-password-input')), 'top-secret-pw');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-password-submit')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-password-submit')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('login-password:alice@example.com:https://self.example.com'));
    expect(find.byKey(const ValueKey('devices-remote-2fa-input')), findsOneWidget);
    expect(find.text('请输入验证器中的 6 位验证码'), findsOneWidget);
    // Password was cleared and is never visible in plaintext.
    expect(find.textContaining('top-secret-pw'), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('devices-remote-2fa-input')), '654321');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-2fa-submit')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-2fa-submit')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('login-2fa:tok-2fa-9:654321'));
    expect(find.byKey(const ValueKey('devices-remote-account-name')), findsOneWidget);
    expect(find.text('alice@example.com'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-in shows host online, concurrent multi-host sibling Hive join/disconnect, refresh, and logout', (
    tester,
  ) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(
          pairing: samplePairing(),
          relay: const GatewayRelayState(
            enabled: true,
            url: 'https://relay.example.com/gw',
            hasToken: true,
            status: GatewayRelayStatus.connected,
          ),
        ),
        remoteAccount: const RemoteAccountState(
          serverUrl: 'https://dsh.r2049.cn',
          signedIn: true,
          account: 'chimney',
          status: RemoteAccountStatus.connected,
          connectedHostIds: ['mac-studio'],
          hosts: [
            RemoteAccountHost(
              id: 'mac-studio',
              name: '工作室 Mac Studio',
              platform: 'darwin',
              online: true,
              harnessVersion: '0.3.2',
              connected: true,
            ),
            RemoteAccountHost(
              id: 'linux-box',
              name: 'Linux 编译机',
              platform: 'linux',
              online: true,
              harnessVersion: '0.3.2',
              connected: false,
            ),
            RemoteAccountHost(
              id: 'home-nas',
              name: '书房 NAS',
              platform: 'linux',
              online: false,
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    expect(find.byKey(const ValueKey('devices-remote-account-name')), findsOneWidget);
    expect(find.text('chimney'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-status')), findsOneWidget);
    expect(find.text('主机已上线'), findsOneWidget);
    final statusDot = tester.widget<StatusDot>(
      find
          .descendant(of: find.byKey(const ValueKey('devices-remote-account-card')), matching: find.byType(StatusDot))
          .first,
    );
    expect(statusDot.tone, StatusTone.ok);

    // Pair pane reflects cross-network scope from self-hosted relay.
    expect(find.byKey(const ValueKey('devices-pair-scope')), findsOneWidget);
    expect(find.textContaining('已附带自建中继'), findsOneWidget);

    // Offline host button is disabled and exposes a remove button with confirmation.
    final offlineBtn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('devices-remote-host-action-home-nas')),
    );
    expect(offlineBtn.onPressed, isNull);
    expect(find.byKey(const ValueKey('devices-remote-host-remove-linux-box')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-host-remove-home-nas')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-host-remove-home-nas')));
    await _settle(tester);
    expect(find.text('移除「书房 NAS」？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '移除'));
    await _settle(tester);
    expect(fake.remoteCalls, contains('remove-host:home-nas'));
    expect(find.byKey(const ValueKey('devices-remote-host-home-nas')), findsNothing);

    // Join second online sibling concurrently while mac-studio remains connected.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-host-action-linux-box')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-host-action-linux-box')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('connect-host:linux-box'));
    expect(find.widgetWithText(TextButton, '断开'), findsNWidgets(2));

    // Disconnect only mac-studio; linux-box stays connected.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-host-action-mac-studio')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-host-action-mac-studio')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('disconnect-host:mac-studio'));
    expect(find.widgetWithText(TextButton, '断开'), findsOneWidget);

    // Refresh & Logout.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-refresh')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-refresh')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('refresh-hosts'));

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-logout')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-logout')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('logout'));
    expect(find.byKey(const ValueKey('devices-remote-expand')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('applying a custom server while initial providers request is in flight discards stale response', (
    tester,
  ) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);

    final slowDefault = Completer<({List<RemoteAccountProvider> providers, bool supportsPairing})>();
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(serverUrl: 'https://dsh.r2049.cn', signedIn: false),
      ),
      onProviders: (serverUrl) {
        if (serverUrl == 'https://dsh.r2049.cn') return slowDefault.future;
        return Future.value((
          providers: const [RemoteAccountProvider(id: 'gitlab', displayName: 'GitLab', supportsQrLogin: true)],
          supportsPairing: false,
        ));
      },
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    // Expand starts slow request for default server.
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-expand')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-expand')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('providers:https://dsh.r2049.cn'));

    // Apply custom server while default providers request is still pending.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-server-input')), 'https://custom.example.com');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-server-apply')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-apply')));
    await _settle(tester);
    expect(fake.remoteCalls, contains('providers:https://custom.example.com'));
    expect(find.byKey(const ValueKey('devices-remote-oauth-gitlab')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-pair-start')), findsNothing);

    // Stale default response arrives later and must be ignored.
    slowDefault.complete((
      providers: const [RemoteAccountProvider(id: 'github', displayName: 'GitHub', supportsQrLogin: true)],
      supportsPairing: true,
    ));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-oauth-gitlab')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-oauth-github')), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-pair-start')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing server URL clears pending 2FA challenge via Apply and external account update', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(serverUrl: 'https://self-a.example.com', signedIn: false),
      ),
      providersResult: (providers: const [], supportsPairing: false),
      onPasswordLogin: (email, password, {serverUrl}) async => const RemotePasswordNeeds2fa(
        'tok-2fa-server-a',
        '请输入 Server A 验证码',
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-expand')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-expand')));
    await _settle(tester);

    // Trigger 2FA challenge on Server A and type partial code.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-email-input')), 'alice@example.com');
    await tester.enterText(find.byKey(const ValueKey('devices-remote-password-input')), 'secret-pw');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-password-submit')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-password-submit')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-2fa-input')), findsOneWidget);
    expect(find.text('请输入 Server A 验证码'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('devices-remote-2fa-input')), '123');
    await _settle(tester);

    // 1. Applying a new server clears the pending 2FA challenge & input.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-server-input')), 'https://self-b.example.com');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-server-apply')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-apply')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-2fa-input')), findsNothing);
    expect(find.text('请输入 Server A 验证码'), findsNothing);

    // 2. External account.serverUrl update (didUpdateWidget) also clears pending 2FA challenge.
    await tester.enterText(find.byKey(const ValueKey('devices-remote-password-input')), 'secret-pw');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-password-submit')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-password-submit')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-2fa-input')), findsOneWidget);

    fake.setRemoteAccount(const RemoteAccountState(serverUrl: 'https://self-c.example.com', signedIn: false));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-2fa-input')), findsNothing);
    expect(find.textContaining('当前二维码仅限局域网'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-in saved server list switches servers without logging out', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(
          serverUrl: 'https://dsh.r2049.cn',
          activeServerUrl: 'https://dsh.r2049.cn',
          signedIn: true,
          account: 'chimney',
          status: RemoteAccountStatus.connected,
          servers: [
            RemoteAccountServer(
              serverUrl: 'https://dsh.r2049.cn',
              signedIn: true,
              account: 'chimney',
              active: true,
            ),
            RemoteAccountServer(
              serverUrl: 'https://other.example.com',
              signedIn: true,
              account: 'bob',
              active: false,
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    expect(find.text('已保存服务端'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://dsh.r2049.cn')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-default')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://dsh.r2049.cn')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://other.example.com')), findsNothing);
    expect(find.text('已登录'), findsNWidgets(2));
    expect(find.text('当前'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-add-server')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')),
    );
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('set-server:https://other.example.com'));
    expect(fake.remoteCalls, isNot(contains('logout')));
    expect(tester.widget<Text>(find.byKey(const ValueKey('devices-remote-account-name'))).data, 'bob');
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://other.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://dsh.r2049.cn')), findsNothing);
    expect(find.text('当前'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-in add-server panel signs in to another server while keeping the old one', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(
          serverUrl: 'https://dsh.r2049.cn',
          activeServerUrl: 'https://dsh.r2049.cn',
          signedIn: true,
          account: 'chimney',
          status: RemoteAccountStatus.connected,
          servers: [
            RemoteAccountServer(
              serverUrl: 'https://dsh.r2049.cn',
              signedIn: true,
              account: 'chimney',
              active: true,
            ),
          ],
        ),
      ),
      providersResult: (providers: const [], supportsPairing: false),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-server-input')), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-add-server')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-add-server')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('devices-remote-server-input')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('devices-remote-server-input')), 'https://self.example.com');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-server-apply')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-apply')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('set-server:https://self.example.com'));
    expect(fake.remoteCalls, contains('providers:https://self.example.com'));
    expect(fake.remoteCalls, isNot(contains('logout')));
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://self.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://self.example.com')), findsOneWidget);
    expect(find.text('未登录'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-password-submit')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('devices-remote-email-input')), 'carol@example.com');
    await tester.enterText(find.byKey(const ValueKey('devices-remote-password-input')), 'pw-self');
    await tester.ensureVisible(find.byKey(const ValueKey('devices-remote-password-submit')));
    await tester.tap(find.byKey(const ValueKey('devices-remote-password-submit')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('login-password:carol@example.com:https://self.example.com'));
    expect(tester.widget<Text>(find.byKey(const ValueKey('devices-remote-account-name'))).data, 'carol@example.com');
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://self.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://dsh.r2049.cn')), findsOneWidget);
    // The default server stays on the list even after switching away and cannot be removed.
    expect(find.byKey(const ValueKey('devices-remote-server-remove-https://dsh.r2049.cn')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved server removal asks first and calls remove-server', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(
          serverUrl: 'https://dsh.r2049.cn',
          activeServerUrl: 'https://dsh.r2049.cn',
          signedIn: true,
          account: 'chimney',
          status: RemoteAccountStatus.connected,
          servers: [
            RemoteAccountServer(
              serverUrl: 'https://dsh.r2049.cn',
              signedIn: true,
              account: 'chimney',
              active: true,
            ),
            RemoteAccountServer(
              serverUrl: 'https://other.example.com',
              signedIn: true,
              account: 'bob',
              active: false,
            ),
            RemoteAccountServer(serverUrl: 'https://self.example.com', active: false),
          ],
        ),
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    // The active and default servers cannot be removed from the list.
    expect(find.byKey(const ValueKey('devices-remote-server-remove-https://dsh.r2049.cn')), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-server-remove-https://other.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-remove-https://self.example.com')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('devices-remote-server-remove-https://other.example.com')),
    );
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-remove-https://other.example.com')));
    await _settle(tester);
    expect(find.text('移除服务端「https://other.example.com」？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '移除'));
    await _settle(tester);

    expect(fake.remoteCalls, contains('remove-server:https://other.example.com'));
    expect(fake.remoteCalls, isNot(contains('logout')));
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://dsh.r2049.cn')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://self.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://dsh.r2049.cn')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed-out saved server list switches into a signed-in server', (tester) async {
    useDesktop(tester, const Size(1100, 920));
    mockClipboard(tester);
    final fake = _RemoteFakeComputer(
      ThisComputer(
        phase: ThisComputerPhase.ready,
        gateway: sampleGateway(pairing: samplePairing()),
        remoteAccount: const RemoteAccountState(
          serverUrl: 'https://dsh.r2049.cn',
          activeServerUrl: 'https://dsh.r2049.cn',
          signedIn: false,
          servers: [
            RemoteAccountServer(serverUrl: 'https://dsh.r2049.cn', active: true),
            RemoteAccountServer(
              serverUrl: 'https://other.example.com',
              signedIn: true,
              account: 'bob',
              active: false,
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(_harness(fake));
    await _settle(tester);

    expect(find.byKey(const ValueKey('devices-remote-expand')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://dsh.r2049.cn')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')), findsOneWidget);
    expect(find.text('未登录'), findsOneWidget);
    expect(find.text('已登录'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')),
    );
    await tester.tap(find.byKey(const ValueKey('devices-remote-server-item-https://other.example.com')));
    await _settle(tester);

    expect(fake.remoteCalls, contains('set-server:https://other.example.com'));
    expect(fake.remoteCalls, isNot(contains('logout')));
    expect(tester.widget<Text>(find.byKey(const ValueKey('devices-remote-account-name'))).data, 'bob');
    expect(find.byKey(const ValueKey('devices-remote-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://other.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-remote-server-current-https://dsh.r2049.cn')), findsNothing);
    expect(find.byKey(const ValueKey('devices-remote-add-server')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
