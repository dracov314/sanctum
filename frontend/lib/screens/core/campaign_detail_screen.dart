// Campaign detail — Overview / Characters / Members / Wiki / Resources / Notes / Files.
// System-agnostic: every tab talks to the generic /api/campaigns backend.
// The active tab is a ?tab= query param so tabs are deep-linkable.

import 'dart:async';
import 'dart:convert';
import 'package:web/web.dart' as html;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../api/client.dart';
import '../../providers/auth_provider.dart';
import '../../providers/campaigns_provider.dart';
import '../../ui/chrome.dart';
import '../../ui/parchment.dart';
import '../../ui/sheet_formula.dart';
import 'campaign_wiki.dart';
import 'campaign_system_extras.dart';

const _tabs = ['overview', 'characters', 'schedule', 'members', 'wiki', 'resources', 'notes', 'files'];

class CampaignDetailScreen extends ConsumerWidget {
  final String campaignId;
  final String tab;
  const CampaignDetailScreen({super.key, required this.campaignId, required this.tab});

  bool _isGm(String? role) => role == 'owner' || role == 'gm';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignDetailProvider(campaignId));
    final params = GoRouterState.of(context).uri.queryParameters;

    return PageChrome(
      child: async.when(
        loading: () => const Center(child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _BackLink(),
          const SizedBox(height: 12),
          Text('Could not load this campaign: $e',
              style: const TextStyle(fontSize: 12, color: kFail)),
        ]),
        data: (c) {
          final isGm = _isGm(c['role'] as String?);
          final moduleTabs = campaignSystemTabs(c, isGm: isGm);
          // A game-system module's own tab (e.g. Fuzion's Characters) replaces
          // the core tab of the same id.
          final coreTabs = _tabs.where((t) => !moduleTabs.any((m) => m.id == t)).toList();
          final allIds = [...coreTabs, ...moduleTabs.map((t) => t.id)];
          final active = allIds.contains(tab) ? tab : 'overview';
          final moduleTab = moduleTabs.where((t) => t.id == active).firstOrNull;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _BackLink(),
            const SizedBox(height: 10),
            Row(children: [
              Flexible(child: Text(c['name'] as String? ?? '',
                  style: serif(22, color: kT100), overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 12),
              PillButton('Session Room', () => context.go('/campaigns/$campaignId/session')),
            ]),
            if ((c['description'] as String?)?.isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Text(c['description'] as String,
                  style: const TextStyle(fontSize: 12, color: kT68)),
            ],
            const SizedBox(height: 16),
            Builder(builder: (context) {
              final tabs = [
                for (final t in coreTabs)
                  RefTab(_label(t), t == active, () => context.go('/campaigns/$campaignId?tab=$t')),
                for (final t in moduleTabs)
                  RefTab(t.label, t.id == active, () => context.go('/campaigns/$campaignId?tab=${t.id}')),
              ];
              // Phones wrap the tabs so none hide off-screen.
              if (isPhone(context)) return Wrap(spacing: 14, children: tabs);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [for (final t in tabs) ...[t, const SizedBox(width: 18)]]),
              );
            }),
            Container(height: 1, color: kBorderDim),
            const SizedBox(height: 20),
            Expanded(
              child: moduleTab != null
                  ? moduleTab.builder(campaignId, isGm: isGm, params: params)
                  : SingleChildScrollView(
                      child: switch (active) {
                        'characters' => params['char'] != null
                            ? _CharacterSheet(campaign: c, characterId: params['char']!, isGm: isGm,
                                page: params['sheet'] == 'inventory' ? 'inventory' : 'stats')
                            : _CharactersTab(campaign: c, isGm: isGm),
                        'schedule' => _ScheduleTab(campaignId: campaignId, isGm: isGm),
                        'members' => _MembersTab(campaignId: campaignId, isGm: isGm),
                        'wiki' => CampaignWikiPanel(gameId: campaignId, isGm: isGm),
                        'resources' => _ResourcesTab(campaignId: campaignId, isGm: isGm),
                        'notes' => _NotesTab(campaignId: campaignId, isGm: isGm),
                        'files' => _FilesTab(campaignId: campaignId, isGm: isGm),
                        _ => _OverviewTab(campaign: c, isGm: isGm),
                      },
                    ),
            ),
          ]);
        },
      ),
    );
  }

  static String _label(String t) => switch (t) {
        'overview' => 'Overview',
        'characters' => 'Characters',
        'schedule' => 'Schedule',
        'members' => 'Members',
        'wiki' => 'Wiki',
        'resources' => 'Resources',
        'notes' => 'Notes',
        'files' => 'Files',
        _ => t,
      };
}

class _BackLink extends StatelessWidget {
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => context.go('/campaigns'),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.chevron_left, size: 16, color: kLink),
          Text('All campaigns', style: TextStyle(fontSize: 12, color: kLink)),
        ]),
      );
}

// ── Overview ────────────────────────────────────────────────────────────────

class _OverviewTab extends ConsumerWidget {
  final Map<String, dynamic> campaign;
  final bool isGm;
  const _OverviewTab({required this.campaign, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = campaign['id'] as String;
    final systemCard = campaignOverviewCardFor(campaign, isGm: isGm);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (systemCard != null) ...[systemCard, const SizedBox(height: 16)],
      Text('Your role: ${(campaign['role'] as String? ?? 'player').toUpperCase()}',
          style: const TextStyle(fontSize: 12, color: kT68)),
      const SizedBox(height: 10),
      _NextSessionLine(campaignId: id),
      const SizedBox(height: 16),
      if (isGm) ...[
        PillButtonOutlined('Edit name & description', () => _edit(context, ref)),
        const SizedBox(height: 10),
      ],
      if (campaign['role'] == 'owner')
        PillButtonOutlined('Delete campaign', () => _confirmDelete(context, ref, id)),
    ]);
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final id = campaign['id'] as String;
    final nameCtrl = TextEditingController(text: campaign['name'] as String? ?? '');
    final descCtrl = TextEditingController(text: campaign['description'] as String? ?? '');
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Edit campaign', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              const FieldLabel('NAME'),
              const SizedBox(height: 4),
              RefInput(nameCtrl, hint: 'Campaign name'),
              const SizedBox(height: 10),
              const FieldLabel('DESCRIPTION'),
              const SizedBox(height: 4),
              RefInput(descCtrl, hint: 'Optional', maxLines: 3),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                const SizedBox(width: 8),
                PillButton('Save', () async {
                  await apiPatch('/campaigns/$id', {
                    'name': nameCtrl.text.trim(),
                    'description': descCtrl.text.trim(),
                  });
                  ref.invalidate(campaignDetailProvider(id));
                  ref.invalidate(campaignsProvider);
                  if (ctx.mounted) Navigator.pop(ctx);
                }),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kCard,
        title: Text('Delete this campaign?', style: serif(15, color: kT100)),
        content: const Text('This removes the campaign and everything in it. This cannot be undone.',
            style: TextStyle(fontSize: 12, color: kT68)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete', style: TextStyle(color: kFail))),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(campaignsProvider.notifier).delete(id);
      if (context.mounted) context.go('/campaigns');
    }
  }
}

// ── Session scheduling ─────────────────────────────────────────────────────

String _fmtDateTime(String iso) {
  final dt = DateTime.parse(iso).toLocal();
  return DateFormat('EEE, MMM d · h:mm a').format(dt);
}

Map<String, dynamic>? _confirmedUpcoming(List<Map<String, dynamic>> polls) {
  final now = DateTime.now();
  final confirmed = polls.where((p) =>
      p['status'] == 'confirmed' && p['confirmed_starts_at'] != null);
  Map<String, dynamic>? best;
  for (final p in confirmed) {
    final when = DateTime.tryParse(p['confirmed_starts_at'] as String)?.toLocal();
    if (when == null || when.isBefore(now.subtract(const Duration(hours: 6)))) continue;
    if (best == null ||
        when.isBefore(DateTime.parse(best['confirmed_starts_at'] as String).toLocal())) {
      best = p;
    }
  }
  return best;
}

class _NextSessionLine extends ConsumerWidget {
  final String campaignId;
  const _NextSessionLine({required this.campaignId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(sessionPollsProvider(campaignId));
    final poll = async.maybeWhen(
        data: (polls) => _confirmedUpcoming(polls), orElse: () => null);
    return InkWell(
      onTap: () => context.go('/campaigns/$campaignId?tab=schedule'),
      child: Row(children: [
        const Icon(Icons.event_outlined, size: 14, color: kT55),
        const SizedBox(width: 6),
        Text(
          poll != null
              ? 'Next session: ${_fmtDateTime(poll['confirmed_starts_at'] as String)}'
              : 'No session scheduled — open the Schedule tab',
          style: const TextStyle(fontSize: 12, color: kT68),
        ),
      ]),
    );
  }
}

class _ScheduleTab extends ConsumerWidget {
  final String campaignId;
  final bool isGm;
  const _ScheduleTab({required this.campaignId, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(sessionPollsProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (isGm) ...[
        PillButtonOutlined('+ Propose session times', () => _propose(context, ref)),
        const SizedBox(height: 4),
        const Text('Players mark which slots work; confirm one when it’s settled.',
            style: TextStyle(fontSize: 10, color: kT45)),
        const SizedBox(height: 14),
      ],
      async.when(
        loading: () => const Padding(
            padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (polls) {
          if (polls.isEmpty) {
            return const Text('No sessions proposed yet.',
                style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(
            children: [for (final p in polls) _PollCard(campaignId: campaignId, poll: p, isGm: isGm)],
          );
        },
      ),
    ]);
  }

  Future<void> _propose(BuildContext context, WidgetRef ref) async {
    final titleCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final slots = <DateTime>[];
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Dialog(
          backgroundColor: kCard,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Propose session times', style: serif(15, color: kT100)),
                const SizedBox(height: 12),
                const FieldLabel('TITLE'),
                const SizedBox(height: 4),
                RefInput(titleCtrl, hint: 'e.g. Session 12'),
                const SizedBox(height: 10),
                const FieldLabel('NOTE (OPTIONAL)'),
                const SizedBox(height: 4),
                RefInput(noteCtrl, hint: 'Anything players should know', maxLines: 2),
                const SizedBox(height: 12),
                const FieldLabel('CANDIDATE TIMES'),
                const SizedBox(height: 4),
                for (int i = 0; i < slots.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(children: [
                      Expanded(child: Text(_fmtDateTime(slots[i].toIso8601String()),
                          style: const TextStyle(fontSize: 12, color: kT100))),
                      InkWell(
                        onTap: () => setS(() => slots.removeAt(i)),
                        child: const Icon(Icons.close, size: 14, color: kT45),
                      ),
                    ]),
                  ),
                TextButton.icon(
                  onPressed: () async {
                    final picked = await _pickDateTime(ctx);
                    if (picked != null) setS(() => slots.add(picked));
                  },
                  icon: const Icon(Icons.add, size: 16, color: kLink),
                  label: const Text('Add a time', style: TextStyle(fontSize: 12, color: kLink)),
                ),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                  const SizedBox(width: 8),
                  PillButton('Create', () async {
                    if (titleCtrl.text.trim().isEmpty || slots.isEmpty) return;
                    try {
                      await createSessionPoll(campaignId,
                          title: titleCtrl.text.trim(),
                          note: noteCtrl.text.trim(),
                          slots: slots);
                      ref.invalidate(sessionPollsProvider(campaignId));
                      if (ctx.mounted) Navigator.pop(ctx);
                    } on ApiException catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text(_detail(e.message))));
                      }
                    }
                  }),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Future<DateTime?> _pickDateTime(BuildContext ctx) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: ctx,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: now.add(const Duration(days: 1)),
    );
    if (date == null || !ctx.mounted) return null;
    final time = await showTimePicker(
      context: ctx,
      initialTime: const TimeOfDay(hour: 19, minute: 0),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }
}

class _PollCard extends ConsumerWidget {
  final String campaignId;
  final Map<String, dynamic> poll;
  final bool isGm;
  const _PollCard({required this.campaignId, required this.poll, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = poll['status'] as String? ?? 'open';
    final options = (poll['options'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final mine = (poll['my_responses'] as Map?)?.cast<String, String>() ?? {};
    final confirmedId = poll['confirmed_option_id'] as String?;
    final pollId = poll['id'] as String;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: kCard,
        border: Border.all(color: status == 'confirmed' ? kSuccess : kBorderDim),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(poll['title'] as String? ?? 'Session',
              style: serif(14, color: kT100))),
          _StatusPill(status),
          if (isGm) ...[
            const SizedBox(width: 6),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, size: 16, color: kT68),
              color: kCard,
              onSelected: (v) async {
                if (v == 'reopen') {
                  await updateSessionPoll(campaignId, pollId, status: 'open');
                } else if (v == 'close') {
                  await updateSessionPoll(campaignId, pollId, status: 'closed');
                } else if (v == 'delete') {
                  await deleteSessionPoll(campaignId, pollId);
                }
                ref.invalidate(sessionPollsProvider(campaignId));
              },
              itemBuilder: (_) => [
                if (status != 'open')
                  const PopupMenuItem(value: 'reopen',
                      child: Text('Reopen', style: TextStyle(fontSize: 12, color: kT100))),
                if (status != 'closed')
                  const PopupMenuItem(value: 'close',
                      child: Text('Close', style: TextStyle(fontSize: 12, color: kT100))),
                const PopupMenuItem(value: 'delete',
                    child: Text('Delete', style: TextStyle(fontSize: 12, color: kFail))),
              ],
            ),
          ],
        ]),
        if ((poll['note'] as String?)?.isNotEmpty == true) ...[
          const SizedBox(height: 4),
          Text(poll['note'] as String, style: const TextStyle(fontSize: 11, color: kT55)),
        ],
        const SizedBox(height: 10),
        for (final o in options)
          _OptionRow(
            campaignId: campaignId,
            pollId: pollId,
            option: o,
            myVote: mine[o['id']],
            isConfirmed: o['id'] == confirmedId,
            canRespond: status == 'open',
            isGm: isGm,
          ),
      ]),
    );
  }
}

class _OptionRow extends ConsumerWidget {
  final String campaignId;
  final String pollId;
  final Map<String, dynamic> option;
  final String? myVote;
  final bool isConfirmed;
  final bool canRespond;
  final bool isGm;
  const _OptionRow({
    required this.campaignId,
    required this.pollId,
    required this.option,
    required this.myVote,
    required this.isConfirmed,
    required this.canRespond,
    required this.isGm,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tally = (option['tally'] as Map?)?.cast<String, dynamic>() ?? {};
    final yes = (tally['yes'] as List?)?.length ?? 0;
    final maybe = (tally['maybe'] as List?)?.length ?? 0;
    final no = (tally['no'] as List?)?.length ?? 0;
    final id = option['id'] as String;

    Future<void> vote(String v) async {
      await respondSessionPoll(campaignId, pollId, {id: myVote == v ? 'no' : v});
      ref.invalidate(sessionPollsProvider(campaignId));
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isConfirmed ? const Color(0x1A7FA65C) : kWell,
        border: Border.all(color: isConfirmed ? kSuccess : kBorderDim),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_fmtDateTime(option['starts_at'] as String),
                style: TextStyle(fontSize: 12,
                    color: isConfirmed ? kSuccess : kT100,
                    fontWeight: isConfirmed ? FontWeight.w600 : FontWeight.w400)),
            const SizedBox(height: 2),
            Text('✓ $yes  ? $maybe  ✗ $no', style: const TextStyle(fontSize: 10, color: kT45)),
          ]),
        ),
        if (canRespond) ...[
          _voteChip('Yes', myVote == 'yes', kSuccess, () => vote('yes')),
          const SizedBox(width: 4),
          _voteChip('Maybe', myVote == 'maybe', kWarn, () => vote('maybe')),
          const SizedBox(width: 4),
          _voteChip('No', myVote == 'no', kFail, () => vote('no')),
        ],
        if (isGm) ...[
          const SizedBox(width: 6),
          InkWell(
            onTap: () async {
              await updateSessionPoll(campaignId, pollId,
                  confirmedOptionId: isConfirmed ? null : id, clearConfirmed: isConfirmed);
              ref.invalidate(sessionPollsProvider(campaignId));
            },
            child: Text(isConfirmed ? 'Unconfirm' : 'Confirm',
                style: const TextStyle(fontSize: 10, color: kLink)),
          ),
        ],
      ]),
    );
  }

  Widget _voteChip(String label, bool active, Color color, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: active ? color.withValues(alpha: 0.22) : Colors.transparent,
            border: Border.all(color: active ? color : kBorderDim),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(label,
              style: TextStyle(fontSize: 10, color: active ? color : kT55)),
        ),
      );
}

class _StatusPill extends StatelessWidget {
  final String status;
  const _StatusPill(this.status);
  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      'confirmed' => ('CONFIRMED', kSuccess),
      'closed' => ('CLOSED', kT45),
      _ => ('OPEN', kInfo),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(border: Border.all(color: color), borderRadius: BorderRadius.circular(3)),
      child: Text(label, style: TextStyle(fontSize: 8, letterSpacing: 0.5, color: color)),
    );
  }
}

// ── Members ─────────────────────────────────────────────────────────────────

class _MembersTab extends ConsumerWidget {
  final String campaignId;
  final bool isGm;
  const _MembersTab({required this.campaignId, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignMembersProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (isGm) ...[
        PillButtonOutlined('+ Add member', () => _addMember(context, ref)),
        const SizedBox(height: 4),
        const Text('Members must have signed in to Sanctum at least once.',
            style: TextStyle(fontSize: 10, color: kT45)),
        const SizedBox(height: 14),
      ],
      async.when(
        loading: () => const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (members) {
          if (members.isEmpty) {
            return const Text('No members yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          final onlyOwner = members.every((m) => m['is_owner'] == true);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (onlyOwner)
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: Text('No players added yet.', style: TextStyle(fontSize: 12, color: kT55)),
              ),
            for (final m in members)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: kCard, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(6)),
                child: Row(children: [
                  Expanded(child: Text(
                      (m['display_name'] as String?)?.isNotEmpty == true
                          ? m['display_name'] as String
                          : m['username'] as String? ?? '',
                      style: const TextStyle(fontSize: 12, color: kT100))),
                  Text((m['role'] as String? ?? 'player').toUpperCase(),
                      style: const TextStyle(fontSize: 10, color: kT55)),
                  if (isGm && m['is_owner'] != true) ...[
                    const SizedBox(width: 10),
                    InkWell(
                      onTap: () async {
                        await apiDelete('/campaigns/$campaignId/members/${m['user_id']}');
                        ref.invalidate(campaignMembersProvider(campaignId));
                      },
                      child: const Icon(Icons.close, size: 14, color: kT45),
                    ),
                  ],
                ]),
              ),
          ]);
        },
      ),
      if (isGm) ...[
        const SizedBox(height: 28),
        _InviteLinksSection(campaignId: campaignId),
      ],
    ]);
  }

  Future<void> _addMember(BuildContext context, WidgetRef ref) async {
    final userCtrl = TextEditingController();
    String role = 'player';
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Add member', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              const FieldLabel('USERNAME'),
              const SizedBox(height: 4),
              RefInput(userCtrl, hint: 'Their Sanctum username'),
              const SizedBox(height: 10),
              const FieldLabel('ROLE'),
              const SizedBox(height: 4),
              Row(children: [
                ChoiceChipX('Player', role == 'player', () => setS(() => role = 'player')),
                const SizedBox(width: 6),
                ChoiceChipX('GM', role == 'gm', () => setS(() => role = 'gm')),
              ]),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                const SizedBox(width: 8),
                PillButton('Add', () async {
                  if (userCtrl.text.trim().isEmpty) return;
                  try {
                    await apiPost('/campaigns/$campaignId/members',
                        {'username': userCtrl.text.trim(), 'role': role});
                    ref.invalidate(campaignMembersProvider(campaignId));
                    if (ctx.mounted) Navigator.pop(ctx);
                  } on ApiException catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(_detail(e.message))));
                    }
                  }
                }),
              ]),
            ]),
          ),
        ),
      )),
    );
  }
}

// ── Invite links ────────────────────────────────────────────────────────────

class _InviteLinksSection extends ConsumerWidget {
  final String campaignId;
  const _InviteLinksSection({required this.campaignId});

  String _url(String token) => '${html.window.location.origin}/#/join/$token';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignInvitesProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeading('INVITE LINKS'),
      const SizedBox(height: 4),
      const Text('Share a link so someone can join without you knowing their account.',
          style: TextStyle(fontSize: 10, color: kT45)),
      const SizedBox(height: 10),
      PillButtonOutlined('+ New invite link', () => _create(context, ref)),
      const SizedBox(height: 12),
      async.when(
        loading: () => const SizedBox.shrink(),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (invites) {
          if (invites.isEmpty) {
            return const Text('No invite links yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(children: [
            for (final inv in invites) _row(context, ref, inv),
          ]);
        },
      ),
    ]);
  }

  Widget _row(BuildContext context, WidgetRef ref, Map<String, dynamic> inv) {
    final active = inv['active'] == true;
    final token = inv['token'] as String;
    final maxUses = inv['max_uses'] as int?;
    final uses = inv['uses'] ?? 0;
    final expiresAt = inv['expires_at'] as String?;
    final parts = <String>[
      (inv['role'] as String? ?? 'player').toUpperCase(),
      maxUses == null ? '$uses used' : '$uses / $maxUses used',
      if (expiresAt != null) 'expires ${expiresAt.split('T').first}',
      if (inv['is_revoked'] == true) 'revoked',
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: kCard,
        border: Border.all(color: active ? kBorderDim : const Color(0x33C1443B)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_url(token),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: active ? kLink : kT45)),
            const SizedBox(height: 2),
            Text(parts.join(' · '), style: const TextStyle(fontSize: 10, color: kT45)),
          ]),
        ),
        if (active) ...[
          IconButton(
            tooltip: 'Copy link',
            icon: const Icon(Icons.copy, size: 15, color: kT68),
            onPressed: () {
              html.window.navigator.clipboard.writeText(_url(token));
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Invite link copied')));
            },
          ),
          IconButton(
            tooltip: 'Revoke',
            icon: const Icon(Icons.link_off, size: 15, color: kFail),
            onPressed: () async {
              await revokeCampaignInvite(campaignId, inv['id'] as String);
              ref.invalidate(campaignInvitesProvider(campaignId));
            },
          ),
        ],
      ]),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    String role = 'player';
    String expiry = '7';
    String uses = '';
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Dialog(
          backgroundColor: kCard,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('New invite link', style: serif(15, color: kT100)),
                const SizedBox(height: 12),
                const FieldLabel('JOINS AS'),
                const SizedBox(height: 4),
                Row(children: [
                  ChoiceChipX('Player', role == 'player', () => setS(() => role = 'player')),
                  const SizedBox(width: 6),
                  ChoiceChipX('GM', role == 'gm', () => setS(() => role = 'gm')),
                ]),
                const SizedBox(height: 12),
                const FieldLabel('EXPIRES AFTER'),
                const SizedBox(height: 4),
                Wrap(spacing: 6, children: [
                  for (final d in const ['1', '7', '30', ''])
                    ChoiceChipX(d.isEmpty ? 'Never' : '$d days', expiry == d, () => setS(() => expiry = d)),
                ]),
                const SizedBox(height: 12),
                const FieldLabel('MAX USES (BLANK = UNLIMITED)'),
                const SizedBox(height: 4),
                SizedBox(
                  width: 120,
                  child: TextField(
                    keyboardType: TextInputType.number,
                    onChanged: (v) => uses = v,
                    style: const TextStyle(fontSize: 13, color: kT100),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: kInput,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: const BorderSide(color: kBorderDim),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                  const SizedBox(width: 8),
                  PillButton('Create', () async {
                    try {
                      await createCampaignInvite(
                        campaignId,
                        role: role,
                        maxUses: int.tryParse(uses.trim()),
                        expiresInDays: expiry.isEmpty ? null : int.parse(expiry),
                      );
                      ref.invalidate(campaignInvitesProvider(campaignId));
                      if (ctx.mounted) Navigator.pop(ctx);
                    } on ApiException catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text(_detail(e.message))));
                      }
                    }
                  }),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Resources ───────────────────────────────────────────────────────────────

class _ResourcesTab extends ConsumerWidget {
  final String campaignId;
  final bool isGm;
  const _ResourcesTab({required this.campaignId, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignResourcesProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (isGm) ...[
        PillButtonOutlined('+ Add link', () => _add(context, ref)),
        const SizedBox(height: 14),
      ],
      async.when(
        loading: () => const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (resources) {
          if (resources.isEmpty) {
            return const Text('No resources yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(children: [
            for (final r in resources)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: kCard, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(6)),
                child: Row(children: [
                  const Icon(Icons.link, size: 14, color: kT55),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      onTap: () {
                        final u = r['url'] as String?;
                        if (u != null && u.isNotEmpty) html.window.open(u, '_blank');
                      },
                      child: Text(r['name'] as String? ?? r['url'] as String? ?? '',
                          style: const TextStyle(fontSize: 12, color: kLink)),
                    ),
                  ),
                  if (isGm)
                    InkWell(
                      onTap: () async {
                        await apiDelete('/campaigns/$campaignId/resources/${r['id']}');
                        ref.invalidate(campaignResourcesProvider(campaignId));
                      },
                      child: const Icon(Icons.close, size: 14, color: kT45),
                    ),
                ]),
              ),
          ]);
        },
      ),
    ]);
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Add a link', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              const FieldLabel('LABEL'),
              const SizedBox(height: 4),
              RefInput(nameCtrl, hint: 'e.g. Session prep doc'),
              const SizedBox(height: 10),
              const FieldLabel('URL'),
              const SizedBox(height: 4),
              RefInput(urlCtrl, hint: 'https://…'),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                const SizedBox(width: 8),
                PillButton('Add', () async {
                  if (urlCtrl.text.trim().isEmpty) return;
                  await apiPost('/campaigns/$campaignId/resources', {
                    'name': nameCtrl.text.trim().isEmpty ? urlCtrl.text.trim() : nameCtrl.text.trim(),
                    'resource_type': 'link',
                    'url': urlCtrl.text.trim(),
                  });
                  ref.invalidate(campaignResourcesProvider(campaignId));
                  if (ctx.mounted) Navigator.pop(ctx);
                }),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── Characters ──────────────────────────────────────────────────────────────

class _CharactersTab extends ConsumerWidget {
  final Map<String, dynamic> campaign;
  final bool isGm;
  const _CharactersTab({required this.campaign, required this.isGm});

  String get _id => campaign['id'] as String;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignCharactersProvider(_id));
    final me = ref.watch(authProvider).value;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      PillButtonOutlined('+ New character', () => _add(context, ref)),
      const SizedBox(height: 14),
      async.when(
        loading: () => const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (chars) {
          if (chars.isEmpty) {
            return const Text('No characters yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(children: [
            for (final ch in chars)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: kCard, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(6)),
                child: Row(children: [
                  const Icon(Icons.person_outline, size: 14, color: kT55),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      onTap: () => context.go('/campaigns/$_id?tab=characters&char=${ch['id']}'),
                      child: Text(ch['name'] as String? ?? '', style: const TextStyle(fontSize: 12, color: kLink)),
                    ),
                  ),
                  if (ch['owner_name'] != null) ...[
                    Text(ch['owner_name'] as String, style: const TextStyle(fontSize: 10.5, color: kT45)),
                    const SizedBox(width: 10),
                  ],
                  if (isGm || ch['owner_id'] == me?.id)
                    InkWell(
                      onTap: () async {
                        await apiDelete('/campaigns/$_id/characters/${ch['id']}');
                        ref.invalidate(campaignCharactersProvider(_id));
                      },
                      child: const Icon(Icons.close, size: 14, color: kT45),
                    ),
                ]),
              ),
          ]);
        },
      ),
    ]);
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final nameCtrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('New character', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              const FieldLabel('NAME'),
              const SizedBox(height: 4),
              RefInput(nameCtrl, hint: 'Character name'),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                const SizedBox(width: 8),
                PillButton('Create', () async {
                  if (nameCtrl.text.trim().isEmpty) return;
                  await apiPost('/campaigns/$_id/characters', {'name': nameCtrl.text.trim()});
                  ref.invalidate(campaignCharactersProvider(_id));
                  if (ctx.mounted) Navigator.pop(ctx);
                }),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── Character sheet ─────────────────────────────────────────────────────────
// Parchment sheet built from the campaign's own definitions
// (settings.characteristics / derived_stats / starting_skills). Values are free
// text so any notation fits; every edit autosaves. Shape of `data`:
//   {"characteristics": {name: value}, "derived_stats": {…},
//    "skills": [{"name", "value", "characteristic", "starter"}],
//    "inventory": [{"name", "qty", "notes"}]}
// Two pages, Stats and Inventory (?sheet=). A "starting_skills" map is read as a fallback.

const _sheetSections = [
  ('characteristics', 'CHARACTERISTICS'),
  ('derived_stats', 'DERIVED STATS'),
];

/// One skill row. Starter skills come from the campaign's starting_skills list;
/// the rest are added per character.
class _Skill {
  String name;
  String value;
  String? characteristic;
  final bool starter;
  _Skill(this.name, this.value, this.characteristic, {required this.starter});

  Map<String, dynamic> toJson() =>
      {'name': name, 'value': value, 'characteristic': characteristic, 'starter': starter};
}

/// One inventory row, edited inline on the sheet's Inventory page.
class _Item {
  final TextEditingController name;
  final TextEditingController qty;
  final TextEditingController notes;
  _Item(String n, String q, String no)
      : name = TextEditingController(text: n),
        qty = TextEditingController(text: q),
        notes = TextEditingController(text: no);

  void dispose() {
    name.dispose();
    qty.dispose();
    notes.dispose();
  }

  Map<String, dynamic> toJson() {
    final q = qty.text.trim();
    return {'name': name.text.trim(), 'qty': int.tryParse(q) ?? (q.isEmpty ? 1 : q), 'notes': notes.text.trim()};
  }
}

class _CharacterSheet extends ConsumerStatefulWidget {
  final Map<String, dynamic> campaign;
  final String characterId;
  final bool isGm;
  final String page; // 'stats' | 'inventory'
  const _CharacterSheet({required this.campaign, required this.characterId, required this.isGm, this.page = 'stats'});

  @override
  ConsumerState<_CharacterSheet> createState() => _CharacterSheetState();
}

class _CharacterSheetState extends ConsumerState<_CharacterSheet> {
  Map<String, dynamic>? _char;
  Object? _error;
  final _nameCtrl = TextEditingController();
  // section key → entry name → controller
  final Map<String, Map<String, TextEditingController>> _ctrls = {};
  List<_Skill> _skills = [];
  final List<_Item> _items = [];
  Timer? _debounce;
  String _status = '';

  String get _cid => widget.campaign['id'] as String;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameCtrl.dispose();
    for (final m in _ctrls.values) {
      for (final c in m.values) {
        c.dispose();
      }
    }
    for (final it in _items) {
      it.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final ch = await apiGet('/campaigns/$_cid/characters/${widget.characterId}') as Map<String, dynamic>;
      final data = (ch['data'] as Map?) ?? {};
      final settings = (widget.campaign['settings'] as Map?) ?? {};
      _nameCtrl.text = ch['name'] as String? ?? '';
      for (final (key, _) in _sheetSections) {
        final saved = (data[key] as Map?) ?? {};
        _ctrls[key] = {
          for (final n in ((settings[key] as List?) ?? []).cast<String>())
            n: TextEditingController(text: saved[n]?.toString() ?? ''),
        };
      }
      _skills = _loadSkills(data, settings);
      _items.addAll([
        for (final m in ((data['inventory'] as List?) ?? []).whereType<Map>())
          _Item(m['name']?.toString() ?? '', m['qty']?.toString() ?? '1', m['notes']?.toString() ?? ''),
      ]);
      setState(() => _char = ch);
    } catch (e) {
      setState(() => _error = e);
    }
  }

  bool get _canEdit {
    final me = ref.read(authProvider).value;
    return widget.isGm || (me != null && _char?['owner_id'] == me.id);
  }

  void _changed() {
    setState(() => _status = 'Saving…');
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _save);
  }

  List<_Skill> _loadSkills(Map data, Map settings) {
    final saved = [
      for (final m in ((data['skills'] as List?) ?? []).whereType<Map>())
        if ((m['name'] as String?)?.trim().isNotEmpty == true) m,
    ];
    final legacy = (data['starting_skills'] as Map?) ?? {};
    Map? savedFor(String n) =>
        saved.where((m) => (m['name'] as String).toLowerCase() == n.toLowerCase()).firstOrNull;
    final starters = ((settings['starting_skills'] as List?) ?? []).cast<String>();
    return [
      for (final n in starters)
        _Skill(n, (savedFor(n)?['value'] ?? legacy[n] ?? '').toString(),
            savedFor(n)?['characteristic'] as String?, starter: true),
      for (final m in saved)
        if (!starters.any((n) => n.toLowerCase() == (m['name'] as String).toLowerCase()))
          _Skill(m['name'] as String, (m['value'] ?? '').toString(), m['characteristic'] as String?, starter: false),
    ];
  }

  Future<void> _save() async {
    // Keep keys the campaign no longer defines rather than dropping them.
    final data = Map<String, dynamic>.from((_char?['data'] as Map?) ?? {});
    for (final (key, _) in _sheetSections) {
      data[key] = {
        ...((data[key] as Map?) ?? {}),
        for (final e in _ctrls[key]!.entries)
          e.key: key == 'derived_stats' && _formulas.containsKey(e.key)
              ? (_derivedValue(e.key) ?? '')
              : e.value.text.trim(),
      };
    }
    data['skills'] = [for (final sk in _skills) sk.toJson()];
    // Rows with no name yet are still being typed; they save once named.
    data['inventory'] = [
      for (final it in _items)
        if (it.name.text.trim().isNotEmpty) it.toJson(),
    ];
    final body = <String, dynamic>{'data': data};
    if (_nameCtrl.text.trim().isNotEmpty) body['name'] = _nameCtrl.text.trim();
    try {
      final ch = await apiPatch('/campaigns/$_cid/characters/${widget.characterId}', body) as Map<String, dynamic>;
      ref.invalidate(campaignCharactersProvider(_cid));
      if (mounted) setState(() { _char = ch; _status = 'Saved'; });
    } catch (e) {
      if (mounted) setState(() => _status = 'Could not save: $e');
    }
  }

  Map<String, String> get _formulas =>
      (((widget.campaign['settings'] as Map?)?['derived_formulas'] as Map?) ?? {}).cast<String, String>();

  Map<String, String> get _charValues =>
      {for (final e in _ctrls['characteristics']!.entries) e.key: e.value.text};

  /// The computed value of a formula-driven derived stat, or null when it
  /// can't be worked out yet (e.g. a characteristic is still blank).
  String? _derivedValue(String name) {
    try {
      return evaluateFormula(_formulas[name]!, _charValues);
    } on FormulaError {
      return null;
    }
  }

  /// Players (and GMs) set characteristic values here; the sheet boxes are
  /// display-only so the numbers change in one deliberate step.
  Future<void> _editCharacteristics() async {
    final ctrls = _ctrls['characteristics']!;
    final edits = {for (final e in ctrls.entries) e.key: TextEditingController(text: e.value.text)};
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => _sheetDialog(ctx, 'Characteristics', [
        for (final e in edits.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              Expanded(child: Text(e.key, style: const TextStyle(fontSize: 12, color: kT100))),
              RefInput(e.value, width: 80, hint: '—'),
            ]),
          ),
      ]),
    );
    if (saved == true) {
      for (final e in edits.entries) {
        ctrls[e.key]!.text = e.value.text.trim();
      }
      setState(() => _status = 'Saving…');
      await _save();
    }
    for (final c in edits.values) {
      c.dispose();
    }
  }

  /// GM-only: how each derived stat is calculated, for every character in the
  /// campaign. A blank formula leaves that stat hand-entered.
  Future<void> _editFormulas() async {
    final edits = {
      for (final n in _ctrls['derived_stats']!.keys) n: TextEditingController(text: _formulas[n] ?? ''),
    };
    final names = _ctrls['characteristics']!.keys.join(', ');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => _sheetDialog(ctx, 'Derived stat formulas', [
          Text(
            'Use characteristic names with + − × ÷ ( ) and round, floor, ceil, min, max — '
            'e.g. "Constitution * 2". Put math in {braces} to mix in text: "{Movement * 2}m", '
            '"1d10+{Reflexes}". Leave blank to enter the value by hand.',
            style: const TextStyle(fontSize: 10.5, color: kT55, height: 1.4),
          ),
          if (names.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Characteristics: $names', style: const TextStyle(fontSize: 10.5, color: kT45)),
          ],
          const SizedBox(height: 12),
          for (final e in edits.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                SizedBox(width: 130, child: Text(e.key, style: const TextStyle(fontSize: 12, color: kT100))),
                Expanded(child: RefInput(e.value, hint: 'by hand', onChanged: (_) => setDialogState(() {}))),
                const SizedBox(width: 10),
                SizedBox(width: 150, child: _formulaPreview(e.value.text)),
              ]),
            ),
        ], wide: true),
      ),
    );
    if (saved == true) {
      try {
        await apiPatch('/campaigns/$_cid/settings', {
          'derived_formulas': {for (final e in edits.entries) e.key: e.value.text.trim()},
        });
        ref.invalidate(campaignDetailProvider(_cid));
      } catch (e) {
        if (mounted) setState(() => _status = 'Could not save formulas: $e');
      }
    }
    for (final c in edits.values) {
      c.dispose();
    }
  }

  /// Value for every skill; the linked characteristic for skills the player
  /// added. A GM can also set the characteristic on starter skills.
  Future<void> _editSkills() async {
    final charNames = _ctrls['characteristics']!.keys.toList();
    final rows = [
      for (final sk in _skills)
        (
          name: TextEditingController(text: sk.name),
          value: TextEditingController(text: sk.value),
          attr: ValueNotifier<String?>(charNames.contains(sk.characteristic) ? sk.characteristic : null),
          starter: sk.starter,
        ),
    ];
    void addRow() => rows.add((
          name: TextEditingController(),
          value: TextEditingController(),
          attr: ValueNotifier<String?>(null),
          starter: false,
        ));
    const head = TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: kT45, letterSpacing: 0.5);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => _sheetDialog(ctx, 'Skills', [
          const Row(children: [
            Expanded(child: Text('SKILL', style: head)),
            SizedBox(width: 140, child: Text('CHARACTERISTIC', style: head)),
            SizedBox(width: 8),
            SizedBox(width: 64, child: Text('VALUE', style: head)),
            SizedBox(width: 22),
          ]),
          const SizedBox(height: 6),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(children: [
                Expanded(
                  child: r.starter
                      ? Row(children: [
                          Flexible(child: Text(r.name.text, style: const TextStyle(fontSize: 12, color: kT100), overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 6),
                          const Text('starter', style: TextStyle(fontSize: 9.5, color: kT45)),
                        ])
                      : RefInput(r.name, hint: 'Skill name'),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 140,
                  child: widget.isGm || !r.starter
                      ? _attrDropdown(r.attr, charNames, setDialogState)
                      : Text(r.attr.value ?? '—', style: const TextStyle(fontSize: 11, color: kT55)),
                ),
                const SizedBox(width: 8),
                RefInput(r.value, width: 64, hint: '—'),
                SizedBox(
                  width: 22,
                  child: r.starter
                      ? null
                      : InkWell(
                          onTap: () => setDialogState(() => rows.remove(r)),
                          child: const Padding(
                            padding: EdgeInsets.only(left: 6),
                            child: Icon(Icons.close, size: 14, color: kT55),
                          ),
                        ),
                ),
              ]),
            ),
          const SizedBox(height: 4),
          InkWell(
            onTap: () => setDialogState(addRow),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('+ Add skill', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kLink)),
            ),
          ),
        ], wide: true),
      ),
    );
    if (saved == true) {
      final next = <_Skill>[];
      for (final r in rows) {
        final name = r.name.text.trim();
        // Drop unnamed rows and any added skill that duplicates an existing one.
        if (name.isEmpty || next.any((s) => s.name.toLowerCase() == name.toLowerCase())) continue;
        next.add(_Skill(name, r.value.text.trim(), r.attr.value, starter: r.starter));
      }
      setState(() {
        _skills = next;
        _status = 'Saving…';
      });
      await _save();
    }
    for (final r in rows) {
      r.name.dispose();
      r.value.dispose();
      r.attr.dispose();
    }
  }

  Widget _attrDropdown(ValueNotifier<String?> attr, List<String> charNames, StateSetter setDialogState) => Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(color: kInput, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(3)),
        child: DropdownButtonHideUnderline(child: DropdownButton<String?>(
          value: attr.value,
          isDense: true, isExpanded: true,
          hint: const Text('None', style: TextStyle(fontSize: 11, color: kT40)),
          dropdownColor: kCard,
          style: const TextStyle(fontSize: 11, color: Colors.white),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('None')),
            for (final n in charNames) DropdownMenuItem<String?>(value: n, child: Text(n)),
          ],
          onChanged: (v) => setDialogState(() => attr.value = v),
        )),
      );

  /// "value (value + characteristic)" when both are numbers, like the Fuzion
  /// sheet's "8 (17)"; otherwise just the value.
  String _skillDisplay(_Skill sk) {
    if (sk.value.isEmpty) return '—';
    final v = num.tryParse(sk.value);
    final a = sk.characteristic == null ? null : num.tryParse(_ctrls['characteristics']![sk.characteristic]?.text.trim() ?? '');
    if (v == null || a == null) return sk.value;
    return '${sk.value} (${formatNumber(v + a)})';
  }

  /// What a formula gives for this character, or why it can't be worked out.
  Widget _formulaPreview(String formula) {
    if (formula.trim().isEmpty) return const Text('', style: TextStyle(fontSize: 11));
    try {
      return Text('= ${evaluateFormula(formula, _charValues)}',
          style: const TextStyle(fontSize: 11, color: kSuccess), overflow: TextOverflow.ellipsis);
    } on FormulaError catch (e) {
      return Text(e.message, style: const TextStyle(fontSize: 10.5, color: kFail), overflow: TextOverflow.ellipsis);
    }
  }

  Widget _sheetDialog(BuildContext ctx, String title, List<Widget> body, {bool wide = false}) => Dialog(
        backgroundColor: kCard,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 640 : 380),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              Flexible(child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: body))),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx, false)),
                const SizedBox(width: 8),
                PillButton('Save', () => Navigator.pop(ctx, true)),
              ]),
            ]),
          ),
        ),
      );

  /// A section label that opens [onTap] when the viewer may use it, with a
  /// small pencil so it reads as clickable.
  Widget _sectionTitle(String label, TextStyle style, VoidCallback? onTap) {
    final text = Text(label, style: style);
    if (onTap == null) return text;
    return InkWell(
      onTap: onTap,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        text,
        const SizedBox(width: 4),
        const Icon(Icons.edit, size: 10, color: kAccent),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final back = InkWell(
      onTap: () => context.go('/campaigns/$_cid?tab=characters'),
      child: const Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.chevron_left, size: 16, color: kLink),
        Text('All characters', style: TextStyle(fontSize: 12, color: kLink)),
      ]),
    );
    if (_error != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        back,
        const SizedBox(height: 12),
        Text('Could not load this character: $_error', style: const TextStyle(fontSize: 12, color: kFail)),
      ]);
    }
    if (_char == null) {
      return const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent));
    }
    final canEdit = _canEdit;
    final campaignName = widget.campaign['name'] as String? ?? '';
    const sectionLabel = TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: kAccent, letterSpacing: 0.5);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      back,
      const SizedBox(height: 12),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(children: [
              parchRod(top: true),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(colors: [kParch1, kParch2, kParch3, kParch1],
                      begin: Alignment.topLeft, end: Alignment.bottomRight, stops: [0, 0.06, 0.94, 1]),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        canEdit
                            ? TextField(
                                controller: _nameCtrl,
                                onChanged: (_) => _changed(),
                                cursorColor: kInk,
                                style: serif(18, color: kInk),
                                decoration: const InputDecoration(isDense: true, border: InputBorder.none,
                                    contentPadding: EdgeInsets.zero, hintText: 'Character name'),
                              )
                            : Text(_nameCtrl.text, style: serif(18, color: kInk)),
                        const SizedBox(height: 2),
                        Text('Player Character · $campaignName',
                            style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Color(0xFF8C5A1E))),
                        if (_char!['owner_name'] != null) ...[
                          const SizedBox(height: 3),
                          Text('Played by ${_char!['owner_name']}', style: const TextStyle(fontSize: 10, color: kInkMuted)),
                        ],
                      ]),
                    ),
                    Text(_status, style: TextStyle(fontSize: 10, color: _status.startsWith('Could') ? kFail : kInkMuted)),
                  ]),
                  const SizedBox(height: 12),
                  Container(height: 1, color: kParchLine),
                  const SizedBox(height: 12),
                  _pageTabs(),
                  const SizedBox(height: 12),
                  if (widget.page == 'inventory') _inventoryPage(canEdit) else _statsPage(canEdit, sectionLabel),
                ]),
              ),
              parchRod(top: false),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _statsPage(bool canEdit, TextStyle sectionLabel) {
    final chars = _ctrls['characteristics']!;
    final derived = _ctrls['derived_stats']!;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 150, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _sectionTitle('CHARACTERISTICS', sectionLabel,
            canEdit && chars.isNotEmpty ? _editCharacteristics : null),
        const SizedBox(height: 4),
        if (chars.isEmpty) _noneDefined(),
        for (final e in chars.entries)
          parchStatBox(e.key, e.value.text.isEmpty ? '—' : e.value.text),
        const SizedBox(height: 8),
        _sectionTitle('DERIVED', sectionLabel,
            widget.isGm && derived.isNotEmpty ? _editFormulas : null),
        const SizedBox(height: 4),
        if (derived.isEmpty) _noneDefined(),
        for (final e in derived.entries)
          _formulas.containsKey(e.key)
              ? Tooltip(
                  message: _formulas[e.key]!,
                  child: parchStatBox(e.key, _derivedValue(e.key) ?? '—',
                      labelSize: 10, valueSize: 12, vPad: 3),
                )
              : parchStatField(e.key, e.value, enabled: canEdit, onChanged: (_) => _changed(),
                  labelSize: 10, valueSize: 12, vPad: 3),
      ])),
      const SizedBox(width: 16),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _sectionTitle('SKILLS', const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kAccent, letterSpacing: 0.5),
            canEdit ? _editSkills : null),
        const SizedBox(height: 4),
        if (_skills.isEmpty) _noneDefined(),
        parchTwoCol([
          for (final sk in _skills)
            Padding(padding: const EdgeInsets.only(bottom: 2), child: Row(children: [
              Container(width: 24, height: 13, alignment: Alignment.center,
                  decoration: BoxDecoration(color: kParchWashStrong, borderRadius: BorderRadius.circular(2)),
                  child: Text(
                      sk.characteristic == null
                          ? ''
                          : sk.characteristic!.substring(0, sk.characteristic!.length.clamp(0, 3)).toUpperCase(),
                      style: const TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: kAccent))),
              const SizedBox(width: 4),
              Expanded(child: Text(sk.name, style: const TextStyle(fontSize: 11, color: kInk), overflow: TextOverflow.ellipsis)),
              Text(_skillDisplay(sk), style: const TextStyle(fontSize: 10, color: kInkMuted)),
            ])),
        ]),
      ])),
    ]);
  }

  /// Stats | Inventory switch at the top of the parchment. The page lives in
  /// the URL (?sheet=) so a reload or shared link opens the same page.
  Widget _pageTabs() {
    Widget tab(String id, String label) {
      final on = widget.page == id;
      return InkWell(
        onTap: on
            ? null
            : () => context.go('/campaigns/$_cid?tab=characters&char=${widget.characterId}'
                '${id == 'stats' ? '' : '&sheet=$id'}'),
        child: Container(
          padding: const EdgeInsets.only(bottom: 4),
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: on ? kAccent : Colors.transparent, width: 2))),
          child: Text(label,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.5,
                  color: on ? kAccent : kInkMuted)),
        ),
      );
    }

    return Row(children: [
      tab('stats', 'STATS'),
      const SizedBox(width: 18),
      tab('inventory', 'INVENTORY'),
    ]);
  }

  Widget _inventoryPage(bool canEdit) {
    const head = TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: kInkMuted, letterSpacing: 0.5);
    Widget cell(TextEditingController c, {String hint = '', TextAlign align = TextAlign.left, bool bold = false}) =>
        canEdit
            ? TextField(
                controller: c,
                onChanged: (_) => _changed(),
                textAlign: align,
                cursorColor: kInk,
                style: TextStyle(fontSize: 11.5, color: kInk, fontWeight: bold ? FontWeight.w600 : FontWeight.normal),
                decoration: InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero,
                    hintText: hint, hintStyle: const TextStyle(color: kInkMuted)),
              )
            : Text(c.text, textAlign: align,
                style: TextStyle(fontSize: 11.5, color: kInk, fontWeight: bold ? FontWeight.w600 : FontWeight.normal));
    final shown = canEdit ? _items : _items.where((it) => it.name.text.trim().isNotEmpty).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (shown.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(children: [
            const SizedBox(width: 40, child: Text('QTY', style: head, textAlign: TextAlign.center)),
            const SizedBox(width: 10),
            const Expanded(flex: 2, child: Text('ITEM', style: head)),
            const SizedBox(width: 10),
            const Expanded(flex: 3, child: Text('NOTES', style: head)),
            if (canEdit) const SizedBox(width: 24),
          ]),
        ),
      for (final it in shown)
        Container(
          key: ObjectKey(it),
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(color: kParchWash, border: Border.all(color: kParchLine), borderRadius: BorderRadius.circular(4)),
          child: Row(children: [
            SizedBox(width: 34, child: cell(it.qty, hint: '1', align: TextAlign.center)),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: cell(it.name, hint: 'Item name', bold: true)),
            const SizedBox(width: 10),
            Expanded(flex: 3, child: cell(it.notes, hint: 'Notes')),
            if (canEdit)
              SizedBox(
                width: 24,
                child: InkWell(
                  onTap: () {
                    setState(() => _items.remove(it));
                    it.dispose();
                    _changed();
                  },
                  child: const Tooltip(message: 'Remove item', child: Icon(Icons.close, size: 13, color: kInkMuted)),
                ),
              ),
          ]),
        ),
      if (shown.isEmpty)
        const Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Text('Nothing carried.', style: TextStyle(fontSize: 11, color: kInkMuted)),
        ),
      if (canEdit) ...[
        const SizedBox(height: 6),
        InkWell(
          onTap: () => setState(() => _items.add(_Item('', '1', ''))),
          child: const Text('+ Add item', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kParchLink)),
        ),
      ],
    ]);
  }

  Widget _noneDefined() => const Padding(
        padding: EdgeInsets.only(bottom: 4),
        child: Text('None defined for this campaign.', style: TextStyle(fontSize: 10, color: kInkMuted)),
      );
}

// ── Notes ───────────────────────────────────────────────────────────────────

class _NotesTab extends ConsumerWidget {
  final String campaignId;
  final bool isGm;
  const _NotesTab({required this.campaignId, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignNotesProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (isGm) ...[
        PillButtonOutlined('+ New session note', () => _add(context, ref)),
        const SizedBox(height: 14),
      ],
      async.when(
        loading: () => const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (notes) {
          if (notes.isEmpty) {
            return const Text('No session notes yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(children: [
            for (final n in notes)
              InkWell(
                onTap: () => _view(context, ref, n),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(color: kCard, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(6)),
                  child: Row(children: [
                    Text('#${n['session_number']}',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kBrass)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(n['title'] as String? ?? '',
                        style: const TextStyle(fontSize: 12, color: kT100), overflow: TextOverflow.ellipsis)),
                    if (n['is_gm_only'] == true)
                      const Text('GM ONLY', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: kGmTag)),
                  ]),
                ),
              ),
          ]);
        },
      ),
    ]);
  }

  void _view(BuildContext context, WidgetRef ref, Map<String, dynamic> n) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 600),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Session #${n['session_number']} · ${n['title'] ?? ''}', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              Flexible(child: SingleChildScrollView(
                child: Text((n['content'] as String? ?? '').isEmpty ? '(no content)' : n['content'] as String,
                    style: const TextStyle(fontSize: 12, color: kT82, height: 1.5)),
              )),
              const SizedBox(height: 14),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                if (isGm)
                  PillButtonOutlined('Delete', () async {
                    await apiDelete('/campaigns/$campaignId/notes/${n['id']}');
                    ref.invalidate(campaignNotesProvider(campaignId));
                    if (ctx.mounted) Navigator.pop(ctx);
                  }),
                const SizedBox(width: 8),
                PillButton('Close', () => Navigator.pop(ctx)),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final numCtrl = TextEditingController();
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    bool gmOnly = false;
    // Prefill the next session number.
    final existing = ref.read(campaignNotesProvider(campaignId)).value ?? [];
    final maxNum = existing.fold<int>(0, (a, n) => (n['session_number'] as int? ?? 0) > a ? n['session_number'] as int : a);
    numCtrl.text = '${maxNum + 1}';

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => Dialog(
        backgroundColor: kCard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('New session note', style: serif(15, color: kT100)),
              const SizedBox(height: 12),
              Row(children: [
                SizedBox(width: 70, child: RefInput(numCtrl, hint: '#')),
                const SizedBox(width: 10),
                Expanded(child: RefInput(titleCtrl, hint: 'Session title')),
              ]),
              const SizedBox(height: 10),
              const FieldLabel('RECAP'),
              const SizedBox(height: 4),
              RefInput(bodyCtrl, hint: 'What happened this session…', maxLines: 8),
              const SizedBox(height: 8),
              InkWell(
                onTap: () => setS(() => gmOnly = !gmOnly),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(gmOnly ? Icons.check_box : Icons.check_box_outline_blank, size: 16, color: kT68),
                  const SizedBox(width: 6),
                  const Text('GM only', style: TextStyle(fontSize: 11, color: kT68)),
                ]),
              ),
              const SizedBox(height: 14),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                PillButtonOutlined('Cancel', () => Navigator.pop(ctx)),
                const SizedBox(width: 8),
                PillButton('Save', () async {
                  if (titleCtrl.text.trim().isEmpty) return;
                  await apiPost('/campaigns/$campaignId/notes', {
                    'session_number': int.tryParse(numCtrl.text.trim()) ?? (maxNum + 1),
                    'title': titleCtrl.text.trim(),
                    'content': bodyCtrl.text,
                    'is_gm_only': gmOnly,
                  });
                  ref.invalidate(campaignNotesProvider(campaignId));
                  if (ctx.mounted) Navigator.pop(ctx);
                }),
              ]),
            ]),
          ),
        ),
      )),
    );
  }
}

// ── Files ───────────────────────────────────────────────────────────────────

class _FilesTab extends ConsumerWidget {
  final String campaignId;
  final bool isGm;
  const _FilesTab({required this.campaignId, required this.isGm});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(campaignFilesProvider(campaignId));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      PillButtonOutlined('+ Upload file', () => pickAndUpload(
            context,
            url: '/campaigns/$campaignId/files',
            onDone: () => ref.invalidate(campaignFilesProvider(campaignId)),
          )),
      const SizedBox(height: 14),
      async.when(
        loading: () => const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(color: kAccent)),
        error: (e, _) => Text('$e', style: const TextStyle(fontSize: 11, color: kFail)),
        data: (files) {
          if (files.isEmpty) {
            return const Text('No files yet.', style: TextStyle(fontSize: 12, color: kT55));
          }
          return Column(children: [
            for (final f in files)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: kCard, border: Border.all(color: kBorderDim), borderRadius: BorderRadius.circular(6)),
                child: Row(children: [
                  Icon(f['is_image'] == true ? Icons.image_outlined : Icons.insert_drive_file_outlined,
                      size: 14, color: kT55),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      onTap: () => html.window.open(
                          '/api/campaigns/$campaignId/files/${f['id']}/download', '_blank'),
                      child: Text(f['filename'] as String? ?? '',
                          style: const TextStyle(fontSize: 12, color: kLink), overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  Text(_size(f['size_bytes'] as int? ?? 0),
                      style: const TextStyle(fontSize: 10, color: kT45)),
                  if (isGm) ...[
                    const SizedBox(width: 10),
                    InkWell(
                      onTap: () async {
                        await apiDelete('/campaigns/$campaignId/files/${f['id']}');
                        ref.invalidate(campaignFilesProvider(campaignId));
                      },
                      child: const Icon(Icons.close, size: 14, color: kT45),
                    ),
                  ],
                ]),
              ),
          ]);
        },
      ),
    ]);
  }

  static String _size(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}

String _detail(String body) {
  try {
    final m = jsonDecode(body);
    if (m is Map && m['detail'] is String) return m['detail'] as String;
  } catch (_) {}
  return 'Something went wrong.';
}
