import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../ai/ai_assistant_screen.dart';
import '../ai/tournament_form_card.dart';
import '../../core/komnivo_theme.dart';
import '../../core/komnivo_repository.dart';
import '../../core/ui.dart';
import 'event_operations_screen.dart';

class OrganizerScreen extends StatefulWidget {
  const OrganizerScreen({super.key, required this.preview, this.onBack});
  final bool preview;
  final VoidCallback? onBack;
  @override
  State<OrganizerScreen> createState() => _OrganizerScreenState();
}

class _OrganizerScreenState extends State<OrganizerScreen> {
  final String _status = 'Create and manage tournament drafts from the structured organiser workflow.';
  Future<List<Map<String, dynamic>>>? _eventsFuture;
  late final Future<bool> _canCreateTournamentFuture;

  @override
  void initState() {
    super.initState();
    _canCreateTournamentFuture = _canCreateTournaments();
    if (!widget.preview) _eventsFuture = _loadEvents();
  }

  Future<bool> _canCreateTournaments() async {
    if (widget.preview || Supabase.instance.client.auth.currentUser == null) {
      return false;
    }
    try {
      final rows = await Supabase.instance.client
          .from('communities')
          .select('id')
          .limit(100);
      final ids = List<Map<String, dynamic>>.from(rows)
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty);
      for (final id in ids) {
        if (await KomnivoRepository.instance.hasPermission(
          permissionKey: 'community.manage_structure',
          scopeType: 'community',
          scopeId: id,
        )) {
          return true;
        }
      }
    } catch (_) {
      // A failed permission check must not expose tournament-creation actions.
    }
    return false;
  }

  Future<List<Map<String, dynamic>>> _loadEvents() async {
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser!.id;
    final scopes = await client.from('event_staff_assignments')
        .select('event_id').eq('user_id', userId);
    final owned = await client.from('events').select('id').eq('organizer_id', userId);
    final eventIds = <String>{
      ...List<Map<String, dynamic>>.from(owned).map((row) => row['id'].toString()),
      ...List<Map<String, dynamic>>.from(scopes).map((row) => row['event_id'].toString()),
    };
    if (eventIds.isEmpty) return <Map<String, dynamic>>[];
    final rows = await client.from('events').select('*, games(name,code), communities(id,name)')
        .inFilter('id', eventIds.toList())
        .order('created_at', ascending: false).limit(30);
    final events = List<Map<String, dynamic>>.from(rows);
    final manageChecks = await Future.wait(events.map((event) async {
      try {
        return await KomnivoRepository.instance.hasPermission(
          permissionKey: 'event.manage',
          scopeType: 'event',
          scopeId: event['id'].toString(),
        );
      } catch (_) {
        return false;
      }
    }));
    for (var index = 0; index < events.length; index++) {
      events[index]['_can_manage_event'] = manageChecks[index];
    }
    return events;
  }

  void _reloadEvents() => setState(() => _eventsFuture = _loadEvents());

  Future<void> _openOrganizerAI() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const AiAssistantScreen(mode: 'organizer')),
    );
    if (mounted) _reloadEvents();
  }


  Future<void> _openEventAI(Map<String, dynamic> event) async {
    final eventId = event['id']?.toString();
    final communityId = event['community_id']?.toString();
    String? linkedConversationId;
    if (event['status']?.toString() == 'draft' && eventId != null) {
      try {
        final proposals = await Supabase.instance.client
            .from('tournament_proposals')
            .select('conversation_id')
            .eq('event_id', eventId)
            .order('created_at', ascending: false)
            .limit(1);
        if (proposals.isNotEmpty) {
          linkedConversationId = proposals.first['conversation_id']?.toString();
        }
      } catch (_) {
        // Fall back to an event-scoped AI conversation for older drafts.
      }
    }

    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => AiAssistantScreen(
        mode: 'organizer',
        communityId: communityId,
        eventId: linkedConversationId == null ? eventId : null,
        initialConversationId: linkedConversationId,
      )),
    );
    if (mounted) _reloadEvents();
  }

  Future<void> _editTournament(Map<String, dynamic> event) async {
    final community = event['communities'] is Map
        ? Map<String, dynamic>.from(event['communities'] as Map)
        : <String, dynamic>{};
    final communityId = event['community_id']?.toString();
    if (communityId == null || communityId.isEmpty) {
      showMessage(context, 'This tournament is not linked to a community and cannot be edited here.');
      return;
    }
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => TournamentFormScreen(
          communities: [{
            'id': communityId,
            'name': community['name']?.toString() ?? 'Community',
          }],
          initialCommunityId: communityId,
          event: event,
        ),
      ),
    );
    if (mounted && result == true) _reloadEvents();
  }

  @override
  void dispose() { super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 560;
    return Scaffold(
      backgroundColor: KomnivoTheme.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1080),
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 24,
            vertical: compact ? 16 : 22,
          ),
          children: [
      SectionTitle('Organiser workspace', subtitle: 'Event operations, approvals and moderation', trailing: widget.onBack == null ? null : IconButton(onPressed: widget.onBack, icon: const Icon(Icons.close))),
      const SizedBox(height: 16),
      if (widget.preview) const PreviewBanner(),
      if (MediaQuery.sizeOf(context).width > 760)
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 2.2,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          children: const [
            _DeskStat(icon: Icons.event_available, label: 'Event setup', value: 'Ready'),
            _DeskStat(icon: Icons.fact_check_outlined, label: 'Result review', value: 'Human approval'),
            _DeskStat(icon: Icons.history, label: 'Audit trail', value: 'Enabled'),
          ],
        )
      else
        const Row(
          // The row lives inside a vertical ListView, whose height is unbounded.
          // Stretching on its vertical cross-axis requests an infinite height
          // and causes Flutter Web to fail during mobile layout.
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _DeskStat(
                icon: Icons.event_available,
                label: 'Event setup',
                value: 'Ready',
                compact: true,
              ),
            ),
            SizedBox(width: 8),
            Expanded(
              child: _DeskStat(
                icon: Icons.fact_check_outlined,
                label: 'Result review',
                value: 'Human approval',
                compact: true,
              ),
            ),
            SizedBox(width: 8),
            Expanded(
              child: _DeskStat(
                icon: Icons.history,
                label: 'Audit trail',
                value: 'Enabled',
                compact: true,
              ),
            ),
          ],
        ),
      const SizedBox(height: 18),
      FutureBuilder<bool>(
        future: _canCreateTournamentFuture,
        builder: (context, permissionSnapshot) {
          if (permissionSnapshot.data != true) return const SizedBox.shrink();
          return Container(
            padding: EdgeInsets.all(compact ? 14 : 18),
            decoration: BoxDecoration(
              color: KomnivoTheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: KomnivoTheme.line),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Structured tournament setup', style: TextStyle(fontSize: compact ? 16 : 18, fontWeight: FontWeight.w900, color: Colors.white)),
              const SizedBox(height: 7),
              const Text(
                'Use Organizer AI for contextual data assistance, then create a tournament with the dedicated form and explicit draft approval.',
                style: TextStyle(color: KomnivoTheme.muted, fontSize: 12, height: 1.35),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: widget.preview ? null : _openOrganizerAI,
                  icon: const Icon(Icons.auto_awesome),
                  style: FilledButton.styleFrom(
                    minimumSize: Size.fromHeight(compact ? 42 : 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    textStyle: TextStyle(fontSize: compact ? 13 : 14, fontWeight: FontWeight.w700),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  label: const Text('Open Organizer AI'),
                ),
              ),
              const SizedBox(height: 8),
              Text(_status, style: const TextStyle(color: KomnivoTheme.muted, fontSize: 11)),
            ]),
          );
        },
      ),
      const SizedBox(height: 22),
      SectionTitle('Your events', subtitle: 'Registrations, matches, rooms and verified results', trailing: IconButton(onPressed: widget.preview ? null : _reloadEvents, icon: const Icon(Icons.refresh))),
      const SizedBox(height: 10),
      if (widget.preview)
        const _EventPreviewRow()
      else
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _eventsFuture,
          builder: (context, snapshot) {
            final events = snapshot.data ?? [];
            if (snapshot.connectionState == ConnectionState.waiting) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
            if (events.isEmpty) return const EmptyState(title: 'No events created', message: 'Publish your first event above to open its complete operations desk.');
            return Column(children: events.map((event) => Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(color: KomnivoTheme.surface, borderRadius: BorderRadius.circular(17), border: Border.all(color: KomnivoTheme.line)),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compactCard = constraints.maxWidth < 560;
                  final actions = Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    children: [
                      if (event['_can_manage_event'] == true &&
                          event['status']?.toString() == 'draft' &&
                          event['community_id'] != null)
                        IconButton(
                          visualDensity: compactCard ? VisualDensity.compact : VisualDensity.standard,
                          padding: EdgeInsets.all(compactCard ? 6 : 8),
                          constraints: BoxConstraints(
                            minWidth: compactCard ? 36 : 48,
                            minHeight: compactCard ? 36 : 48,
                          ),
                          iconSize: compactCard ? 19 : 24,
                          tooltip: 'Edit tournament configuration',
                          onPressed: widget.preview ? null : () => _editTournament(event),
                          icon: const Icon(Icons.edit_outlined, color: KomnivoTheme.cyan),
                        ),
                      if (event['_can_manage_event'] == true)
                        IconButton(
                          visualDensity: compactCard ? VisualDensity.compact : VisualDensity.standard,
                          padding: EdgeInsets.all(compactCard ? 6 : 8),
                          constraints: BoxConstraints(
                            minWidth: compactCard ? 36 : 48,
                            minHeight: compactCard ? 36 : 48,
                          ),
                          iconSize: compactCard ? 19 : 24,
                          tooltip: 'Ask Organizer AI',
                          onPressed: widget.preview ? null : () => _openEventAI(event),
                          icon: const Icon(Icons.auto_awesome, color: KomnivoTheme.accent),
                        ),
                      IconButton(
                        visualDensity: compactCard ? VisualDensity.compact : VisualDensity.standard,
                        padding: EdgeInsets.all(compactCard ? 6 : 8),
                        constraints: BoxConstraints(
                          minWidth: compactCard ? 36 : 48,
                          minHeight: compactCard ? 36 : 48,
                        ),
                        iconSize: compactCard ? 19 : 24,
                        tooltip: 'Open event operations',
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => EventOperationsScreen(event: event)),
                        ),
                        icon: const Icon(Icons.open_in_new, color: KomnivoTheme.cyan),
                      ),
                    ],
                  );
                  final eventDetails = Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          event['name']?.toString() ?? 'Event',
                          maxLines: compactCard ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compactCard ? 16 : 18,
                            fontWeight: FontWeight.w900,
                            height: 1.2,
                            decoration: TextDecoration.none,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${event['status']} · ${event['capacity']} slots · ${event['starts_at']}',
                          maxLines: compactCard ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: KomnivoTheme.muted, fontSize: 10.5, height: 1.3, decoration: TextDecoration.none),
                        ),
                      ],
                    ),
                  );
                  final eventIdentity = Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: compactCard ? 38 : 42,
                        height: compactCard ? 38 : 42,
                        decoration: BoxDecoration(
                          color: const Color(0xFF282348),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: const Icon(Icons.emoji_events, color: KomnivoTheme.accent),
                      ),
                      const SizedBox(width: 12),
                      eventDetails,
                    ],
                  );
                  return compactCard
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            eventIdentity,
                            const SizedBox(height: 6),
                            Align(alignment: Alignment.centerRight, child: actions),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(child: eventIdentity),
                            const SizedBox(width: 8),
                            actions,
                          ],
                        );
                },
              ),
            )).toList());
          },
        ),
      const SizedBox(height: 18),
      const Text('Platform operations', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
      const SizedBox(height: 10),
      const _ModuleRow(icon: Icons.people_alt_outlined, title: 'Registration & roster control', detail: 'Approvals, waitlists, check-in and roster locks'),
      const _ModuleRow(icon: Icons.account_tree_outlined, title: 'Groups, rounds & schedules', detail: 'Tournament structure and match allocation'),
      const _ModuleRow(icon: Icons.meeting_room_outlined, title: 'Room access', detail: 'Time and eligibility-controlled room details'),
      const _ModuleRow(icon: Icons.fact_check_outlined, title: 'Evidence and disputes', detail: 'Review OCR candidates, evidence and opponent confirmation'),
      const _ModuleRow(icon: Icons.leaderboard_outlined, title: 'Scoring and qualification', detail: 'Deterministic points, tie-breakers and standings'),
          ],
        ),
          ),
        ),
      ),
    );
  }
}

class _EventPreviewRow extends StatelessWidget {
  const _EventPreviewRow();
  @override
  Widget build(BuildContext context) => const _ModuleRow(
    icon: Icons.emoji_events_outlined,
    title: 'KOMNIVO Open Series',
    detail: 'Preview event operations — connect Supabase to manage real registrations and matches.',
  );
}

class _DeskStat extends StatelessWidget {
  const _DeskStat({
    required this.icon,
    required this.label,
    required this.value,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool compact;

  @override
  Widget build(BuildContext context) => Container(
    constraints: BoxConstraints(minHeight: compact ? 112 : 64),
    padding: EdgeInsets.all(compact ? 10 : 14),
    decoration: BoxDecoration(
      color: KomnivoTheme.surface,
      borderRadius: BorderRadius.circular(compact ? 15 : 17),
      border: Border.all(color: KomnivoTheme.line),
    ),
    child: compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: KomnivoTheme.cyan.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: KomnivoTheme.cyan, size: 17),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: KomnivoTheme.muted,
                  fontSize: 10,
                  height: 1.2,
                  decoration: TextDecoration.none,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          )
        : Row(
            children: [
              Icon(icon, color: KomnivoTheme.cyan),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: KomnivoTheme.muted,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      value,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
  );
}

class _ModuleRow extends StatelessWidget {
  const _ModuleRow({required this.icon, required this.title, required this.detail});
  final IconData icon; final String title, detail;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 9), padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: KomnivoTheme.surface, borderRadius: BorderRadius.circular(15), border: Border.all(color: KomnivoTheme.line)),
    child: Row(children: [Icon(icon, color: KomnivoTheme.accent), const SizedBox(width: 12), Expanded(child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 3),
        Text(detail, style: const TextStyle(color: KomnivoTheme.muted, fontSize: 11, height: 1.25)),
      ],
    ))]),
  );
}
