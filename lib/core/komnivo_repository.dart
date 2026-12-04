import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String _newUuidV4() {
  final random = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256), growable: false);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class KomnivoRepository {
  KomnivoRepository._();
  static final instance = KomnivoRepository._();

  SupabaseClient get client => Supabase.instance.client;
  String get userId => client.auth.currentUser!.id;

  Future<Map<String, dynamic>> myProfile() async {
    final row = await client.from('profiles').select().eq('id', userId).maybeSingle();
    return row ?? <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> communities() async {
    final rows = await client.from('communities').select().order('created_at', ascending: false).limit(30);
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Ask the database's canonical permission resolver. The UI uses this only
  /// to decide which controls to show; RLS and privileged RPCs enforce access.
  Future<bool> canManageChannelMessages(String channelId) async {
    final result = await client.rpc('can_manage_channel_messages', params: {
      'p_channel_id': channelId,
    });
    return result == true;
  }

  Future<bool> hasPermission({
    required String permissionKey,
    required String scopeType,
    required String scopeId,
    String? relatedId,
    String? resourceId,
  }) async {
    final result = await client.rpc('has_permission', params: {
      'p_permission_key': permissionKey,
      'p_scope_type': scopeType,
      'p_scope_id': scopeId,
      'p_related_id': relatedId,
      'p_resource_id': resourceId,
    });
    return result == true;
  }

  /// Lists child Matches visible to this user under the existing Match RLS policy.
  /// Stage/Group visibility is only discovery; callers must still resolve the
  /// exact Match permission before granting Organizer Desk capability.
  Future<List<String>> childMatchIdsForAssignedScope({
    required String eventId,
    required String scopeType,
    required String scopeId,
  }) async {
    final column = switch (scopeType) {
      'stage' => 'stage_id',
      'group' => 'group_id',
      _ => null,
    };
    if (column == null || eventId.isEmpty || scopeId.isEmpty) return const [];

    try {
      const pageSize = 500;
      var offset = 0;
      final matchIds = <String>{};
      while (true) {
        final rows = await client
            .from('matches')
            .select('id')
            .eq('event_id', eventId)
            .eq(column, scopeId)
            .order('id', ascending: true)
            .range(offset, offset + pageSize - 1);
        final page = List<Map<String, dynamic>>.from(rows);
        matchIds.addAll(page
            .map((row) => row['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty));
        if (page.length < pageSize) break;
        offset += pageSize;
      }
      return matchIds.toList(growable: false);
    } catch (_) {
      // A failed RLS-backed discovery must fail closed.
      return const [];
    }
  }

  /// Returns true only when the authenticated user has a server-resolved
  /// Organizer Desk capability or an explicit event staff assignment.
  ///
  /// This is a UI visibility check, not the security boundary: event data and
  /// operations remain protected by RLS and permission-checked RPCs.
  Future<bool> canAccessOrganizerDesk() async {
    final user = client.auth.currentUser;
    if (user == null) return false;

    Future<bool> hasPermissionSafely({
      required String permissionKey,
      required String scopeType,
      required String scopeId,
    }) async {
      try {
        return await hasPermission(
          permissionKey: permissionKey,
          scopeType: scopeType,
          scopeId: scopeId,
        );
      } catch (_) {
        // A failed or unavailable permission resolver must never reveal the
        // Organizer Desk entry point.
        return false;
      }
    }

    // Community managers may need the desk even before creating their first
    // tournament. The resolver also honours custom community-role grants.
    try {
      final rows = await client.from('communities').select('id').limit(100);
      final communityIds = List<Map<String, dynamic>>.from(rows)
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();
      final checks = await Future.wait(communityIds.map((id) async {
        final canManageStructure = await hasPermissionSafely(
          permissionKey: 'community.manage_structure',
          scopeType: 'community',
          scopeId: id,
        );
        // manage_structure also includes built-in Moderators. Organizer Desk
        // is reserved for Owner/Admin/Organiser (or an explicit custom grant),
        // so require the server-resolved organiser-level invite capability too.
        final hasOrganiserGrant = await hasPermissionSafely(
          permissionKey: 'community.manage_invites',
          scopeType: 'community',
          scopeId: id,
        );
        return canManageStructure && hasOrganiserGrant;
      }));
      if (checks.any((allowed) => allowed)) return true;
    } catch (_) {
      // Continue with event ownership and event-staff scopes.
    }

    final ownedEventIds = <String>{};
    try {
      final rows = await client
          .from('events')
          .select('id')
          .eq('organizer_id', user.id)
          .limit(200);
      ownedEventIds.addAll(List<Map<String, dynamic>>.from(rows)
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty));
    } catch (_) {
      // A community-level role or an explicit staff assignment may still
      // grant access even when this query is unavailable.
    }

    final assignedRows = <Map<String, dynamic>>[];
    try {
      final rows = await client
          .from('event_staff_assignments')
          .select('event_id,scope_type,stage_id,group_id,match_id')
          .eq('user_id', user.id)
          .limit(200);
      assignedRows.addAll(List<Map<String, dynamic>>.from(rows));
    } catch (_) {
      // Fail closed for this path; do not infer access from client-side roles.
    }

    final assignedEventIds = assignedRows
        .map((row) => row['event_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final eventIds = <String>{...ownedEventIds, ...assignedEventIds};
    if (eventIds.isEmpty) return false;

    const eventDeskPermissions = [
      'event.manage',
      'event.registrations.manage',
      'event.matches.operate',
      'event.results.review',
      'event.disputes.review',
      'event.audit.read',
    ];
    const matchDeskPermissions = [
      'match.operate',
      'match.credentials.release',
      'match.results.review',
      'match.disputes.review',
    ];

    final checks = await Future.wait(eventIds.map((eventId) async {
      if (ownedEventIds.contains(eventId)) {
        final ownerChecks = await Future.wait(eventDeskPermissions.map((key) =>
            hasPermissionSafely(
              permissionKey: key,
              scopeType: 'event',
              scopeId: eventId,
            )));
        if (ownerChecks.any((allowed) => allowed)) return true;
      }

      // An assignment row is not authority by itself. Resolve exact child-Match
      // capabilities so Stage/Group roles never become Event-wide permissions.
      final scopes = assignedRows.where(
        (row) => row['event_id']?.toString() == eventId,
      );
      for (final scope in scopes) {
        final scopeType = scope['scope_type']?.toString() ?? 'event';
        final scopeId = switch (scopeType) {
          'stage' => scope['stage_id']?.toString() ?? '',
          'group' => scope['group_id']?.toString() ?? '',
          'match' => scope['match_id']?.toString() ?? '',
          _ => eventId,
        };
        if (scopeId.isEmpty) continue;

        if (scopeType == 'stage' || scopeType == 'group') {
          final childMatchIds = await childMatchIdsForAssignedScope(
            eventId: eventId,
            scopeType: scopeType,
            scopeId: scopeId,
          );
          for (final matchId in childMatchIds) {
            final childChecks = await Future.wait(matchDeskPermissions.map((key) =>
                hasPermissionSafely(
                  permissionKey: key,
                  scopeType: 'match',
                  scopeId: matchId,
                )));
            if (childChecks.any((allowed) => allowed)) return true;
          }
          continue;
        }

        final permissions = scopeType == 'match'
            ? matchDeskPermissions
            : eventDeskPermissions;
        final scopeChecks = await Future.wait(permissions.map((key) =>
            hasPermissionSafely(
              permissionKey: key,
              scopeType: scopeType,
              scopeId: scopeId,
            )));
        if (scopeChecks.any((allowed) => allowed)) return true;
      }
      return false;
    }));

    return checks.any((allowed) => allowed);
  }

  /// Starts a server-bound LiveOps session for a platform Match ID.
  Future<Map<String, dynamic>> startLiveOpsSession({
    required String matchId,
    Map<String, dynamic> deviceInfo = const <String, dynamic>{},
  }) async {
    final result = await client.rpc('start_liveops_session', params: {
      'p_match_id': matchId,
      'p_device_info': deviceInfo,
    });
    if (result is! Map) {
      throw Exception('LiveOps session could not be created.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Creates one generated Lobby ID for an ordered set of Match IDs.
  /// Match IDs remain the identity used for evidence, scoring and results.
  Future<Map<String, dynamic>> createEventLobby({
    required String eventId,
    required List<String> matchIds,
    required String idempotencyKey,
  }) async {
    final result = await client.rpc('create_event_lobby', params: {
      'p_event_id': eventId,
      'p_match_ids': matchIds,
      'p_idempotency_key': idempotencyKey,
    });
    if (result is! Map) {
      throw Exception('Lobby could not be created.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Starts one LiveOps session for a Lobby ID and binds the first ordered Match ID.
  Future<Map<String, dynamic>> startLiveOpsLobbySession({
    required String lobbyId,
    Map<String, dynamic> deviceInfo = const <String, dynamic>{},
  }) async {
    final result = await client.rpc('start_liveops_lobby_session', params: {
      'p_lobby_id': lobbyId,
      'p_device_info': deviceInfo,
    });
    if (result is! Map) {
      throw Exception('LiveOps lobby session could not be created.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Advances to the next eligible Match in the same Lobby. A previous session
  /// can have only one successor, so retries never create duplicate sessions.
  Future<Map<String, dynamic>> startNextLiveOpsLobbySession({
    required String previousSessionId,
    Map<String, dynamic> deviceInfo = const <String, dynamic>{
      'platform': 'android',
      'source': 'liveops_assistant',
    },
  }) async {
    final result = await client.rpc('start_next_liveops_lobby_session', params: {
      'p_previous_session_id': previousSessionId,
      'p_device_info': deviceInfo,
    });
    if (result is! Map) {
      throw Exception('The next Lobby Match session could not be created.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Atomically registers already-uploaded screenshots and their local OCR
  /// observations against one exact Lobby/Match/LiveOps session.
  Future<Map<String, dynamic>> registerLiveOpsEvidenceBatch({
    required String sessionId,
    required String lobbyId,
    required String matchId,
    required String idempotencyKey,
    required List<Map<String, dynamic>> items,
    String captureKind = 'result',
  }) async {
    final result = await client.rpc('register_liveops_evidence_batch', params: {
      'p_session_id': sessionId,
      'p_lobby_id': lobbyId,
      'p_match_id': matchId,
      'p_idempotency_key': idempotencyKey,
      'p_capture_kind': captureKind,
      'p_items': items,
    });
    if (result is! Map) {
      throw Exception('LiveOps screenshot evidence batch could not be registered.');
    }
    return Map<String, dynamic>.from(result);
  }



  /// Saves one manually transcribed candidate and merges all selected screenshot
  /// observations against the canonical Team ID within the immutable Match ID.
  Future<Map<String, dynamic>> saveLiveOpsTeamCandidate({
    required String sessionId,
    required String teamId,
    required int placement,
    required int kills,
    required List<String> sourceObservationIds,
  }) async {
    final result = await client.rpc('save_liveops_team_candidate', params: {
      'p_session_id': sessionId,
      'p_team_id': teamId,
      'p_placement': placement,
      'p_kills': kills,
      'p_source_observation_ids': sourceObservationIds,
    });
    if (result is! Map) {
      throw Exception('LiveOps team candidate could not be saved.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Human review of a provisional OCR row. This never publishes an official result.
  Future<Map<String, dynamic>> reviewLiveOpsTeamCandidate({
    required String candidateId,
    required String decision,
    String note = '',
    int? reviewedPlacement,
    int? reviewedKills,
  }) async {
    final result = await client.rpc('review_liveops_team_candidate', params: {
      'p_candidate_id': candidateId,
      'p_decision': decision,
      'p_note': note,
      'p_reviewed_placement': reviewedPlacement,
      'p_reviewed_kills': reviewedKills,
    });
    if (result is! Map) {
      throw Exception('OCR candidate review could not be saved.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Converts a complete set of human-accepted LiveOps candidates into
  /// official match_results rows. Final scoring still requires reviewer approval.
  Future<Map<String, dynamic>> submitReviewedLiveOpsMatchResults({
    required String sessionId,
    required String matchId,
  }) async {
    final result = await client.rpc('submit_reviewed_liveops_match_results', params: {
      'p_session_id': sessionId,
      'p_match_id': matchId,
    });
    if (result is! Map) {
      throw Exception('Reviewed LiveOps results could not be submitted.');
    }
    return Map<String, dynamic>.from(result);
  }

  /// Reads this user's own membership rows, including the owner row created
  /// by the database trigger when a community is created.
  Future<Map<String, Map<String, dynamic>>> myCommunityMemberships() async {
    final rows = await client.from('community_members')
        .select('community_id,role')
        .eq('user_id', userId);
    final memberships = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final membership = Map<String, dynamic>.from(row);
      final id = membership['community_id']?.toString();
      if (id != null && id.isNotEmpty) memberships[id] = membership;
    }
    return memberships;
  }
  Future<Map<String, dynamic>> createCommunity({
    required String name,
    required String description,
    required bool isPublic,
  }) async {
    final result = await client.functions.invoke('create-community', body: {
      'name': name,
      'description': description,
      'visibility': isPublic ? 'public' : 'private',
    });
    if (result.status < 200 || result.status >= 300) {
      throw Exception('Community creation failed (${result.status}).');
    }
    return Map<String, dynamic>.from(result.data as Map);
  }

  Future<void> joinCommunity(String communityId) async {
    await client.functions.invoke('join-community', body: {'community_id': communityId});
  }

  Future<List<Map<String, dynamic>>> events() async {
    final rows = await client.from('events').select('*, games(name, code), communities(name)')
      .inFilter('status', ['published', 'registration_open', 'live'])
      .order('starts_at').limit(40);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, dynamic>> createEvent({
    required String name,
    required String gameId,
    required DateTime startsAt,
    required int capacity,
    required Map<String, dynamic> scoring,
  }) async {
    final row = await client.from('events').insert({
      'name': name,
      'game_id': gameId,
      'organizer_id': userId,
      'starts_at': startsAt.toUtc().toIso8601String(),
      'capacity': capacity,
      'status': 'published',
      'format': 'squad',
      'scoring_config': scoring,
      'rules_json': <String, dynamic>{},
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<List<Map<String, dynamic>>> myRegistrableTeams() async {
    final rows = await client.from('team_members')
      .select('team_id, role, teams(id, name, tag, game_id)')
      .eq('user_id', userId)
      .inFilter('role', ['owner', 'captain']);
    return List<Map<String, dynamic>>.from(rows)
      .where((row) => row['teams'] is Map)
      .map((row) => Map<String, dynamic>.from(row['teams'] as Map))
      .toList();
  }

  Future<void> registerForEvent(String eventId, {String? teamId}) async {
    await client.rpc('register_for_event', params: {
      'p_event_id': eventId,
      'p_team_id': teamId,
    });
  }


  Future<List<Map<String, dynamic>>> communityEvents(String communityId) async {
    final rows = await client.from('events')
      .select('id,name,status,starts_at')
      .eq('community_id', communityId)
      .inFilter('status', ['draft','published','registration_open','registration_closed','live'])
      .order('starts_at');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> eventStages(String eventId) async {
    final rows = await client.from('event_rounds')
      .select('id,name,status,round_number')
      .eq('event_id', eventId)
      .inFilter('status', ['draft','published','live'])
      .order('round_number');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> eventGroups(String stageId) async {
    final rows = await client.from('event_groups')
      .select('id,label,round_id,sort_order')
      .eq('round_id', stageId)
      .order('sort_order');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> eventMatches(
    String eventId, {String? stageId, String? groupId}
  ) async {
    var query = client.from('matches')
      .select('id,match_number,match_code,status,stage_id,group_id,starts_at')
      .eq('event_id', eventId)
      .not('status', 'in', '(completed,cancelled)');
    if (stageId != null) query = query.eq('stage_id', stageId);
    if (groupId != null) query = query.eq('group_id', groupId);
    final rows = await query.order('match_number');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> eventChannelTemplates() async {
    final rows = await client.from('event_channel_templates')
      .select('template_key,name,scope_type,description,channels')
      .eq('enabled', true).order('name');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, dynamic>> createEventCommunicationChannels({
    required String eventId,
    required String templateKey,
    String? stageId,
    String? groupId,
    String? matchId,
  }) async {
    final result = await client.rpc('create_event_communication_channels', params: {
      'p_event_id': eventId,
      'p_template_key': templateKey,
      'p_stage_id': stageId,
      'p_group_id': groupId,
      'p_match_id': matchId,
    });
    if (result is! Map) throw Exception('Event channels could not be created.');
    return Map<String, dynamic>.from(result);
  }

  Future<String> saveEventChannelLifecycleRule({
    required String eventId,
    required String scopeType,
    String? scopeId,
    required String trigger,
    required String action,
    required bool onlyTemporary,
    required bool enabled,
    bool notifyAffected = true,
  }) async {
    final result = await client.rpc('save_event_channel_lifecycle_rule', params: {
      'p_event_id': eventId,
      'p_scope_type': scopeType.toLowerCase(),
      'p_scope_id': scopeId,
      'p_trigger': trigger,
      'p_action': action,
      'p_only_temporary': onlyTemporary,
      'p_enabled': enabled,
      'p_notify_affected': notifyAffected,
    });
    return result.toString();
  }

  Future<List<Map<String, dynamic>>> teams() async {
    final rows = await client.from('teams').select('*, games(name, code), team_members(count)')
      .order('created_at', ascending: false).limit(30);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, dynamic>> createTeam({
    required String name,
    required String tag,
    required String gameId,
  }) async {
    final teamId = _newUuidV4();
    final ownerId = userId;

    // Keep INSERT separate from SELECT. PostgreSQL applies the INSERT policy
    // to the write and the SELECT policy to the later read; combining both in
    // one INSERT ... RETURNING request can fail under the current team RLS path.
    await client.from('teams').insert({
      'id': teamId,
      'name': name,
      'tag': tag,
      'game_id': gameId,
      'owner_user_id': ownerId,
    });

    final row = await client.from('teams').select()
      .eq('id', teamId)
      .single();
    return Map<String, dynamic>.from(row);
  }

  Future<List<Map<String, dynamic>>> channels({
    String? communityId,
    bool includeArchivedChannels = false,
    bool includeArchivedCategories = false,
  }) async {
    var query = client.from('channels').select();
    if (communityId != null) query = query.eq('community_id', communityId);
    if (!includeArchivedChannels) query = query.isFilter('archived_at', null);
    final rows = List<Map<String, dynamic>>.from(
      await query.order('position').order('created_at').limit(100),
    );
    if (communityId == null || includeArchivedCategories) return rows;
    final archivedRows = await client.from('channel_categories').select('id')
      .eq('community_id', communityId).not('archived_at', 'is', null);
    final archivedIds = archivedRows.map((row) => row['id'].toString()).toSet();
    if (archivedIds.isEmpty) return rows;
    return rows.where((row) =>
      row['category_id'] == null || !archivedIds.contains(row['category_id'].toString())
    ).toList();
  }

  /// Returns only this user's private 1:1 and group conversations.
  /// Community channels (including text, announcement, voice and match
  /// channels) are deliberately excluded from the DM destination.
  Future<List<Map<String, dynamic>>> directConversations() async {
    final memberships = await client.from('channel_members')
        .select('channel_id')
        .eq('user_id', userId);
    final channelIds = memberships
        .map((row) => row['channel_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();
    if (channelIds.isEmpty) return <Map<String, dynamic>>[];

    final rows = await client.from('channels')
        .select()
        .inFilter('id', channelIds)
        .isFilter('community_id', null)
        .inFilter('kind', ['dm', 'group'])
        .eq('is_private', true)
        .isFilter('archived_at', null)
        .order('created_at', ascending: false)
        .limit(100);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<String> uploadCommunityLogo({
    required String communityId,
    required Uint8List bytes,
    required String extension,
    required String contentType,
  }) async {
    if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) {
      throw Exception('Community logo must be smaller than 2 MB.');
    }
    const allowed = {'jpg', 'jpeg', 'png', 'webp'};
    final normalizedExtension = extension.toLowerCase();
    if (!allowed.contains(normalizedExtension)) {
      throw Exception('Use a JPG, PNG or WebP community logo.');
    }

    final path = '$userId/$communityId/logo-${DateTime.now().microsecondsSinceEpoch}.$normalizedExtension';
    await client.storage.from('community-media').uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(
        contentType: contentType,
        cacheControl: '3600',
      ),
    );
    return path;
  }

  Future<Map<String, dynamic>> updateCommunity({
    required String communityId,
    required String name,
    required String description,
    required String visibility,
    String? iconUrl,
  }) async {
    final updates = <String, dynamic>{
      'name': name.trim(),
      'description': description.trim(),
      'visibility': visibility,
    };
    if (iconUrl != null) updates['icon_url'] = iconUrl;
    final row = await client.from('communities').update(updates)
        .eq('id', communityId).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<Map<String, dynamic>> createCommunityChannel({
    required String communityId,
    required String name,
    required String description,
    required String kind,
    String? categoryId,
    bool isPrivate = false,
  }) async {
    final normalizedName = name.trim().toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');
    final row = await client.from('channels').insert({
      'community_id': communityId,
      'name': normalizedName,
      'description': description.trim(),
      'kind': kind,
      'category_id': categoryId,
      'is_private': isPrivate,
      'created_by': userId,
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<Map<String, dynamic>> updateCommunityChannel({
    required String channelId,
    required String name,
    required String description,
    String? kind,
    String? categoryId,
    bool? isPrivate,
  }) async {
    final normalizedName = name.trim().toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');
    final updates = <String, dynamic>{
      'name': normalizedName,
      'description': description.trim(),
    };
    if (kind != null) updates['kind'] = kind;
    if (categoryId != null) updates['category_id'] = categoryId;
    if (isPrivate != null) updates['is_private'] = isPrivate;
    final row = await client.from('channels').update(updates).eq('id', channelId).select().single();
    return Map<String, dynamic>.from(row);
  }
  Future<List<Map<String, dynamic>>> messages(String channelId) async {
    final rows = await client.from('messages')
      .select('*, profiles!messages_sender_id_fkey(display_name, avatar_url)')
      .eq('channel_id', channelId).order('created_at').limit(100);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> channelMentionCandidates(
    String channelId,
    String query,
  ) async {
    final response = await client.rpc(
      'channel_mention_candidates',
      params: {
        'p_channel_id': channelId,
        'p_query': query.trim(),
      },
    );
    if (response is! List) return <Map<String, dynamic>>[];
    return response
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<String> sendMessage(
    String channelId,
    String body, {
    String? parentMessageId,
  }) async {
    final text = body.trim();
    if (text.isEmpty) throw Exception('Message cannot be empty.');
    final row = await client.from('messages').insert({
      'channel_id': channelId,
      'sender_id': userId,
      'body': text,
      'parent_message_id': parentMessageId,
    }).select('id').single();
    return row['id'] as String;
  }

  Future<String> sendMessageAttachment(
    String channelId,
    PlatformFile file, {
    String? parentMessageId,
  }) async {
    final settings = await channelSettings(channelId);
    if (settings['allow_attachments'] == false) {
      throw Exception('Attachments are disabled in this channel.');
    }
    final contentType = _contentTypeFor(file.extension);
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw Exception('The selected attachment is empty.');
    if (bytes.length > 10 * 1024 * 1024) {
      throw Exception('Attachments must be 10 MB or smaller.');
    }

    final messageId = await sendMessage(
      channelId,
      'Shared a file: ${file.name}',
      parentMessageId: parentMessageId,
    );
    final safeName = file.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final path = '$userId/$channelId/${DateTime.now().millisecondsSinceEpoch}_$safeName';

    await client.storage.from('community-media').uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: contentType, upsert: false),
    );
    await client.from('message_attachments').insert({
      'message_id': messageId,
      'uploaded_by': userId,
      'storage_path': path,
      'content_type': contentType,
      'file_size': bytes.length,
    });
    return messageId;
  }

  Future<List<Map<String, dynamic>>> messageAttachments(String messageId) async {
    final rows = await client.from('message_attachments')
      .select('id,storage_path,content_type,file_size')
      .eq('message_id', messageId)
      .order('created_at');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<String> messageAttachmentUrl(String storagePath) async {
    final result = await client.storage.from('community-media')
      .createSignedUrl(storagePath, 3600);
    return result;
  }

  Future<Set<String>> messagePinIds(String channelId) async {
    final rows = await client.from('message_pins').select('message_id')
      .eq('channel_id', channelId);
    return rows.map((row) => row['message_id'].toString()).toSet();
  }

  Future<void> toggleMessagePin(String channelId, String messageId) async {
    final existing = await client.from('message_pins').select('message_id')
      .eq('channel_id', channelId).eq('message_id', messageId).maybeSingle();
    if (existing != null) {
      await client.from('message_pins').delete()
        .eq('channel_id', channelId).eq('message_id', messageId);
    } else {
      await client.from('message_pins').insert({
        'channel_id': channelId, 'message_id': messageId, 'pinned_by': userId,
      });
    }
  }

  Future<List<Map<String, dynamic>>> messageReactions(String messageId) async {
    final rows = await client.from('message_reactions')
      .select('emoji,user_id')
      .eq('message_id', messageId);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> toggleMessageReaction(String messageId, String emoji) async {
    final existing = await client.from('message_reactions')
      .select('message_id')
      .eq('message_id', messageId)
      .eq('user_id', userId)
      .eq('emoji', emoji)
      .maybeSingle();

    if (existing != null) {
      await client.from('message_reactions').delete()
        .eq('message_id', messageId)
        .eq('user_id', userId)
        .eq('emoji', emoji);
    } else {
      await client.from('message_reactions').insert({
        'message_id': messageId,
        'user_id': userId,
        'emoji': emoji,
      });
    }
  }


  Future<List<Map<String, dynamic>>> communityRoles(String communityId) async {
    final rows = await client.from('community_roles').select('id,name')
      .eq('community_id', communityId).order('position', ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> categoryPermissionOverrides(String communityId) async {
    final rows = await client.from('category_permission_overrides').select()
      .eq('community_id', communityId);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> channelPermissionOverrides(String communityId) async {
    final rows = await client.from('channel_permission_overrides').select()
      .eq('community_id', communityId);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> setCategoryPermissionOverride({
    required String communityId, required String categoryId, required String roleId,
    required String permissionKey, required String effect,
  }) async {
    final query = client.from('category_permission_overrides');
    if (effect == 'Inherit') {
      await query.delete().eq('category_id', categoryId).eq('role_id', roleId).eq('permission_key', permissionKey);
    } else {
      await query.upsert({
        'community_id': communityId, 'category_id': categoryId, 'role_id': roleId,
        'permission_key': permissionKey, 'effect': effect.toLowerCase(), 'updated_by': userId,
      }, onConflict: 'category_id,role_id,permission_key');
    }
  }

  Future<void> setChannelPermissionOverride({
    required String communityId, required String channelId, required String roleId,
    required String permissionKey, required String effect,
  }) async {
    final query = client.from('channel_permission_overrides');
    if (effect == 'Inherit') {
      await query.delete().eq('channel_id', channelId).eq('role_id', roleId).eq('permission_key', permissionKey);
    } else {
      await query.upsert({
        'community_id': communityId, 'channel_id': channelId, 'role_id': roleId,
        'permission_key': permissionKey, 'effect': effect.toLowerCase(), 'updated_by': userId,
      }, onConflict: 'channel_id,role_id,permission_key');
    }
  }

  Future<List<Map<String, dynamic>>> channelCategories(String communityId) async {
    final rows = await client.from('channel_categories').select()
      .eq('community_id', communityId).order('position');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, dynamic>> createChannelCategory({
    required String communityId, required String name, required int position,
  }) async {
    final row = await client.from('channel_categories').insert({
      'community_id': communityId, 'name': name.trim(),
      'created_by': userId, 'position': position,
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<void> updateChannelCategory({
    required String categoryId, String? name, int? position, bool? archived,
  }) async {
    final updates = <String, dynamic>{};
    if (name != null) updates['name'] = name.trim();
    if (position != null) updates['position'] = position;
    if (archived != null) updates['archived_at'] = archived
      ? DateTime.now().toUtc().toIso8601String() : null;
    if (updates.isEmpty) return;
    await client.from('channel_categories').update(updates).eq('id', categoryId);
  }

  Future<void> assignChannelCategory(String channelId, String? categoryId) async {
    await client.from('channels').update({'category_id': categoryId}).eq('id', channelId);
  }

  Future<void> reorderCommunityChannels(List<String> channelIds) async {
    if (channelIds.isEmpty) return;
    await client.rpc('reorder_community_channels', params: {
      'p_channel_ids': channelIds,
    });
  }

  Future<List<Map<String, dynamic>>> forumPosts(
    String channelId, {
    String? query,
    String? status,
    String? tag,
    int limit = 100,
    int offset = 0,
  }) async {
    final rows = await client.rpc('search_channel_forum_posts', params: {
      'p_channel_id': channelId,
      'p_query': query?.trim().isEmpty == true ? null : query?.trim(),
      'p_status': status == null || status == 'All' ? null : status,
      'p_tag': tag == null || tag == 'All tags' ? null : tag,
      'p_limit': limit,
      'p_offset': offset,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<Map<String, dynamic>> createForumPost({
    required String channelId,
    required String communityId,
    required String title,
    required String body,
    required String tag,
  }) async {
    final row = await client.from('forum_posts').insert({
      'channel_id': channelId, 'community_id': communityId, 'author_id': userId,
      'title': title.trim(), 'body': body.trim(), 'tag': tag,
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<void> moderateForumPost({
    required String postId, required String status, bool? locked, bool? pinned,
  }) async {
    await client.rpc('set_forum_post_status', params: {
      'p_post_id': postId, 'p_status': status, 'p_locked': locked, 'p_pinned': pinned,
    });
  }

  Future<List<Map<String, dynamic>>> forumReplies(String postId) async {
    final rows = await client.from('forum_post_replies').select()
      .eq('post_id', postId).order('created_at');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, int>> forumPostReplyCounts(List<String> postIds) async {
    if (postIds.isEmpty) return <String, int>{};
    final rows = await client.from('forum_post_replies')
      .select('post_id').inFilter('post_id', postIds);
    final counts = <String, int>{};
    for (final row in rows) {
      final postId = row['post_id']?.toString();
      if (postId == null) continue;
      counts[postId] = (counts[postId] ?? 0) + 1;
    }
    return counts;
  }

  Future<void> createForumReply(String postId, String body) async {
    final text = body.trim();
    if (text.isEmpty) throw Exception('Reply cannot be empty.');
    await client.from('forum_post_replies').insert({
      'post_id': postId, 'author_id': userId, 'body': text,
    });
  }


  Future<String> createChannelPoll({
    required String channelId,
    required String communityId,
    required String question,
    required List<String> options,
    bool allowMultiple = false,
    DateTime? closesAt,
  }) async {
    final result = await client.rpc('create_channel_poll', params: {
      'p_channel_id': channelId,
      'p_community_id': communityId,
      'p_question': question.trim(),
      'p_options': options,
      'p_allow_multiple': allowMultiple,
      'p_closes_at': closesAt?.toUtc().toIso8601String(),
    });
    return result.toString();
  }

  Future<List<Map<String, dynamic>>> channelPollOptions(String pollId) async {
    final rows = await client.from('channel_poll_options').select()
      .eq('poll_id', pollId).order('position');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<int> voteChannelPoll(String pollId, List<String> optionIds) async {
    final result = await client.rpc('vote_channel_poll', params: {
      'p_poll_id': pollId,
      'p_option_ids': optionIds,
    });
    return result as int;
  }

  Future<List<Map<String, dynamic>>> channelPollFeed(String channelId) async {
    final rows = await client.rpc('channel_poll_feed', params: {
      'p_channel_id': channelId,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<List<Map<String, dynamic>>> scheduledChannelAnnouncements(String channelId) async {
    final rows = await client.from('scheduled_channel_announcements')
      .select('id,body,publish_at,status,created_by')
      .eq('channel_id', channelId)
      .eq('status', 'scheduled')
      .order('publish_at');
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> cancelChannelAnnouncement(String announcementId) async {
    await client.rpc('cancel_channel_announcement', params: {
      'p_announcement_id': announcementId,
    });
  }

  Future<Map<String, dynamic>> channelSettings(String channelId) async {
    final row = await client.from('channel_settings').select()
      .eq('channel_id', channelId).maybeSingle();
    return row == null ? <String, dynamic>{} : Map<String, dynamic>.from(row);
  }

  Future<Map<String, dynamic>> saveChannelSettings({
    required String channelId, required String communityId,
    required Map<String, dynamic> settings,
  }) async {
    final row = await client.from('channel_settings').upsert({
      'channel_id': channelId, 'community_id': communityId,
      ...settings, 'updated_by': userId,
    }, onConflict: 'channel_id').select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<Set<String>> collapsedCategoryIds(List<String> categoryIds) async {
    if (categoryIds.isEmpty) return <String>{};
    final rows = await client.from('channel_category_preferences').select('category_id')
      .eq('user_id', userId).eq('is_collapsed', true).inFilter('category_id', categoryIds);
    return rows.map((row) => row['category_id'].toString()).toSet();
  }

  Future<void> setCategoryCollapsed(String categoryId, bool collapsed) async {
    await client.from('channel_category_preferences').upsert({
      'category_id': categoryId, 'user_id': userId, 'is_collapsed': collapsed,
    }, onConflict: 'category_id,user_id');
  }

  Future<Map<String, dynamic>> scheduleChannelAnnouncement({
    required String channelId, required String communityId,
    required String body, required DateTime publishAt,
  }) async {
    final row = await client.from('scheduled_channel_announcements').insert({
      'channel_id': channelId, 'community_id': communityId, 'created_by': userId,
      'body': body.trim(), 'publish_at': publishAt.toUtc().toIso8601String(),
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Stream<List<Map<String, dynamic>>> messageStream(String channelId) {
    return client.from('messages').stream(primaryKey: ['id']).eq('channel_id', channelId).order('created_at');
  }

  Future<Map<String, dynamic>> prepareFreeFireVerification(
    String uid, {
    String region = 'ind',
  }) async {
    final response = await client.functions.invoke('sync-freefire-profile', body: {
      'action': 'prepare',
      'uid': uid.trim(),
      'region': region,
    });
    final data = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};
    if (response.status < 200 || response.status >= 300) {
      throw Exception(data['error']?.toString() ??
          'Could not prepare verification code (' + response.status.toString() + ').');
    }
    return data;
  }

  Future<Map<String, dynamic>> myGameAccountVerification() async {
    final response = await client.functions.invoke('sync-freefire-profile', body: {
      'action': 'status',
    });
    final data = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};
    if (response.status < 200 || response.status >= 300) {
      throw Exception(data['error']?.toString() ??
          'Could not load Free Fire ownership status (' + response.status.toString() + ').');
    }
    return data;
  }

  Future<Map<String, dynamic>> refreshFreeFireProfile() async {
    final response = await client.functions.invoke('sync-freefire-profile', body: {
      'action': 'refresh',
    });
    final data = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};

    // A 429 is an expected refresh cooldown response, not an ownership failure.
    if (response.status == 429) return data;
    if (response.status < 200 || response.status >= 300) {
      throw Exception(data['error']?.toString() ??
          'Could not refresh Free Fire profile (' + response.status.toString() + ').');
    }
    return data;
  }

  Future<Map<String, dynamic>> verifyFreeFireOwnership({
    required String accountId,
    required bool bioConfirmed,
  }) async {
    final response = await client.functions.invoke('sync-freefire-profile', body: {
      'action': 'verify',
      'account_id': accountId,
      'bio_confirmed': bioConfirmed,
    });
    final data = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};

    // 429 is a server-side retry throttle and does not consume an attempt.
    // A 409 no_active_code is also a recoverable challenge-state response:
    // the UI clears the stale code and lets the owner generate a replacement.
    if (response.status == 429 || data['status'] == 'no_active_code') {
      return data;
    }

    if (response.status < 200 || response.status >= 300) {
      throw Exception(data['error']?.toString() ??
          'Ownership verification failed (' + response.status.toString() + ').');
    }
    return data;
  }

  Future<List<Map<String, dynamic>>> storeListings() async {
    final rows = await client.from('store_listings')
        .select('*, seller:profiles!store_listings_seller_id_fkey(display_name, username, avatar_url)')
        .eq('status', 'published')
        .order('created_at', ascending: false)
        .limit(100);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> myStoreListings() async {
    final rows = await client.from('store_listings')
        .select()
        .eq('seller_id', userId)
        .order('created_at', ascending: false)
        .limit(100);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<Map<String, dynamic>> createStoreListing({
    required String categoryKey,
    required String title,
    required String role,
    required String description,
    required String game,
    required String region,
    required double priceAmount,
    required String pricingModel,
  }) async {
    final row = await client.from('store_listings').insert({
      'seller_id': userId,
      'category_key': categoryKey,
      'title': title.trim(),
      'role': role.trim(),
      'description': description.trim(),
      'game': game.trim(),
      'region': region.trim().isEmpty ? 'Remote' : region.trim(),
      'price_amount': priceAmount,
      'pricing_model': pricingModel,
      'currency': 'INR',
      'status': 'published',
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<void> updateStoreListingStatus(String listingId, String status) async {
    if (!const {'published', 'paused', 'archived'}.contains(status)) {
      throw ArgumentError.value(status, 'status');
    }
    await client.from('store_listings')
        .update({'status': status})
        .eq('id', listingId)
        .eq('seller_id', userId);
  }

  Future<List<Map<String, dynamic>>> storeCartItems() async {
    final rows = await client.from('store_cart_items')
        .select('id,listing_id,quantity,store_listings!inner(id,seller_id,category_key,title,role,description,game,region,price_amount,pricing_model,status)')
        .eq('buyer_id', userId)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> addStoreCartItem(String listingId) async {
    final existing = await client.from('store_cart_items')
        .select('id,quantity')
        .eq('buyer_id', userId)
        .eq('listing_id', listingId)
        .maybeSingle();
    if (existing == null) {
      await client.from('store_cart_items').insert({
        'buyer_id': userId,
        'listing_id': listingId,
        'quantity': 1,
      });
      return;
    }
    final nextQuantity = (existing['quantity'] as int? ?? 1) + 1;
    if (nextQuantity > 20) throw Exception('Maximum quantity for one listing is 20.');
    await client.from('store_cart_items')
        .update({'quantity': nextQuantity})
        .eq('id', existing['id']);
  }

  Future<void> updateStoreCartQuantity(String cartItemId, int quantity) async {
    if (quantity < 1 || quantity > 20) throw ArgumentError.value(quantity, 'quantity');
    await client.from('store_cart_items')
        .update({'quantity': quantity})
        .eq('id', cartItemId)
        .eq('buyer_id', userId);
  }

  Future<void> removeStoreCartItem(String cartItemId) async {
    await client.from('store_cart_items')
        .delete()
        .eq('id', cartItemId)
        .eq('buyer_id', userId);
  }

  Future<Map<String, dynamic>> createStoreOrder(
      List<Map<String, dynamic>> items) async {
    final result = await client.rpc('create_store_order', params: {
      'p_items': items,
    });
    return Map<String, dynamic>.from(result as Map);
  }

  Future<Map<String, dynamic>> createStoreInquiry({
    required String listingId,
    required String sellerId,
    required String message,
  }) async {
    final row = await client.from('store_inquiries').insert({
      'listing_id': listingId,
      'buyer_id': userId,
      'seller_id': sellerId,
      'message': message.trim(),
    }).select().single();
    return Map<String, dynamic>.from(row);
  }

  Future<List<Map<String, dynamic>>> myStoreInquiries() async {
    final rows = await client.from('store_inquiries')
        .select('*, store_listings(title,category_key), buyer:profiles!store_inquiries_buyer_id_fkey(display_name,username)')
        .eq('seller_id', userId)
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> updateStoreInquiryStatus(String inquiryId, String status) async {
    if (!const {'open', 'responded', 'closed'}.contains(status)) {
      throw ArgumentError.value(status, 'status');
    }
    await client.from('store_inquiries')
        .update({'status': status})
        .eq('id', inquiryId)
        .eq('seller_id', userId);
  }

  Future<List<Map<String, dynamic>>> storeOrders() async {
    final rows = await client.from('store_orders')
        .select('*, store_order_items(*)')
        .eq('buyer_id', userId)
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(rows);
  }

  String _contentTypeFor(String? extension) {
    switch (extension?.toLowerCase()) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'pdf':
        return 'application/pdf';
      default:
        throw Exception('Unsupported evidence file. Use JPG, PNG, WebP or PDF.');
    }
  }

  Future<String> uploadEvidence(PlatformFile file, String matchId) async {
    final contentType = _contentTypeFor(file.extension);
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw Exception('The selected evidence file is empty.');
    if (bytes.length > 10 * 1024 * 1024) {
      throw Exception('Evidence files must be 10 MB or smaller.');
    }

    final safeName = file.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final path = '$userId/$matchId/${DateTime.now().millisecondsSinceEpoch}_$safeName';
    await client.storage.from('match-evidence').uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: contentType, upsert: false),
    );
    return path;
  }

  Future<List<Map<String, dynamic>>> myNotifications() async {
    final rows = await client.from('notifications').select().eq('user_id', userId)
      .order('created_at', ascending: false).limit(60);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> markNotificationRead(String notificationId) async {
    await client.from('notifications').update({
      'read_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', notificationId).eq('user_id', userId);
  }

  Future<void> updateNotificationPreferences(Map<String, bool> values) async {
    await client.from('notification_preferences').upsert({
      'user_id': userId,
      ...values,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'user_id');
  }

  Future<Map<String, dynamic>> notificationPreferences() async {
    final row = await client.from('notification_preferences')
      .select().eq('user_id', userId).maybeSingle();
    return row ?? {
      'push_enabled': true,
      'message_push': true,
      'mention_push': true,
      'event_push': true,
      'tournament_push': true,
      'marketing_push': false,
    };
  }
}
