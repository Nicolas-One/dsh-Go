import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/hosts_state.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'relay_login_sheet.dart';

/// Pick another DSH Remote server (or add one) without signing out of the
/// current server: every server keeps its own sign-in.
Future<void> showRelayServerSheet(BuildContext context) => showAppSheet<void>(
  context,
  dismissal: SheetDismissal.button,
  isScrollControlled: true,
  builder: (_) => const RelayServerSheet(),
);

class RelayServerSheet extends ConsumerStatefulWidget {
  const RelayServerSheet({super.key});

  @override
  ConsumerState<RelayServerSheet> createState() => _RelayServerSheetState();
}

class _RelayServerSheetState extends ConsumerState<RelayServerSheet> {
  bool _switching = false;
  String? _error;

  Future<void> _switchTo(String origin) async {
    if (_switching) return;
    final navigator = Navigator.of(context);
    setState(() {
      _switching = true;
      _error = null;
    });
    try {
      final server = ref.read(relayServerProvider.notifier);
      if (origin == defaultRelayServer) {
        await server.useDefault();
      } else {
        await server.useServer(origin);
      }
      if (mounted) navigator.pop();
    } on HostLinkError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = context.l10n.commonFailedTryAgain);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _add() async {
    final switched = await showSelfHostedLogin(context);
    // Choosing or signing in on another server already switched to it: close
    // the list like picking a row does. Closing the form keeps the list open.
    if (switched != null && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final saved = ref.watch(relayServersProvider);
    final current = ref.watch(relayServerProvider) ?? defaultRelayServer;
    final account = ref.watch(currentRelayAccountProvider).value;
    final servers = [
      defaultRelayServer,
      ...saved,
      if (current != defaultRelayServer && !saved.contains(current)) current,
    ];
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.remoteServerSwitch),
            Padding(
              padding: const EdgeInsets.fromLTRB(kSheetGutter, 0, kSheetGutter, 12),
              child: Text(
                l10n.remoteServerSwitchHelp,
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary),
              ),
            ),
            SheetGroup(
              children: [
                for (final origin in servers)
                  _ServerRow(
                    key: ValueKey('relay-server-$origin'),
                    origin: origin,
                    active: origin == current,
                    signedIn: origin == current ? (account?.signedIn ?? false) : null,
                    onTap: _switching || origin == current ? null : () => unawaited(_switchTo(origin)),
                  ),
              ],
            ),
            SheetGroup(
              children: [
                ListPageRow(
                  key: const ValueKey('relay-server-add'),
                  icon: AppIcons.add,
                  title: l10n.remoteServerAdd,
                  onTap: _switching ? null : () => unawaited(_add()),
                ),
              ],
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(kSheetGutter, 8, kSheetGutter, 0),
                child: Text(error, style: theme.textTheme.bodySmall?.copyWith(color: colors.danger)),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}

class _ServerRow extends ConsumerWidget {
  const _ServerRow({
    super.key,
    required this.origin,
    required this.active,
    required this.signedIn,
    required this.onTap,
  });

  final String origin;
  final bool active;

  /// The selected server's state; other saved servers are probed asynchronously.
  final bool? signedIn;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final official = origin == defaultRelayServer;
    final probe = signedIn == null ? ref.watch(relayServerSignedInProvider(origin)) : null;
    final String stateLabel;
    if (signedIn != null) {
      stateLabel = signedIn! ? l10n.remoteServerSignedIn : l10n.remoteServerSignedOut;
    } else if (probe!.isLoading) {
      stateLabel = l10n.remoteServerChecking;
    } else {
      stateLabel = probe.value == true ? l10n.remoteServerSignedIn : l10n.remoteServerSignedOut;
    }
    return ListPageRow(
      icon: AppIcons.remoteHosts,
      title: Uri.parse(origin).host,
      subtitle: official ? l10n.remoteServerOfficial : origin,
      meta: stateLabel,
      trailing: active ? Icon(AppIcons.selected, size: 20, color: Theme.of(context).colorScheme.primary) : null,
      onTap: onTap,
    );
  }
}
