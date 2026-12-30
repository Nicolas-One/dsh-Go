// The lineage, header facts and team roster derived from the host session
// list (support.dart mirrors DSH 0.2.1-rc.2's `session/list`).

import 'package:dsh_app/state/agents_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart' show fakeConnection;
import 'support.dart';

ProviderContainer _container(Map<String, SessionSummary> sessions) {
  final container = ProviderContainer(
    overrides: [
      activeConnectionProvider.overrideWithValue(AsyncData<HostConnection?>(fakeConnection)),
      hostSessionsProvider.overrideWithValue(sessions),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('lineage', () {
    test('catalog order, states, modes and the nested child', () {
      final nodes = buildLineage(parentId, sampleAgentSessions());
      expect(nodes.map((n) => n.label), ['审查改动', '补连点的测试', '查 CI 日志']);
      expect(nodes.map((n) => n.state), [AgentRunState.completed, AgentRunState.running, AgentRunState.interrupted]);
      expect(nodes[2].state.label, '异常');
      expect(nodes[2].mode, SubagentMode.oneShot);
      expect(nodes.first.title, 'Review the login fix');
      expect(nodes.first.timing!.total, const Duration(seconds: 83));
      expect(nodes.first.children.single.label, '对照官方文档');
      expect(nodes.first.children.single.parentId, reviewerId);
      expect(nodes.first.flattened.length, 2);
      expect(nodes[1].children, isEmpty);
      expect(nodes[1].address.toJson(), {
        'kind': 'subagent',
        'parentSessionId': parentId,
        'childSessionId': testsId,
        'mode': 'continuable',
      });
    });

    test('listed children the catalog does not name yet still show', () {
      final sessions = sampleAgentSessions();
      sessions['late'] = SessionSummary(
        sessionId: 'late',
        updatedAt: agentsNow,
        running: true,
        blank: false,
        agentAvailable: true,
        parentSessionId: parentId,
        origin: 'subagent',
        projections: const SessionProjections(1, {
          'subagent': {'mode': 'continuable', 'label': '刚派出去', 'seq': 0},
        }),
      );
      final nodes = buildLineage(parentId, sessions);
      expect(nodes.last.label, '刚派出去');
      expect(nodes.last.running, isTrue);
      // No catalog and no identity: a generic name, never an empty row.
      expect(
        buildLineage('nobody', {
          'x': SessionSummary(
            sessionId: 'x',
            updatedAt: agentsNow,
            running: false,
            blank: false,
            agentAvailable: false,
            parentSessionId: 'nobody',
            origin: 'subagent',
          ),
        }).single.label,
        '子代理',
      );
    });

    test('a cycle in the data never loops', () {
      final sessions = sampleAgentSessions();
      sessions[nestedId] = SessionSummary(
        sessionId: nestedId,
        updatedAt: agentsNow,
        running: false,
        blank: false,
        agentAvailable: false,
        parentSessionId: reviewerId,
        origin: 'subagent',
        projections: const SessionProjections(1, {
          'subagentCatalog': [
            {'id': parentId, 'mode': 'continuable', 'label': 'loop'},
          ],
        }),
      );
      final nodes = buildLineage(parentId, sessions);
      expect(nodes.first.children.single.children, isEmpty);
    });
  });

  group('header', () {
    test('a root conversation: children and how many run', () {
      final container = _container(sampleAgentSessions());
      final agents = container.read(headerAgentsProvider(parentId));
      expect(agents.isChild, isFalse);
      expect(agents.children, 3);
      expect(agents.running, 1);
      expect(agents.hasTeam, isFalse);
      expect(agents.isEmpty, isFalse);
      // One child was forced to stop: it dominates the aggregate.
      expect(agents.status, AgentTeamStatus.interrupted);
    });

    test('a child: breadcrumb to its parent, its own children', () {
      final container = _container(sampleAgentSessions());
      final agents = container.read(headerAgentsProvider(reviewerId));
      expect(agents.isChild, isTrue);
      expect(agents.parent!.label, '审查改动');
      expect(agents.parent!.parentTitle, '修复登录重复提交');
      expect(agents.parent!.address.mode, SubagentMode.continuable);
      expect(agents.children, 1);
    });

    test('a team: the Lead owns it, a teammate sees the same', () {
      final container = _container(sampleAgentSessions(withTeam: true));
      final lead = container.read(headerAgentsProvider(parentId));
      expect(lead.hasTeam, isTrue);
      expect(lead.leadId, parentId);
      expect(lead.team!.teammates, hasLength(2));
      expect(lead.team!.teammates.map((m) => m.name), ['reviewer', 'tester']);
      expect(lead.status, AgentTeamStatus.working);
      final mate = container.read(headerAgentsProvider(testsId));
      expect(mate.leadId, parentId);
    });

    test('a current team counts only direct continuable children from either header', () {
      final sessions = sampleAgentSessions();
      sessions[parentId] = sessions[parentId]!.copyWith(
        projections: const SessionProjections(12, {
          'agentTeam': {'enabled': true, 'tasks': sampleTasks},
          'subagentCatalog': [
            {'id': testsId, 'mode': 'continuable', 'name': ' tester ', 'label': '补测试'},
            {'id': reviewerId, 'mode': 'continuable', 'label': '审查'},
            {'id': reviewerId, 'mode': 'continuable', 'name': 'duplicate'},
            {'id': parentId, 'mode': 'continuable'},
            {'id': brokenId, 'mode': 'one-shot'},
            {'id': 'other', 'mode': 'external', 'name': 'external'},
          ],
        }),
      );
      final container = _container(sessions);
      for (final id in [parentId, reviewerId]) {
        final header = container.read(headerAgentsProvider(id));
        expect(header.leadId, parentId);
        expect(header.children, 2);
        expect(header.running, 1);
        expect(header.status, AgentTeamStatus.working);
        final board = header.team!;
        expect(board.members.map((m) => m.name), ['lead', 'tester', '审查']);
        expect(board.teammates.map((m) => m.id), [testsId, reviewerId]);
        expect(board.tasks, hasLength(4));
      }
    });

    test('a disabled team keeps the ordinary subagent list', () {
      final sessions = sampleAgentSessions();
      final lead = sessions[parentId]!;
      sessions[parentId] = lead.copyWith(projections: lead.projections.withValue('agentTeam', {'enabled': false}, 12));
      final header = _container(sessions).read(headerAgentsProvider(parentId));
      expect(header.hasTeam, isFalse);
      expect(header.children, 3);
    });

    test('nothing to show for an unknown or lonely conversation', () {
      final container = _container(sampleAgentSessions());
      expect(container.read(headerAgentsProvider('other')).isEmpty, isTrue);
      expect(_container(const {}).read(headerAgentsProvider(parentId)).isEmpty, isTrue);
    });

    test('aggregate: all completed green, an unfinished member yellow, a forced stop red', () {
      Map<String, SessionSummary> variant({
        required bool testerRunning,
        required bool? testerCompleted,
        required bool? brokenCompleted,
      }) {
        final sessions = sampleAgentSessions();
        sessions[testsId] = sessions[testsId]!.copyWith(
          running: testerRunning,
          projections: sessions[testsId]!.projections.withValue('subagentTiming', {
            'settledMs': 0,
            'lastTurnCompleted': ?testerCompleted,
          }, 11),
        );
        if (brokenCompleted != null) {
          sessions[brokenId] = sessions[brokenId]!.copyWith(
            projections: sessions[brokenId]!.projections.withValue('subagentTiming', {
              'settledMs': 12000,
              'lastTurnCompleted': brokenCompleted,
            }, 11),
          );
        }
        return sessions;
      }

      // Every child finished normally and the Lead is quiet.
      final done = _container(variant(testerRunning: false, testerCompleted: true, brokenCompleted: true));
      expect(done.read(headerAgentsProvider(parentId)).status, AgentTeamStatus.completed);
      // One child still running.
      final running = _container(variant(testerRunning: true, testerCompleted: null, brokenCompleted: true));
      expect(running.read(headerAgentsProvider(parentId)).status, AgentTeamStatus.working);
      // In the ordinary lineage a child with no closed turn is still unfinished.
      final fresh = _container(variant(testerRunning: false, testerCompleted: null, brokenCompleted: true));
      expect(fresh.read(headerAgentsProvider(parentId)).status, AgentTeamStatus.working);
      // A forced stop dominates even while another child runs.
      final cut = _container(variant(testerRunning: true, testerCompleted: null, brokenCompleted: false));
      expect(cut.read(headerAgentsProvider(parentId)).status, AgentTeamStatus.interrupted);
      // The header capsule only aggregates members: a Lead still running does
      // not change it (the roster page shows the Lead's own state).
      final leadRunning = variant(testerRunning: false, testerCompleted: true, brokenCompleted: true);
      leadRunning[parentId] = leadRunning[parentId]!.copyWith(running: true);
      expect(_container(leadRunning).read(headerAgentsProvider(parentId)).status, AgentTeamStatus.completed);
    });

    test('a roster header ignores the Lead while every member finished', () {
      final sessions = sampleAgentSessions(withTeam: true);
      sessions[testsId] = sessions[testsId]!.copyWith(
        running: false,
        projections: sessions[testsId]!.projections.withValue('subagentTiming', {
          'settledMs': 12000,
          'lastTurnCompleted': true,
        }, 11),
      );
      final lead = sessions[parentId]!;
      final quiet = lead.copyWith(
        running: false,
        projections: lead.projections.withValue('agentTeam', {
          'enabled': true,
          'members': [
            for (final m in lead.projections.agentTeam!.members)
              {'id': m.id, 'name': m.name, 'role': m.lead ? 'lead' : 'teammate', 'phase': m.phase},
          ],
          'tasks': [],
        }, 12),
      );
      expect(_container({...sessions, parentId: quiet}).read(headerAgentsProvider(parentId)).status, AgentTeamStatus.completed);
      expect(_container({...sessions, parentId: lead.copyWith(running: true)}).read(headerAgentsProvider(parentId)).status, AgentTeamStatus.completed);
    });
  });

  group('navigation', () {
    test('a child missing from the session list uses the remembered parent', () {
      final sessions = sampleAgentSessions();
      sessions.remove(testsId);
      final container = _container(sessions);
      expect(container.read(subagentParentProvider(testsId)), isNull);
      container.read(selectedSubagentParentProvider.notifier).remember(
        const SubagentParent(
          address: SubagentAddress(parentSessionId: parentId, childSessionId: testsId, mode: SubagentMode.continuable),
          label: '补连点的测试',
          parentTitle: '修复登录重复提交',
        ),
      );
      final parent = container.read(subagentParentProvider(testsId));
      expect(parent?.label, '补连点的测试');
      expect(parent?.parentTitle, '修复登录重复提交');
    });
  });

  group('aggregate', () {
    test('only every member completed with a quiet Lead is completed', () {
      expect(teamStatusOf(const []), isNull);
      expect(teamStatusOf(const [], leadRunning: true), AgentTeamStatus.working);
      expect(teamStatusOf(const [AgentRunState.completed, AgentRunState.completed]), AgentTeamStatus.completed);
      expect(teamStatusOf(const [AgentRunState.completed], leadRunning: true), AgentTeamStatus.working);
      expect(teamStatusOf(const [AgentRunState.completed, AgentRunState.idle]), AgentTeamStatus.working);
      expect(teamStatusOf(const [AgentRunState.completed, AgentRunState.running]), AgentTeamStatus.working);
      expect(teamStatusOf(const [AgentRunState.interrupted, AgentRunState.running]), AgentTeamStatus.interrupted);
      expect(teamStatusOf(const [AgentRunState.failed, AgentRunState.completed]), AgentTeamStatus.interrupted);
      expect(AgentTeamStatus.completed.label, '全部完成');
      expect(AgentTeamStatus.interrupted.label, '有成员被强制结束或中断');
    });
  });

  group('team', () {
    test('roster with activity, model and state labels', () {
      final members = teamMembers(sampleTeam(), sampleAgentSessions(withTeam: true));
      expect(members.map((m) => m.member.name), ['lead', 'reviewer', 'tester']);
      expect(members[2].running, isTrue);
      expect(members[2].stateLabel, '运行中');
      expect(members[1].state, AgentRunState.completed);
      expect(members[1].stateLabel, '已完成');
      expect(members[1].timing!.lastTurnCompleted, isTrue);
      expect(members[1].model!.model, 'deepseek-flash');
      // No timing yet: a quiet member still reads as completed, never 未运行.
      const quiet = TeamMemberView(
        member: TeamMember(id: 'q', name: 'q', lead: false, phase: 'active'),
        running: false,
      );
      expect(quiet.state, AgentRunState.completed);
      expect(quiet.stateLabel, '已完成');
      const failed = TeamMemberView(
        member: TeamMember(id: 'f', name: 'f', lead: false, phase: 'failed', error: 'no model'),
        running: false,
      );
      expect(failed.state, AgentRunState.failed);
      expect(failed.stateLabel, '异常');
      const errored = TeamMemberView(
        member: TeamMember(id: 'e', name: 'e', lead: false, phase: 'active', error: 'boom'),
        running: false,
      );
      expect(errored.state, AgentRunState.failed);
      const cut = TeamMemberView(
        member: TeamMember(id: 'i', name: 'i', lead: false, phase: 'active'),
        running: false,
        timing: SubagentTiming(settled: Duration(seconds: 5), lastTurnCompleted: false),
      );
      expect(cut.state, AgentRunState.interrupted);
      expect(cut.stateLabel, '异常');
      const provisioning = TeamMemberView(
        member: TeamMember(id: 'p', name: 'p', lead: false, phase: 'provisioning'),
        running: false,
      );
      expect(provisioning.stateLabel, '准备中');
      expect(provisioning.state, AgentRunState.running);
    });

    test('tasks parse with readiness and owners', () {
      final tasks = sampleTeam().tasks;
      expect(tasks.map((t) => t.status), ['completed', 'in_progress', 'pending', 'pending']);
      expect(tasks[2].ready, isFalse);
      expect(tasks[2].blockedBy, ['task-2']);
      expect(tasks[3].ready, isTrue);
      expect(tasks[3].ownerName, isNull);
    });
  });
}
