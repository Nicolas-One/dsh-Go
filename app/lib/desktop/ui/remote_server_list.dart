// Saved DSH Remote servers on the desktop card: one row per profile so the person
// can switch servers without signing out of the other one.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hosts_state.dart' show defaultRelayServer;
import '../../ui/common/status_dot.dart';
import '../../ui/theme/app_icons.dart';
import '../../ui/theme/theme.dart';
import 'desktop_bits.dart';

/// The saved servers of [account], with the active one filled in when an older host omits the list.
List<RemoteAccountServer> savedRemoteServers(RemoteAccountState account) {
  final activeUrl = account.activeServerUrl.isNotEmpty ? account.activeServerUrl : account.serverUrl;
  final servers = [...account.servers];
  if (activeUrl.isNotEmpty && !servers.any((server) => server.serverUrl == activeUrl)) {
    servers.add(
      RemoteAccountServer(
        serverUrl: activeUrl,
        signedIn: account.signedIn,
        account: account.account,
        provider: account.provider,
        hostOnly: account.hostOnly,
        active: true,
      ),
    );
  }
  return servers;
}

/// Every saved remote server, its sign-in state and which one is active; tapping another row switches to it.
class RemoteServerList extends StatelessWidget {
  const RemoteServerList({
    super.key,
    required this.account,
    required this.busy,
    required this.onSelect,
    this.onRemove,
  });

  final RemoteAccountState account;
  final bool busy;
  final ValueChanged<RemoteAccountServer> onSelect;
  final ValueChanged<RemoteAccountServer>? onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    final servers = savedRemoteServers(account);
    if (servers.isEmpty) return const SizedBox.shrink();
    final activeUrl = account.activeServerUrl.isNotEmpty ? account.activeServerUrl : account.serverUrl;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.desktopRemoteSavedServers,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        for (final server in servers)
          _RemoteServerRow(
            server: server,
            active: server.active || server.serverUrl == activeUrl,
            busy: busy,
            onSelect: () => onSelect(server),
            onRemove: onRemove == null
                ? null
                : server.serverUrl == activeUrl || server.serverUrl == defaultRelayServer
                ? null
                : () => onRemove!(server),
          ),
      ],
    );
  }
}

class _RemoteServerRow extends StatelessWidget {
  const _RemoteServerRow({
    required this.server,
    required this.active,
    required this.busy,
    required this.onSelect,
    this.onRemove,
  });

  final RemoteAccountServer server;
  final bool active;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final signedInColor = server.signedIn ? colors.success : colors.textTertiary;
    return DesktopHover(
      key: ValueKey('devices-remote-server-item-${server.serverUrl}'),
      onTap: active || busy ? null : onSelect,
      selected: active,
      semanticLabel: server.serverUrl,
      borderRadius: AppShape.radiusMd,
      cursor: SystemMouseCursors.click,
      rest: active ? desktopWell(context) : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          children: [
            StatusDot(tone: server.signedIn ? StatusTone.ok : StatusTone.idle, size: 6),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          server.serverUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.mono(
                            size: 12.5,
                            color: theme.colorScheme.onSurface,
                            weight: active ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (server.serverUrl == defaultRelayServer) ...[
                        const SizedBox(width: 6),
                        _Badge(text: l10n.desktopRemoteDefaultBadge, key: const ValueKey('devices-remote-server-default')),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    server.signedIn ? l10n.desktopRemoteServerSignedIn : l10n.desktopRemoteServerSignedOut,
                    style: theme.textTheme.labelSmall?.copyWith(color: signedInColor, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (active)
              _Badge(
                key: ValueKey('devices-remote-server-current-${server.serverUrl}'),
                text: l10n.desktopRemoteServerCurrent,
                primary: true,
              )
            else if (onRemove != null) ...[
              const SizedBox(width: 4),
              DesktopKey(
                key: ValueKey('devices-remote-server-remove-${server.serverUrl}'),
                icon: AppIcons.remove,
                tooltip: l10n.desktopRemove,
                onPressed: busy ? null : onRemove,
                size: 24,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({super.key, required this.text, this.primary = false});

  final String text;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = DshColors.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: primary ? theme.colorScheme.primary.withValues(alpha: 0.12) : desktopWell(context),
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
        child: Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            color: primary ? theme.colorScheme.primary : colors.textTertiary,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
