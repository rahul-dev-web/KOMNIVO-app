import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../ai/ai_assistant_screen.dart';
import '../ai/tournament_form_card.dart';
import '../community/role_management_screen.dart';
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
  Future<List<Map<String, dynamic>>>? _eventsFuture;
  Future<_OrganizerOverviewStats>? _overviewFuture;
  late final Future<bool> _canCreateTournamentFuture;

  @override
  void initState() {
    super.initState();
    _canCreateTournamentFuture = _canCreateTournaments();
    if (!widget.preview) {
      _eventsFuture = _loadEvents();
      _overviewFuture = _eventsFuture!.then(_loadOverviewStats);
    }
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
    final userId = client.auth.currentUser?.id;
    if (userId == null) return <Map<String, dynamic>>[];

    final scopes = await client
        .from('event_staff_assignments')
        .select('event_id,scope_type,stage_id,group_id,match_id')
        .eq('user_id', userId)
        .limit(500);
    final owned = await client
        .from('events')
        .select('id')
        .eq('organizer_id', userId)
        .limit(200);

    final assignedRows = List<Map<String, dynamic>>.from(scopes);
    final eventIds = <String>{
      ...List<Map<String, dynamic>>.from(owned)
          .map((row) => row['id']?.toString() ?? ''),
      ...assignedRows.map((row) => row['event_id']?.toString() ?? ''),
    }..removeWhere((id) => id.isEmpty);
    if (eventIds.isEmpty) return <Map<String, dynamic>>[];

    final rows = await client
        .from('events')
        .select('*, games(name,code), communities(id,name)')
        .inFilter('id', eventIds.toList())
        .order('created_at', ascending: false)
        .limit(100);
    final events = List<Map<String, dynamic>>.from(rows);

    const eventPermissionKeys = [
      'event.manage',
      'event.registrations.manage',
      'event.matches.operate',
      'event.results.review',
      'event.disputes.review',
      'event.staff.assign',
    ];
    const matchPermissionKeys = [
      'match.operate',
      'match.credentials.release',
      'match.results.review',
      'match.disputes.review',
    ];

    for (final event in events) {
      final eventId = event['id'].toString();
      final eventValues = await Future.wait(eventPermissionKeys.map((key) async {
        try {
          return await KomnivoRepository.instance.hasPermission(
            permissionKey: key,
            scopeType: 'event',
            scopeId: eventId,
          );
        } catch (_) {
          return false;
        }
      }));
      final eventPermissions = Map<String, bool>.fromIterables(
        eventPermissionKeys,
        eventValues,
      );

      final assignedMatchIds = assignedRows
          .where((row) =>
              row['event_id']?.toString() == eventId &&
              row['scope_type']?.toString() == 'match')
          .map((row) => row['match_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();

      var matchCanOperate = false;
      var matchCanReviewResults = false;
      for (final matchId in assignedMatchIds) {
        final values = await Future.wait(matchPermissionKeys.map((key) async {
          try {
            return await KomnivoRepository.instance.hasPermission(
              permissionKey: key,
              scopeType: 'match',
              scopeId: matchId,
            );
          } catch (_) {
            return false;
          }
        }));
        final matchPermissions = Map<String, bool>.fromIterables(
          matchPermissionKeys,
          values,
        );
        matchCanOperate = matchCanOperate ||
            matchPermissions['match.operate'] == true ||
            matchPermissions['match.credentials.release'] == true;
        matchCanReviewResults = matchCanReviewResults ||
            matchPermissions['match.results.review'] == true ||
            matchPermissions['match.disputes.review'] == true;
      }

      final scopeRows = assignedRows.where(
        (row) => row['event_id']?.toString() == eventId,
      );
      var canManageScopedStructure = false;
      for (final scope in scopeRows) {
        final scopeType = scope['scope_type']?.toString();
        final scopeId = switch (scopeType) {
          'stage' => scope['stage_id']?.toString() ?? '',
          'group' => scope['group_id']?.toString() ?? '',
          _ => '',
        };
        if (scopeId.isEmpty) continue;
        final permissionKey = scopeType == 'stage' ? 'stage.manage' : 'group.manage';
        try {
          canManageScopedStructure = await KomnivoRepository.instance.hasPermission(
            permissionKey: permissionKey,
            scopeType: scopeType!,
            scopeId: scopeId,
          );
        } catch (_) {
          canManageScopedStructure = false;
        }
        if (canManageScopedStructure) break;
      }

      event['_can_manage_event'] = eventPermissions['event.manage'] == true;
      event['_can_manage_registrations'] =
          eventPermissions['event.registrations.manage'] == true;
      event['_can_operate_matches'] =
          eventPermissions['event.matches.operate'] == true ||
          matchCanOperate ||
          canManageScopedStructure;
      event['_can_review_results'] =
          eventPermissions['event.results.review'] == true ||
          eventPermissions['event.disputes.review'] == true ||
          matchCanReviewResults;
      event['_can_assign_staff'] =
          eventPermissions['event.staff.assign'] == true;
      event['_can_open_operations'] =
          event['_can_manage_event'] == true ||
          event['_can_manage_registrations'] == true ||
          event['_can_operate_matches'] == true ||
          event['_can_review_results'] == true ||
          event['_can_assign_staff'] == true;
      event['_assigned_match_ids'] = assignedMatchIds.toList();
    }
    return events;
  }

  Future<_OrganizerOverviewStats> _loadOverviewStats(
    List<Map<String, dynamic>> events,
  ) async {
    final activeEvents = events.where((event) {
      final status = event['status']?.toString();
      return status == 'published' ||
          status == 'registration_open' ||
          status == 'registration_closed' ||
          status == 'live';
    }).length;

    final registrationEventIds = events
        .where((event) => event['_can_manage_registrations'] == true)
        .map((event) => event['id'].toString())
        .toList();
    int? pendingApprovals;
    try {
      if (registrationEventIds.isEmpty) {
        pendingApprovals = 0;
      } else {
        final rows = await Supabase.instance.client
            .from('event_registrations')
            .select('id')
            .inFilter('event_id', registrationEventIds)
            .inFilter('status', ['pending', 'waitlisted']);
        pendingApprovals = rows.length;
      }
    } catch (_) {
      pendingApprovals = null;
    }

    final manageableEventIds = events
        .where((event) =>
            event['_can_manage_event'] == true ||
            event['_can_operate_matches'] == true)
        .map((event) => event['id'].toString())
        .toList();
    final scopedMatchIds = events
        .expand((event) =>
            (event['_assigned_match_ids'] as List? ?? const <String>[]))
        .map((id) => id.toString())
        .toSet()
        .toList();
    int? upcomingMatches;
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      final upcomingRows = <Map<String, dynamic>>[];
      if (manageableEventIds.isNotEmpty) {
        final rows = await Supabase.instance.client
            .from('matches')
            .select('id,starts_at,status')
            .inFilter('event_id', manageableEventIds)
            .gte('starts_at', now)
            .order('starts_at');
        upcomingRows.addAll(List<Map<String, dynamic>>.from(rows));
      }
      if (scopedMatchIds.isNotEmpty) {
        final rows = await Supabase.instance.client
            .from('matches')
            .select('id,starts_at,status')
            .inFilter('id', scopedMatchIds)
            .gte('starts_at', now)
            .order('starts_at');
        upcomingRows.addAll(List<Map<String, dynamic>>.from(rows));
      }
      upcomingMatches = upcomingRows
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .length;
    } catch (_) {
      upcomingMatches = null;
    }

    return _OrganizerOverviewStats(
      activeEvents: activeEvents,
      pendingApprovals: pendingApprovals,
      upcomingMatches: upcomingMatches,
    );
  }

  void _reloadEvents() {
    setState(() {
      _eventsFuture = _loadEvents();
      _overviewFuture = _eventsFuture!.then(_loadOverviewStats);
    });
  }

  Future<Map<String, dynamic>?> _chooseEventForModule(
    String title,
    List<Map<String, dynamic>> eligibleEvents,
  ) async {
    if (eligibleEvents.isEmpty) return null;
    if (eligibleEvents.length == 1) return eligibleEvents.single;
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      backgroundColor: KomnivoTheme.surface,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 10),
            ...eligibleEvents.map((event) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.emoji_events_outlined,
                    color: KomnivoTheme.accent,
                  ),
                  title: Text(event['name']?.toString() ?? 'Tournament'),
                  subtitle: Text(
                    '${event['status'] ?? 'Event'} · ${event['starts_at'] ?? 'Schedule pending'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.of(sheetContext).pop(event),
                )),
          ],
        ),
      ),
    );
  }

  Future<void> _openOperationsModule(
    String title,
    List<Map<String, dynamic>> Function(List<Map<String, dynamic>>) filter, {
    OrganizerOperationsSection? section,
    bool staffManagement = false,
  }) async {
    final allEvents = await _eventsFuture;
    if (!mounted || allEvents == null) return;
    final eligibleEvents = filter(allEvents);
    final event = await _chooseEventForModule(title, eligibleEvents);
    if (!mounted) return;
    if (event == null) {
      showMessage(context, 'No assigned tournament grants access to $title.');
      return;
    }
    final route = staffManagement
        ? MaterialPageRoute<void>(
            builder: (_) => EventStaffManagementScreen(
              eventId: event['id'].toString(),
              eventName: event['name']?.toString() ?? 'Event',
            ),
          )
        : MaterialPageRoute<void>(
            builder: (_) => EventOperationsScreen(
              event: event,
              initialSection: section,
            ),
          );
    await Navigator.push<void>(context, route);
    if (mounted) _reloadEvents();
  }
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
    final spacing = compact ? 12.0 : 16.0;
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
                SectionTitle(
                  'Organizer Desk',
                  subtitle: 'Your events, tournament operations and review queues',
                  trailing: widget.onBack == null
                      ? null
                      : IconButton(
                          tooltip: 'Close Organizer Desk',
                          onPressed: widget.onBack,
                          icon: const Icon(Icons.close),
                        ),
                ),
                if (widget.preview) ...[
                  const SizedBox(height: 12),
                  const PreviewBanner(),
                ],
                SizedBox(height: spacing),
                SectionTitle(
                  'Overview',
                  subtitle: 'Live workload for tournaments you own or are assigned to',
                ),
                const SizedBox(height: 10),
                if (widget.preview)
                  const _OrganizerOverviewCards.unavailable()
                else
                  FutureBuilder<_OrganizerOverviewStats>(
                    future: _overviewFuture,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const _OrganizerOverviewCards.loading();
                      }
                      if (snapshot.hasError || snapshot.data == null) {
                        return const _OrganizerOverviewCards.unavailable();
                      }
                      return _OrganizerOverviewCards(stats: snapshot.data!);
                    },
                  ),
                SizedBox(height: spacing + 4),
                SectionTitle(
                  'My Tournaments',
                  subtitle: 'Created and assigned tournaments',
                  trailing: IconButton(
                    tooltip: 'Refresh tournaments',
                    onPressed: widget.preview ? null : _reloadEvents,
                    icon: const Icon(Icons.refresh),
                  ),
                ),
                const SizedBox(height: 10),
                if (widget.preview)
                  const _EventPreviewRow()
                else
                  FutureBuilder<List<Map<String, dynamic>>>(
                    future: _eventsFuture,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      if (snapshot.hasError) {
                        return _DashboardMessage(
                          icon: Icons.cloud_off_outlined,
                          title: 'Could not load your tournaments',
                          message: 'Check your connection and try again. Permission errors will not be converted into an empty event list.',
                          actionLabel: 'Retry',
                          onPressed: _reloadEvents,
                        );
                      }
                      final events = snapshot.data ?? const <Map<String, dynamic>>[];
                      if (events.isEmpty) {
                        return FutureBuilder<bool>(
                          future: _canCreateTournamentFuture,
                          builder: (context, permissionSnapshot) {
                            final canCreate = permissionSnapshot.data == true;
                            return _DashboardMessage(
                              icon: Icons.emoji_events_outlined,
                              title: 'No tournaments assigned yet',
                              message: canCreate
                                  ? 'Create a tournament draft with Organizer AI. Tournaments you own or are assigned to will appear here.'
                                  : 'When an organiser assigns you to a tournament, it will appear here.',
                              actionLabel: canCreate ? 'Open Organizer AI' : null,
                              onPressed: canCreate ? _openOrganizerAI : null,
                            );
                          },
                        );
                      }
                      return Column(
                        children: events.map((event) => _buildEventCard(event, compact)).toList(),
                      );
                    },
                  ),
                SizedBox(height: spacing + 4),
                SectionTitle(
                  'Workspace Modules',
                  subtitle: 'Open the correct event queue with your server-resolved permissions',
                ),
                const SizedBox(height: 10),
                if (widget.preview)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final columns = constraints.maxWidth >= 760
                          ? 3
                          : constraints.maxWidth >= 480
                              ? 2
                              : 1;
                      return GridView.count(
                        crossAxisCount: columns,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        childAspectRatio: columns == 1 ? 3.25 : 1.9,
                        children: const [
                          _OrganizerModuleCard(
                            title: 'Registration',
                            subtitle: 'Real and isolated test-registration queues',
                            icon: Icons.how_to_reg_outlined,
                            enabled: false,
                          ),
                          _OrganizerModuleCard(
                            title: 'Match Operations',
                            subtitle: 'Groups, matches, check-in and room status',
                            icon: Icons.sports_esports_outlined,
                            enabled: false,
                          ),
                          _OrganizerModuleCard(
                            title: 'Results & Evidence',
                            subtitle: 'OCR candidates, disputes and approvals',
                            icon: Icons.fact_check_outlined,
                            enabled: false,
                          ),
                          _OrganizerModuleCard(
                            title: 'Staff Management',
                            subtitle: 'Event staff and scoped assignments',
                            icon: Icons.badge_outlined,
                            enabled: false,
                          ),
                          _OrganizerModuleCard(
                            title: 'Organizer AI',
                            subtitle: 'Plan tournaments and prepare structured drafts',
                            icon: Icons.auto_awesome_outlined,
                            enabled: false,
                          ),
                        ],
                      );
                    },
                  )
                else
                  FutureBuilder<List<Map<String, dynamic>>>(
                    future: _eventsFuture,
                    builder: (context, snapshot) {
                      if (!snapshot.hasData || snapshot.hasError) {
                        return const _DashboardMessage(
                          icon: Icons.shield_outlined,
                          title: 'Modules unavailable',
                          message: 'Load your assigned tournaments before opening operational modules.',
                        );
                      }
                      final events = snapshot.data!;
                      final canRegister = events.any(
                        (event) => event['_can_manage_registrations'] == true,
                      );
                      final canOperateMatches = events.any(
                        (event) => event['_can_operate_matches'] == true,
                      );
                      final canReviewResults = events.any(
                        (event) => event['_can_review_results'] == true,
                      );
                      final canManageStaff = events.any(
                        (event) => event['_can_assign_staff'] == true,
                      );
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = constraints.maxWidth >= 760
                              ? 3
                              : constraints.maxWidth >= 480
                                  ? 2
                                  : 1;
                          return GridView.count(
                            crossAxisCount: columns,
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                            childAspectRatio: columns == 1 ? 3.25 : 1.9,
                            children: [
                              _OrganizerModuleCard(
                                title: 'Registration',
                                subtitle: 'Real and isolated test-registration queues',
                                icon: Icons.how_to_reg_outlined,
                                enabled: canRegister,
                                onTap: canRegister
                                    ? () => _openOperationsModule(
                                          'Choose tournament · Registration',
                                          (items) => items
                                              .where((event) => event['_can_manage_registrations'] == true)
                                              .toList(),
                                          section: OrganizerOperationsSection.registration,
                                        )
                                    : null,
                              ),
                              _OrganizerModuleCard(
                                title: 'Match Operations',
                                subtitle: 'Groups, matches, check-in and room status',
                                icon: Icons.sports_esports_outlined,
                                enabled: canOperateMatches,
                                onTap: canOperateMatches
                                    ? () => _openOperationsModule(
                                          'Choose tournament · Match Operations',
                                          (items) => items
                                              .where((event) => event['_can_operate_matches'] == true)
                                              .toList(),
                                          section: OrganizerOperationsSection.matchOperations,
                                        )
                                    : null,
                              ),
                              _OrganizerModuleCard(
                                title: 'Results & Evidence',
                                subtitle: 'OCR candidates, disputes and approvals',
                                icon: Icons.fact_check_outlined,
                                enabled: canReviewResults,
                                onTap: canReviewResults
                                    ? () => _openOperationsModule(
                                          'Choose tournament · Results & Evidence',
                                          (items) => items
                                              .where((event) => event['_can_review_results'] == true)
                                              .toList(),
                                          section: OrganizerOperationsSection.resultsEvidence,
                                        )
                                    : null,
                              ),
                              _OrganizerModuleCard(
                                title: 'Staff Management',
                                subtitle: 'Event staff and scoped assignments',
                                icon: Icons.badge_outlined,
                                enabled: canManageStaff,
                                onTap: canManageStaff
                                    ? () => _openOperationsModule(
                                          'Choose tournament · Staff Management',
                                          (items) => items
                                              .where((event) => event['_can_assign_staff'] == true)
                                              .toList(),
                                          staffManagement: true,
                                        )
                                    : null,
                              ),
                              FutureBuilder<bool>(
                                future: _canCreateTournamentFuture,
                                builder: (context, permissionSnapshot) {
                                  final canUseOrganizerAi =
                                      permissionSnapshot.data == true ||
                                      events.any((event) =>
                                          event['_can_manage_event'] == true);
                                  return _OrganizerModuleCard(
                                    title: 'Organizer AI',
                                    subtitle: 'Plan tournaments and prepare structured drafts',
                                    icon: Icons.auto_awesome_outlined,
                                    enabled: canUseOrganizerAi,
                                    onTap: canUseOrganizerAi ? _openOrganizerAI : null,
                                  );
                                },
                              ),
                            ],
                          );
                        },
                      );
                    },
                  ),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEventCard(Map<String, dynamic> event, bool compact) {
    final canManage = event['_can_manage_event'] == true;
    final canOpenOperations = event['_can_open_operations'] == true;
    final actions = Wrap(
      spacing: 2,
      runSpacing: 2,
      children: [
        if (canManage &&
            event['status']?.toString() == 'draft' &&
            event['community_id'] != null)
          IconButton(
            visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
            padding: EdgeInsets.all(compact ? 6 : 8),
            constraints: BoxConstraints(
              minWidth: compact ? 36 : 48,
              minHeight: compact ? 36 : 48,
            ),
            iconSize: compact ? 19 : 24,
            tooltip: 'Edit tournament configuration',
            onPressed: widget.preview ? null : () => _editTournament(event),
            icon: const Icon(Icons.edit_outlined, color: KomnivoTheme.cyan),
          ),
        if (canManage)
          IconButton(
            visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
            padding: EdgeInsets.all(compact ? 6 : 8),
            constraints: BoxConstraints(
              minWidth: compact ? 36 : 48,
              minHeight: compact ? 36 : 48,
            ),
            iconSize: compact ? 19 : 24,
            tooltip: 'Ask Organizer AI',
            onPressed: widget.preview ? null : () => _openEventAI(event),
            icon: const Icon(Icons.auto_awesome, color: KomnivoTheme.accent),
          ),
        if (canOpenOperations)
          IconButton(
            visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
            padding: EdgeInsets.all(compact ? 6 : 8),
            constraints: BoxConstraints(
              minWidth: compact ? 36 : 48,
              minHeight: compact ? 36 : 48,
            ),
            iconSize: compact ? 19 : 24,
            tooltip: 'Open event operations',
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute<void>(
                builder: (_) => EventOperationsScreen(event: event),
              ),
            ).then((_) {
              if (mounted) _reloadEvents();
            }),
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
            maxLines: compact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white,
              fontSize: compact ? 16 : 18,
              fontWeight: FontWeight.w900,
              height: 1.2,
              decoration: TextDecoration.none,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${event['status'] ?? 'Status unavailable'} · ${event['capacity'] ?? '—'} slots · ${event['starts_at'] ?? 'Schedule pending'}',
            maxLines: compact ? 3 : 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: KomnivoTheme.muted,
              fontSize: 10.5,
              height: 1.3,
              decoration: TextDecoration.none,
            ),
          ),
        ],
      ),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: KomnivoTheme.surface,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: KomnivoTheme.line),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compactCard = constraints.maxWidth < 560;
          return compactCard
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: const Color(0xFF282348),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: const Icon(
                            Icons.emoji_events,
                            color: KomnivoTheme.accent,
                          ),
                        ),
                        const SizedBox(width: 12),
                        eventDetails,
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(alignment: Alignment.centerRight, child: actions),
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: const Color(0xFF282348),
                              borderRadius: BorderRadius.circular(13),
                            ),
                            child: const Icon(
                              Icons.emoji_events,
                              color: KomnivoTheme.accent,
                            ),
                          ),
                          const SizedBox(width: 12),
                          eventDetails,
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    actions,
                  ],
                );
        },
      ),
    );
  }
}

class _OrganizerOverviewStats {
  const _OrganizerOverviewStats({
    required this.activeEvents,
    required this.pendingApprovals,
    required this.upcomingMatches,
  });

  final int activeEvents;
  final int? pendingApprovals;
  final int? upcomingMatches;
}

class _OrganizerOverviewCards extends StatelessWidget {
  const _OrganizerOverviewCards({required this.stats});
  const _OrganizerOverviewCards.loading() : stats = null;
  const _OrganizerOverviewCards.unavailable() : stats = null;

  final _OrganizerOverviewStats? stats;

  @override
  Widget build(BuildContext context) {
    final values = stats;
    if (values == null) {
      return const Row(
        children: [
          Expanded(child: _OrganizerMetricCard(label: 'Active events', value: '—', icon: Icons.event_available_outlined)),
          SizedBox(width: 8),
          Expanded(child: _OrganizerMetricCard(label: 'Pending approvals', value: '—', icon: Icons.fact_check_outlined)),
          SizedBox(width: 8),
          Expanded(child: _OrganizerMetricCard(label: 'Upcoming matches', value: '—', icon: Icons.sports_esports_outlined)),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _OrganizerMetricCard(
          label: 'Active events',
          value: values.activeEvents.toString(),
          icon: Icons.event_available_outlined,
        )),
        const SizedBox(width: 8),
        Expanded(child: _OrganizerMetricCard(
          label: 'Pending approvals',
          value: values.pendingApprovals?.toString() ?? '—',
          icon: Icons.fact_check_outlined,
        )),
        const SizedBox(width: 8),
        Expanded(child: _OrganizerMetricCard(
          label: 'Upcoming matches',
          value: values.upcomingMatches?.toString() ?? '—',
          icon: Icons.sports_esports_outlined,
        )),
      ],
    );
  }
}

class _OrganizerMetricCard extends StatelessWidget {
  const _OrganizerMetricCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 560;
    return Container(
      constraints: BoxConstraints(minHeight: compact ? 96 : 110),
      padding: EdgeInsets.all(compact ? 10 : 14),
      decoration: BoxDecoration(
        color: KomnivoTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: KomnivoTheme.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: KomnivoTheme.cyan, size: compact ? 18 : 20),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              color: Colors.white,
              fontSize: compact ? 20 : 24,
              fontWeight: FontWeight.w900,
              height: 1,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: KomnivoTheme.muted,
              fontSize: compact ? 10 : 11,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

class _OrganizerModuleCard extends StatelessWidget {
  const _OrganizerModuleCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.enabled,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: KomnivoTheme.surface,
      borderRadius: BorderRadius.circular(17),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(17),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(17),
            border: Border.all(
              color: enabled ? KomnivoTheme.accent.withValues(alpha: .55) : KomnivoTheme.line,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: KomnivoTheme.accent.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  color: enabled ? KomnivoTheme.cyan : KomnivoTheme.muted,
                  size: 20,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: enabled ? Colors.white : KomnivoTheme.muted,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: KomnivoTheme.muted,
                        fontSize: 10,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                enabled ? Icons.chevron_right_rounded : Icons.lock_outline_rounded,
                color: enabled ? KomnivoTheme.cyan : KomnivoTheme.muted,
                size: 19,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardMessage extends StatelessWidget {
  const _DashboardMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onPressed,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: KomnivoTheme.surface,
      borderRadius: BorderRadius.circular(17),
      border: Border.all(color: KomnivoTheme.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: KomnivoTheme.cyan, size: 22),
        const SizedBox(height: 8),
        Text(title, style: const TextStyle(fontWeight: FontWeight.w900, color: Colors.white)),
        const SizedBox(height: 5),
        Text(message, style: const TextStyle(color: KomnivoTheme.muted, fontSize: 11, height: 1.4)),
        if (actionLabel != null && onPressed != null) ...[
          const SizedBox(height: 10),
          FilledButton.tonal(
            onPressed: onPressed,
            child: Text(actionLabel!),
          ),
        ],
      ],
    ),
  );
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
