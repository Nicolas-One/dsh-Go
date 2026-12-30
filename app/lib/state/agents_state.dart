// Subagents and agent teams of the active host, the native implementation of
// the subagent and Agent Teams panels.
// See packages/dsh_client/lib/src/agents_api.dart for the wire side.
//
// The lineage is built from the session list the app already keeps
// (`session/list` lists subagent children with their parent and carries the
// `subagentCatalog`, `subagentTiming` and `subagent` projection hints), so the
// chat header can show it without extra requests. The team panel reads the
// Lead's `agentTeam` projection live (`session/projections` +
// `session/control`) and the messages members received.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'connection_state.dart';
import 'plugins_state.dart';
import 'session_control_stream.dart';
import 'sessions_state.dart';

/// Every session of the active host by id, subagent children included.
final hostSessionsProvider = Provider<Map<String, SessionSummary>>((ref) {
  if (ref.watch(activeConnectionProvider).value == null) return const {};
  ref.watch(sessionsProvider);
  final all = ref.read(sessionsProvider.notifier).allSessions;
  return {for (final s in all) s.sessionId: s};
});

/// What a subagent is doing, as the chip says it.
enum AgentRunState {
  running,
  completed,
  failed,
  interrupted,
  idle;

  String get label => switch (this) {
    running => appL10n.commonRunning,
    completed => appL10n.commonCompleted,
    failed => appL10n.stateAgentError,
    // A member row calls an abnormal end 异常; the forced-stop distinction is
    // carried by the aggregate (grey capsule) and the team panel.
    interrupted => appL10n.stateAbnormal,
    idle => appL10n.stateNotRunning,
  };
}

/// How a team (or a conversation's subagent lineage) stands as a whole.
enum AgentTeamStatus {
  /// Someone runs or has not finished yet; a running Lead counts too.
  working,

  /// Every member completed normally and the Lead is not running.
  completed,

  /// A member was forced to stop or ended abnormally (interrupted or failed).
  interrupted;

  String get label => switch (this) {
    working => appL10n.commonInProgress,
    completed => appL10n.botsTeamAllDone,
    interrupted => appL10n.botsMembersInterrupted,
  };
}

/// Folds [members] (the Lead excluded; its own run comes as [leadRunning]):
/// an interrupted or failed member turns the team interrupted first, then any
/// unfinished member (or a running Lead) means working; only every member
/// completed with a quiet Lead counts as completed. Null when there is no
/// member and the Lead is quiet: nothing to tell.
AgentTeamStatus? teamStatusOf(Iterable<AgentRunState> members, {bool leadRunning = false}) {
  final states = members.toList();
  if (states.isEmpty) return leadRunning ? AgentTeamStatus.working : null;
  if (states.any((s) => s == AgentRunState.interrupted || s == AgentRunState.failed)) {
    return AgentTeamStatus.interrupted;
  }
  if (leadRunning || states.any((s) => s != AgentRunState.completed)) return AgentTeamStatus.working;
  return AgentTeamStatus.completed;
}

String subagentModeLabel(SubagentMode mode) => switch (mode) {
  SubagentMode.oneShot => appL10n.stateAgentOneShot,
  SubagentMode.continuable => appL10n.stateAgentContinuable,
  SubagentMode.external => appL10n.stateAgentExternal,
  SubagentMode.unknown => appL10n.stateSubagent,
};

/// One child in a lineage tree.
class SubagentNode {
  const SubagentNode({
    required this.id,
    required this.parentId,
    required this.label,
    required this.mode,
    required this.state,
    this.name,
    this.title,
    this.model,
    this.timing,
    this.createdAt,
    this.children = const [],
  });

  final String id;
  final String parentId;

  /// The creation label (the task the parent gave it), else its title.
  final String label;
  final SubagentMode mode;
  final AgentRunState state;

  /// The stable sibling name (`island-impl`), distinct from the task title.
  final String? name;

  /// The child's own session title, when it differs from [label].
  final String? title;

  /// The model the child's next request uses (already in its session hints).
  final ModelSelection? model;
  final SubagentTiming? timing;
  final DateTime? createdAt;
  final List<SubagentNode> children;

  /// External tasks have no local conversation.
  bool get openable => mode != SubagentMode.external;
  bool get running => state == AgentRunState.running;

  SubagentAddress get address => SubagentAddress(parentSessionId: parentId, childSessionId: id, mode: mode);

  /// This node and every descendant, depth first.
  Iterable<SubagentNode> get flattened sync* {
    yield this;
    for (final child in children) {
      yield* child.flattened;
    }
  }
}

AgentRunState _stateOf(SessionSummary? summary) {
  if (summary == null) return AgentRunState.idle;
  if (summary.running) return AgentRunState.running;
  return switch (summary.projections.subagentTiming?.lastTurnCompleted) {
    true => AgentRunState.completed,
    // A subagent Session has no phase/error of its own: an abnormal end here
    // is an interrupted (forced stop) run, not a member-level failure.
    false => AgentRunState.interrupted,
    null => AgentRunState.idle,
  };
}

/// The direct children of [parentId] (and theirs, recursively): the parent's
/// catalog first, in creation order, then listed children the catalog does
/// not name yet.
List<SubagentNode> buildLineage(
  String parentId,
  Map<String, SessionSummary> sessions, {
  int depth = 0,
  Set<String>? seen,
}) {
  if (depth > 8) return const [];
  // Build once per snapshot traversal; even a leaf used to scan every host
  // session again. Keep this local so deletion/reparenting needs no cache invalidation.
  final childrenByParent = <String, List<SessionSummary>>{};
  for (final session in sessions.values) {
    final parent = session.parentSessionId;
    if (session.isSubagent && parent != null) {
      (childrenByParent[parent] ??= []).add(session);
    }
  }
  return _buildLineage(parentId, sessions, childrenByParent, depth, seen ?? <String>{parentId});
}

List<SubagentNode> _buildLineage(
  String parentId,
  Map<String, SessionSummary> sessions,
  Map<String, List<SessionSummary>> childrenByParent,
  int depth,
  Set<String> visited,
) {
  if (depth > 8) return const [];
  final parent = sessions[parentId];
  final entries = <SubagentCatalogEntry>[...?parent?.projections.subagentCatalog];
  final named = {for (final e in entries) e.id};
  final extra = [
    for (final s in childrenByParent[parentId] ?? const <SessionSummary>[])
      if (!named.contains(s.sessionId)) s,
  ]..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
  for (final s in extra) {
    final identity = s.projections.subagentIdentity;
    entries.add(
      SubagentCatalogEntry(id: s.sessionId, mode: identity?.mode ?? SubagentMode.unknown, label: identity?.label),
    );
  }
  final nodes = <SubagentNode>[];
  for (final entry in entries) {
    if (!visited.add(entry.id)) continue;
    final summary = sessions[entry.id];
    final identity = summary?.projections.subagentIdentity;
    final title = summary?.title?.trim();
    final label = entry.label ?? identity?.label ?? title;
    final name = entry.name?.trim();
    final mode = entry.mode == SubagentMode.unknown && identity != null ? identity.mode : entry.mode;
    nodes.add(
      SubagentNode(
        id: entry.id,
        parentId: parentId,
        label: label == null || label.isEmpty ? appL10n.stateSubagent : label,
        mode: mode,
        state: mode == SubagentMode.external ? AgentRunState.idle : _stateOf(summary),
        name: name == null || name.isEmpty ? null : name,
        title: title == null || title.isEmpty || title == label ? null : title,
        model: summary?.projections.nextModel,
        timing: summary?.projections.subagentTiming,
        createdAt: entry.createdAt,
        children: _buildLineage(entry.id, sessions, childrenByParent, depth + 1, visited),
      ),
    );
  }
  return nodes;
}

/// The lineage under one conversation.
final subagentLineageProvider = Provider.autoDispose.family<List<SubagentNode>, String>((ref, parentId) {
  final sessions = ref.watch(hostSessionsProvider);
  return buildLineage(parentId, sessions);
});

/// A child conversation's place under its parent.
class SubagentParent {
  const SubagentParent({required this.address, required this.label, required this.parentTitle});

  final SubagentAddress address;

  /// The child's creation label (header title).
  final String label;
  final String parentTitle;
}

/// The parent of a subagent conversation opened in this run. The session
/// list can omit subagent rows (DSH 0.3), so the header's back key and title
/// also fall back to the parent recorded when the child was opened.
class SelectedSubagentParent extends Notifier<SubagentParent?> {
  @override
  SubagentParent? build() => null;

  void remember(SubagentParent parent) => state = parent;
}

final selectedSubagentParentProvider = NotifierProvider<SelectedSubagentParent, SubagentParent?>(
  SelectedSubagentParent.new,
);

/// Where [sessionId] sits when it is a subagent child; null for a root
/// conversation (or one the session list doesn't know yet).
final subagentParentProvider = Provider.autoDispose.family<SubagentParent?, String>((ref, sessionId) {
  final sessions = ref.watch(hostSessionsProvider);
  final routed = ref.watch(selectedSubagentParentProvider);
  final self = sessions[sessionId];
  final parentId = self?.parentSessionId;
  if (self != null && self.isSubagent && parentId != null) {
    final parent = sessions[parentId];
    SubagentCatalogEntry? entry;
    for (final e in parent?.projections.subagentCatalog ?? const []) {
      if (e.id == sessionId) entry = e;
    }
    final identity = self.projections.subagentIdentity;
    final label = entry?.label ?? identity?.label ?? self.title?.trim();
    final parentTitle = parent?.title?.trim();
    return SubagentParent(
      address: SubagentAddress(
        parentSessionId: parentId,
        childSessionId: sessionId,
        mode: entry?.mode ?? identity?.mode ?? SubagentMode.unknown,
      ),
      label: label == null || label.isEmpty ? appL10n.stateSubagent : label,
      parentTitle: parentTitle == null || parentTitle.isEmpty ? appL10n.stateParentChat : parentTitle,
    );
  }
  if (routed != null && routed.address.childSessionId == sessionId) return routed;
  return null;
});

/// What the chat header shows for the current conversation.
class HeaderAgents {
  const HeaderAgents({this.parent, this.children = 0, this.running = 0, this.team, this.leadId, this.status});

  /// Set in a subagent conversation: the breadcrumb back.
  final SubagentParent? parent;

  /// Agents shown by the capsule and how many of them run (excluding the Lead).
  final int children;
  final int running;

  /// The Lead's team when the Agent Teams bundle is on.
  final TeamSnapshot? team;
  final String? leadId;

  /// The aggregate of the team (or the lineage's children) behind the capsule.
  final AgentTeamStatus? status;

  bool get isChild => parent != null;
  bool get hasTeam => team != null && leadId != null;
  bool get isEmpty => !isChild && children == 0 && !hasTeam;

  @override
  bool operator ==(Object other) =>
      other is HeaderAgents &&
      other.parent?.address == parent?.address &&
      other.parent?.label == parent?.label &&
      other.parent?.parentTitle == parent?.parentTitle &&
      other.children == children &&
      other.running == running &&
      other.leadId == leadId &&
      other.status == status &&
      (other.team == null) == (team == null);

  @override
  int get hashCode =>
      Object.hash(parent?.address, parent?.label, parent?.parentTitle, children, running, leadId, team == null, status);
}

final headerAgentsProvider = Provider.autoDispose.family<HeaderAgents, String>((ref, sessionId) {
  final sessions = ref.watch(hostSessionsProvider);
  if (sessions.isEmpty) return const HeaderAgents();
  final parent = ref.watch(subagentParentProvider(sessionId));
  // Teammates are the Lead's direct children: a teammate's panel is the
  // Lead's.
  final leadId = parent?.address.parentSessionId ?? sessionId;
  // DSH 0.3 carries the projection on every root; switched off it is no team.
  final hint = sessions[leadId]?.projections.agentTeam;
  if (hint != null && hint.enabled != false) {
    // Counting teammates needs neither a live team subscription nor the whole lineage.
    final team = _withRoster(ref, leadId, hint);
    final mates = team.teammates;
    final status = teamStatusOf(
      [for (final m in teamMembers(team, sessions)) if (!m.member.lead) m.state],
    );
    return HeaderAgents(
      parent: parent,
      children: mates.length,
      running: mates.where((m) => sessions[m.id]?.running == true).length,
      team: team,
      leadId: leadId,
      status: status,
    );
  }
  final children = ref.watch(subagentLineageProvider(sessionId));
  return HeaderAgents(
    parent: parent,
    children: children.length,
    running: children.where((c) => c.running).length,
    status: teamStatusOf(
      children.expand((c) => c.flattened).map((c) => c.state),
    ),
  );
});

// -----------------------------------------------------------------------------
// Agent team

/// Switches team mode for one root conversation (DSH 0.3, where the team is
/// built in): its teammates keep running and its tasks stay when switched off.
/// False when this connection cannot switch it (an older Host, or a relay
/// that does not pass it on); throws what the Host refused with.
Future<bool> setTeamMode(DshClient client, String leadId, {required bool enabled}) async {
  final result = await client.setAgentTeamEnabled(leadId, enabled);
  if (result case RpcError(:final error)) throw error;
  return result != null;
}

/// The Agent Teams bundle of DSH 0.2 (Team service, tools and the official
/// panel). DSH 0.3 has no such bundle: every root carries the projection, with
/// [TeamSnapshot.enabled] saying whether the conversation uses it.
const agentTeamBundle = '@deepseek-ai/dsh-experimental-agent-team-profile';

/// The bundle row on the active host; null while unknown or not offered.
final agentTeamBundleProvider = Provider<AsyncValue<PluginBundle?>>((ref) {
  return ref
      .watch(installedPluginsProvider)
      .whenData((bundles) => bundles?.where((b) => b.name == agentTeamBundle).firstOrNull);
});

/// Live `agentTeam` of one Lead: the list hint at once, then
/// `session/projections`, then `session/control` frames. Null data means the
/// Team projection is absent (bundle off).
class TeamController extends Notifier<AsyncValue<TeamSnapshot?>> {
  TeamController(this.leadId);

  final String leadId;

  /// Seq of the team shown (-1: none yet): an older seed or frame never
  /// replaces a newer one.
  int _seq = -1;

  int _seedTicket = 0;
  bool _hasControlCut = false;
  bool? _lastBundleEnabled;

  @override
  AsyncValue<TeamSnapshot?> build() {
    _seq = -1;
    _hasControlCut = false;
    final conn = ref.watch(activeConnectionProvider).value;
    // Re-read after the bundle switches (late enabling registers the
    // projection on the open Lead).
    final bundleEnabled = ref.watch(agentTeamBundleProvider.select((b) => b.value?.enabled ?? false));
    final bundleChanged = _lastBundleEnabled != null && _lastBundleEnabled != bundleEnabled;
    _lastBundleEnabled = bundleEnabled;
    if (conn == null) return const AsyncData(null);
    final hint = ref.read(hostSessionsProvider)[leadId]?.projections.agentTeam;
    final hub = ref.watch(sessionControlHubProvider(conn.client));
    final cancel = hub.subscribe(leadId, (update) => _onControl(update, hub));
    ref.onDispose(cancel);
    if (bundleChanged || !hub.hasResidentProjection(leadId, 'agentTeam')) {
      unawaited(_seed(hub, retainOnError: hint != null, fresh: bundleChanged));
    }
    return hint == null ? const AsyncLoading() : AsyncData(hint);
  }

  Future<void> _seed(SessionControlHub hub, {required bool retainOnError, bool fresh = false}) async {
    // Notifier.ref changes when dependencies rebuild; this read belongs to this build.
    final r = ref;
    final client = hub.client;
    final ticket = ++_seedTicket;
    final readyGeneration = client.mux.lastReadyGenerationNumber;
    try {
      final projections = await hub.projections(leadId, fresh: fresh);
      if (!r.mounted || ticket != _seedTicket || client.mux.lastReadyGenerationNumber != readyGeneration) {
        return;
      }
      if (_seq >= 0 && (projections == null || projections.asOfSeq <= _seq)) return;
      if (projections != null) _seq = projections.asOfSeq;
      state = AsyncData(projections?.agentTeam);
    } catch (error, stack) {
      if (!r.mounted || ticket != _seedTicket || client.mux.lastReadyGenerationNumber != readyGeneration) {
        return;
      }
      if (!retainOnError && _seq < 0) state = AsyncError(error, stack);
    }
  }

  void _onControl(SessionControlUpdate update, SessionControlHub hub) {
    if (!ref.mounted) return;
    switch (update) {
      case SessionControlBaseline(:final projections):
        if (_hasControlCut) ++_seedTicket;
        _hasControlCut = true;
        final mine = projections[leadId];
        if (mine != null && mine.has('agentTeam')) {
          _seq = mine.asOfSeq;
          state = AsyncData(mine.agentTeam);
        } else if (mine == null) {
          // Cold sessions are absent from the resident baseline. Their
          // current query can replace the cache, but a failed query cannot.
          _seq = -1;
          if (!hub.hasResidentProjection(leadId, 'agentTeam')) {
            unawaited(_seed(hub, retainOnError: state.hasValue));
          }
        }
      case SessionControlProjection(:final sessionId, :final key, :final value, :final seq)
          when sessionId == leadId && key == 'agentTeam':
        if (seq <= _seq) return;
        _seq = seq;
        state = AsyncData(TeamSnapshot.fromJson(value));
      default:
        break;
    }
  }

  /// Re-reads the projection (pull to refresh, after enabling the bundle).
  Future<void> refresh() async {
    final client = ref.read(activeConnectionProvider).value?.client;
    if (client != null) {
      await _seed(ref.read(sessionControlHubProvider(client)), retainOnError: state.hasValue, fresh: true);
    }
  }
}

final teamProvider = NotifierProvider.autoDispose.family<TeamController, AsyncValue<TeamSnapshot?>, String>(
  TeamController.new,
);

// Keep live board updates separate from the session list. A catalog change must
// not restart the control stream, and an older explicit roster owns its phases.
TeamSnapshot _withRoster(Ref ref, String leadId, TeamSnapshot board) {
  if (board.enabled != true || board.members.isNotEmpty) return board;
  final members = ref.watch(_catalogMembersProvider(leadId));
  return TeamSnapshot(enabled: board.enabled, members: members, tasks: board.tasks, failure: board.failure);
}

final _catalogMembersProvider = Provider.autoDispose.family<List<TeamMember>, String>((ref, leadId) {
  final lead = ref.watch(hostSessionsProvider.select((sessions) => sessions[leadId]?.projections));
  final seen = {leadId};
  return [
    TeamMember(id: leadId, name: 'lead', lead: true, phase: 'active'),
    for (final entry in lead?.subagentCatalog ?? const <SubagentCatalogEntry>[])
      if (entry.mode == SubagentMode.continuable && seen.add(entry.id))
        TeamMember(id: entry.id, name: entry.name ?? entry.label ?? entry.id, lead: false, phase: 'active'),
  ];
});

final teamPanelProvider = Provider.autoDispose.family<AsyncValue<TeamSnapshot?>, String>((ref, leadId) {
  final board = ref.watch(teamProvider(leadId));
  return board.whenData((team) => team == null ? null : _withRoster(ref, leadId, team));
});

/// A roster row with its live activity.
class TeamMemberView {
  const TeamMemberView({
    required this.member,
    required this.running,
    this.model,
    this.mode = SubagentMode.continuable,
    this.timing,
  });

  final TeamMember member;
  final bool running;

  /// Model the member's next request uses (from its session hints).
  final ModelSelection? model;
  final SubagentMode mode;

  /// The member's latest closed turn (from its session's `subagentTiming`).
  final SubagentTiming? timing;

  /// A member-level failure: its phase says so, or the roster carries an error.
  bool get failed => member.phase == 'failed' || member.error != null;

  /// Activity first, then a member-level failure, then how the latest closed
  /// turn ended: `interrupted` (异常) only after an abnormal/forced end; a
  /// quiet member with no failure counts as completed (never 未运行).
  AgentRunState get state {
    if (running) return AgentRunState.running;
    if (failed) return AgentRunState.failed;
    if (member.phase == 'provisioning') return AgentRunState.running;
    return switch (timing?.lastTurnCompleted) {
      false => AgentRunState.interrupted,
      _ => AgentRunState.completed,
    };
  }

  String get stateLabel {
    if (running) return appL10n.commonRunning;
    if (failed) return appL10n.stateAbnormal;
    if (member.phase == 'provisioning') return appL10n.statePreparing;
    return switch (timing?.lastTurnCompleted) {
      false => appL10n.stateAbnormal,
      _ => appL10n.commonCompleted,
    };
  }
}

/// [team]'s roster with each member's activity from the session list.
List<TeamMemberView> teamMembers(TeamSnapshot team, Map<String, SessionSummary> sessions) => [
  for (final m in team.members)
    TeamMemberView(
      member: m,
      running: sessions[m.id]?.running ?? false,
      model: sessions[m.id]?.projections.nextModel,
      mode: sessions[m.id]?.projections.subagentIdentity?.mode ?? SubagentMode.continuable,
      timing: sessions[m.id]?.projections.subagentTiming,
    ),
];

/// One-shot read of a member's recent log (a follow snapshot, then closed).
Future<List<SessionLogEvent>> _recentEvents(DshClient client, String sessionId) async {
  final done = Completer<List<SessionLogEvent>>();
  final sub = client
      .watch(
        sessionId,
        options: const WatchOptions(
          assistantStream: false,
          turnWindow: null,
          maxMessages: 200,
          includeHostEvents: false,
          includeConnectionEvents: false,
        ),
      )
      .listen(
        (event) {
          if (event is SessionSnapshotEvent && !done.isCompleted) {
            done.complete(event.events);
          }
        },
        onError: (Object error) {
          if (!done.isCompleted) done.completeError(error);
        },
        onDone: () {
          if (!done.isCompleted) done.completeError(StateError('Team log closed before its snapshot'));
        },
      );
  try {
    return await done.future.timeout(const Duration(seconds: 20));
  } finally {
    unawaited(sub.cancel());
  }
}

/// Recent messages plus the members whose logs could not be read. A successful
/// empty snapshot is different from a failed or prematurely closed follow.
class TeamMessagesSnapshot {
  const TeamMessagesSnapshot({this.messages = const [], this.unreadableMembers = const <String>{}});

  final List<TeamMessage> messages;
  final Set<String> unreadableMembers;
}

/// The team's messages, newest first: what every member received in its
/// inbox (every message has exactly one recipient, so the union is the whole
/// conversation between members). Re-read when activity changes.
final teamMessagesProvider = FutureProvider.autoDispose.family<TeamMessagesSnapshot, String>((ref, leadId) async {
  final conn = ref.watch(activeConnectionProvider).value;
  // Task edits alone should not reopen every inbox.
  final members = ref.watch(teamPanelProvider(leadId).select((panel) => panel.value?.members));
  if (conn == null || members == null) return const TeamMessagesSnapshot();
  // A new turn anywhere in the team may have carried a message.
  ref.watch(
    hostSessionsProvider.select(
      (s) => [for (final m in members) '${m.id}:${s[m.id]?.running}:${s[m.id]?.updatedAt}'].join('|'),
    ),
  );
  final client = conn.client;
  final out = <TeamMessage>[];
  final unreadable = <String>{};
  await Future.wait([
    for (final m in members)
      () async {
        if (!m.lead) {
          client.routeSubagent(SubagentAddress(parentSessionId: leadId, childSessionId: m.id));
        }
        try {
          for (final e in await _recentEvents(client, m.id)) {
            final message = TeamMessage.fromEvent(m.id, e);
            if (message != null) out.add(message);
          }
        } catch (_) {
          // Preserve the readable members, without presenting a partial result
          // (or all failed reads) as a complete, successfully empty inbox.
          unreadable.add(m.id);
        }
      }(),
  ]);
  out.sort((a, b) => b.time.compareTo(a.time));
  return TeamMessagesSnapshot(messages: List.unmodifiable(out), unreadableMembers: Set.unmodifiable(unreadable));
});

// -----------------------------------------------------------------------------
// Navigation

/// Opens [address]'s child conversation in the chat: routes it through its
/// parent, then makes it current.
void selectSubagent(WidgetRef ref, SubagentAddress address) {
  ref.read(activeConnectionProvider).value?.client.routeSubagent(address);
  final parent = _parentForAddress(ref, address);
  if (parent != null) ref.read(selectedSubagentParentProvider.notifier).remember(parent);
  ref.read(currentSessionProvider.notifier).select(address.childSessionId);
}

/// The parent facts for a child opened through [address], from the parent's
/// catalog and title (the session list may not carry the child row itself).
SubagentParent? _parentForAddress(WidgetRef ref, SubagentAddress address) {
  final sessions = ref.read(hostSessionsProvider);
  final parent = sessions[address.parentSessionId];
  final child = sessions[address.childSessionId];
  SubagentCatalogEntry? entry;
  for (final e in parent?.projections.subagentCatalog ?? const []) {
    if (e.id == address.childSessionId) entry = e;
  }
  if (parent == null && child == null && entry == null) return null;
  final identity = child?.projections.subagentIdentity;
  final label = entry?.label ?? identity?.label ?? child?.title?.trim();
  final parentTitle = parent?.title?.trim();
  return SubagentParent(
    address: SubagentAddress(
      parentSessionId: address.parentSessionId,
      childSessionId: address.childSessionId,
      mode: entry?.mode ?? address.mode,
    ),
    label: label == null || label.isEmpty ? appL10n.stateSubagent : label,
    parentTitle: parentTitle == null || parentTitle.isEmpty ? appL10n.stateParentChat : parentTitle,
  );
}

/// Finds the parent whose subagent catalog names [childId], for lists that
/// omit subagent rows: used once on a navigation, not while building.
SubagentParent? _findParentByCatalog(Map<String, SessionSummary> sessions, String childId) {
  for (final parent in sessions.values) {
    for (final e in parent.projections.subagentCatalog ?? const []) {
      if (e.id != childId) continue;
      final title = parent.title?.trim();
      return SubagentParent(
        address: SubagentAddress(parentSessionId: parent.sessionId, childSessionId: childId, mode: e.mode),
        label: e.label == null || e.label!.isEmpty ? appL10n.stateSubagent : e.label!,
        parentTitle: title == null || title.isEmpty ? appL10n.stateParentChat : title,
      );
    }
  }
  return null;
}

/// Opens [sessionId] (a root conversation, or a child the session list
/// knows) in the chat.
void selectConversation(WidgetRef ref, String sessionId) {
  final parent = ref.read(subagentParentProvider(sessionId)) ??
      _findParentByCatalog(ref.read(hostSessionsProvider), sessionId);
  if (parent != null) {
    selectSubagent(ref, parent.address);
  } else {
    ref.read(currentSessionProvider.notifier).select(sessionId);
  }
}
