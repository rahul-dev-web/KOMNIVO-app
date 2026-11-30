import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";

type TestUser = {
  id: string;
  email: string;
  client: SupabaseClient;
};

const url = Deno.env.get("SUPABASE_URL") ?? Deno.env.get("API_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? Deno.env.get("SERVICE_ROLE_KEY");

if (!url || !anonKey || !serviceKey) {
  throw new Error("Local Supabase API credentials are missing from the test environment.");
}

const admin = createClient(url, serviceKey, {
  auth: { autoRefreshToken: false, persistSession: false },
});

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

async function ok<T>(
  promise: PromiseLike<{ data: T; error: unknown }>,
  label: string,
): Promise<NonNullable<T>> {
  const { data, error } = await promise;
  if (error) throw new Error(label + ": " + JSON.stringify(error));
  if (data == null) throw new Error(label + ": the query returned no data");
  return data as NonNullable<T>;
}

async function exactCount(
  promise: PromiseLike<{ count: number | null; error: unknown }>,
  label: string,
): Promise<number> {
  const { count, error } = await promise;
  if (error) throw new Error(label + ": " + JSON.stringify(error));
  if (count === null) throw new Error(label + ": count was not returned");
  return count;
}

async function createTestUser(label: string): Promise<TestUser> {
  const email = `komnivo-e2e-${label}-${crypto.randomUUID().slice(0, 8)}@example.test`;
  const password = "KOMNIVO-E2E-Only-2026!";
  const created = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: { full_name: `KOMNIVO E2E ${label}` },
  });
  if (created.error || !created.data.user) {
    throw new Error(`Could not create synthetic account ${label}: ${String(created.error)}`);
  }

  const client = createClient(url!, anonKey!, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const signedIn = await client.auth.signInWithPassword({ email, password });
  if (signedIn.error || !signedIn.data.user) {
    throw new Error(`Could not sign in synthetic account ${label}: ${String(signedIn.error)}`);
  }
  return { id: signedIn.data.user.id, email, client };
}

Deno.test({
  name: "KOMNIVO authenticated tournament user journey — Auth, teams, invites, tournament, registrations, groups, IDP, lobby and check-in",
  sanitizeOps: false,
  sanitizeResources: false,
  async fn() {
    const users: TestUser[] = [];
    let communityId: string | null = null;
    let eventId: string | null = null;
    try {
      // One organiser, twenty players (five synthetic squads), and one outsider.
      const organiser = await createTestUser("organiser");
      users.push(organiser);
      const players: TestUser[] = [];
      for (let i = 1; i <= 20; i++) {
        const player = await createTestUser(`player-${String(i).padStart(2, "0")}`);
        players.push(player);
        users.push(player);
      }
      const outsider = await createTestUser("outsider");
      users.push(outsider);

      const communityResponse = await organiser.client.functions.invoke("create-community", {
        body: {
          name: "KOMNIVO Authenticated E2E QA Community",
          description: "Disposable API-level test fixture.",
          visibility: "private",
        },
      });
      if (communityResponse.error) throw new Error("create-community failed: " + String(communityResponse.error));
      communityId = String(communityResponse.data?.community?.id ?? "");
      assert(communityId.length > 0, "create-community did not return a community ID");

      // The local test administrator accepts the synthetic roster into the
      // private community. Team creation/invitation/acceptance are then driven
      // by the same authenticated users and Edge Function as the app.
      const { error: membershipSeedError } = await admin.from("community_members").insert(
        players.map((player) => ({
          community_id: communityId,
          user_id: player.id,
          role: "member",
        })),
      );
      if (membershipSeedError) {
        throw new Error("Could not seed synthetic private-community memberships: " + JSON.stringify(membershipSeedError));
      }

      const game = await ok(
        admin.from("games").select("id,code").eq("code", "free_fire_india").single(),
        "Free Fire India game record is missing",
      );
      const teams: Array<{ id: string; captain: TestUser; roster: TestUser[] }> = [];

      for (let teamIndex = 0; teamIndex < 5; teamIndex++) {
        const roster = players.slice(teamIndex * 4, teamIndex * 4 + 4);
        const captain = roster[0];
        const { data: tokenIdentity, error: tokenIdentityError } = await captain.client.auth.getUser();
        if (tokenIdentityError || tokenIdentity.user?.id !== captain.id) {
          throw new Error(`Team ${teamIndex + 1} captain JWT identity mismatch: expected ${captain.id}, got ${tokenIdentity.user?.id ?? "null"}; ${String(tokenIdentityError ?? "")}`);
        }
        const selfProfile = await captain.client.from("profiles")
          .select("id")
          .eq("id", captain.id)
          .maybeSingle();
        if (selfProfile.error || selfProfile.data?.id !== captain.id) {
          throw new Error(`Team ${teamIndex + 1} captain cannot read their own profile through RLS: ${JSON.stringify(selfProfile.error)}`);
        }

        const teamId = crypto.randomUUID();
        const { error: teamInsertError } = await captain.client.from("teams").insert({
          id: teamId,
          name: `API QA Squad ${teamIndex + 1}`,
          tag: `AQ${teamIndex + 1}`,
          description: "Synthetic tournament test team.",
          game_id: game.id,
          community_id: communityId,
          owner_user_id: captain.id,
          is_public: false,
        });
        if (teamInsertError) {
          throw new Error(`Team ${teamIndex + 1} INSERT failed before RETURNING: ${JSON.stringify(teamInsertError)}`);
        }
        const { data: insertedTeam, error: teamReadError } = await captain.client.from("teams")
          .select("id,owner_user_id")
          .eq("id", teamId)
          .maybeSingle();
        if (teamReadError || insertedTeam?.id !== teamId || insertedTeam.owner_user_id !== captain.id) {
          throw new Error(`Team ${teamIndex + 1} INSERT succeeded but SELECT/RETURNING policy failed: ${JSON.stringify(teamReadError)}; row=${JSON.stringify(insertedTeam)}`);
        }

        const invites = await ok(
          captain.client.from("team_invites").insert(
            roster.slice(1).map((player) => ({
              team_id: teamId,
              invited_user_id: player.id,
              invited_by: captain.id,
              status: "pending",
            })),
          ).select("id,invited_user_id"),
          `Team ${teamIndex + 1} invitations could not be created`,
        );

        for (const invite of invites) {
          const invitee = roster.find((player) => player.id === invite.invited_user_id);
          assert(invitee, "Invitee identity was not found in the synthetic roster");
          const accepted = await invitee.client.functions.invoke("accept-team-invite", {
            body: { invite_id: invite.id },
          });
          if (accepted.error) {
            throw new Error(`accept-team-invite failed for ${invitee.email}: ${String(accepted.error)}`);
          }
          assert(accepted.data?.accepted === true, "Team invite did not return accepted=true");
        }

        teams.push({ id: teamId, captain, roster });
      }

      // First four squads have linked but unverified Free Fire India UIDs.
      // No provider key, paid ownership proof, or production bypass is used.
      const linkedAccounts = teams.slice(0, 4).flatMap((team, teamIndex) =>
        team.roster.map((player, playerIndex) => ({
          user_id: player.id,
          game_id: game.id,
          uid: `QA${teamIndex + 1}${String(playerIndex + 1).padStart(3, "0")}`,
          region: "ind",
          nickname: `QA Player ${teamIndex + 1}-${playerIndex + 1}`,
          provider: "komnivo_e2e_fixture",
          ownership_status: "linked_unverified",
          sync_status: "synced",
          last_synced_at: new Date().toISOString(),
          raw_profile: { fixture: true },
        }))
      );
      const { error: gameAccountSeedError } = await admin.from("game_accounts").insert(linkedAccounts);
      if (gameAccountSeedError) {
        throw new Error("Could not link the synthetic Free Fire India UIDs: " + JSON.stringify(gameAccountSeedError));
      }

      const linkedGameAccountCount = await exactCount(
        admin.from("game_accounts").select("id", { count: "exact", head: true })
          .eq("provider", "komnivo_e2e_fixture"),
        "Could not verify synthetic game-account creation",
      );
      assert(linkedGameAccountCount === 16, `Expected 16 linked game accounts; got ${linkedGameAccountCount}`);

      const now = Date.now();
      const startsAt = new Date(now + 9 * 60 * 60 * 1000).toISOString();
      const registrationOpensAt = new Date(now + 60 * 60 * 1000).toISOString();
      const registrationClosesAt = new Date(now + 4 * 60 * 60 * 1000).toISOString();
      const proposalResponse = await organiser.client.functions.invoke("organizer-tournament-workflow", {
        body: {
          action: "create_proposal",
          community_id: communityId,
          idempotency_key: `api-e2e-${crypto.randomUUID()}`,
          payload: {
            name: "KOMNIVO Authenticated API E2E Cup",
            description: "Synthetic tournament for end-to-end acceptance testing.",
            game_id: game.id,
            format: "squad",
            capacity: 4,
            starts_at: startsAt,
            registration_opens_at: registrationOpensAt,
            registration_closes_at: registrationClosesAt,
            rules_json: {
              custom_text: "Four-player squads. Every roster member must link a Free Fire India UID before registration.",
              require_game_uid: true,
              min_roster_size: 4,
              max_roster_size: 4,
            },
            scoring_config: {
              kill_point: 1,
              placement_points: { "1": 12, "2": 9, "3": 8, "4": 7 },
            },
            event_config: {
              entry_type: "free",
              entry_fee: null,
              prize_pool_amount: 0,
              prize_pool_currency: "INR",
              prize_distribution: "QA only — no real prize",
              stage_count: 2,
              stage_names: ["Qualifier", "Final"],
              roadmap: null,
              rules_source: "custom",
              rulebook: null,
            },
            banner_path: null,
          },
        },
      });
      if (proposalResponse.error) {
        throw new Error("Tournament create_proposal failed: " + String(proposalResponse.error));
      }
      const proposal = proposalResponse.data?.proposal;
      const proposalId = String(proposal?.id ?? "");
      eventId = String(proposal?.event_id ?? "");
      assert(proposalId.length > 0 && eventId.length > 0, "Proposal workflow did not create a recoverable DRAFT event");
      assert(proposal.event_status === "draft", "Tournament proposal must create DRAFT before explicit publication");

      const publication = await organiser.client.functions.invoke("organizer-tournament-workflow", {
        body: {
          action: "publish_proposal",
          community_id: communityId,
          proposal_id: proposalId,
        },
      });
      if (publication.error) throw new Error("Tournament publication failed: " + String(publication.error));
      assert(publication.data?.published === true, "Explicit tournament publication did not succeed");

      // Fast-forward only this local disposable fixture's registration clock.
      const { error: openRegistrationError } = await organiser.client.from("events").update({
        status: "registration_open",
        registration_opens_at: new Date(Date.now() - 60_000).toISOString(),
        registration_closes_at: new Date(Date.now() + 3 * 60 * 60 * 1000).toISOString(),
      }).eq("id", eventId);
      if (openRegistrationError) {
        throw new Error("Could not open the disposable test tournament: " + JSON.stringify(openRegistrationError));
      }

      const registrations: Array<{ id: string; teamId: string }> = [];
      for (const team of teams.slice(0, 4)) {
        const response = await team.roster[1].client.functions.invoke("register-event", {
          body: {
            event_id: eventId,
            team_id: team.id,
            registration_type: "real",
          },
        });
        if (response.error) {
          throw new Error(`register-event failed for team ${team.id}: ${String(response.error)}`);
        }
        const registrationId = String(response.data?.registration_id ?? "");
        assert(registrationId.length > 0, "register-event returned no registration_id");
        registrations.push({ id: registrationId, teamId: team.id });
      }

      // The fifth squad intentionally has no linked game UIDs. It must be
      // rejected by the real registration path rather than silently bypassed.
      const blocked = await teams[4].roster[1].client.functions.invoke("register-event", {
        body: { event_id: eventId, team_id: teams[4].id, registration_type: "real" },
      });
      assert(Boolean(blocked.error), "A team without linked game UIDs was incorrectly registered");

      const registerCount = await exactCount(
        admin.from("event_registrations").select("id", { count: "exact", head: true }).eq("event_id", eventId),
        "Could not count tournament registrations",
      );
      assert(registerCount === 4, `Expected four real registrations, got ${registerCount}`);

      for (const registration of registrations) {
        const reviewed = await organiser.client.functions.invoke("review-registration", {
          body: {
            registration_id: registration.id,
            status: "approved",
            reason: "Automated synthetic-user E2E acceptance test",
          },
        });
        if (reviewed.error) throw new Error("review-registration failed: " + String(reviewed.error));
        assert(reviewed.data?.registration?.status === "approved", "Registration review did not approve the squad");
      }

      const firstMatchAt = new Date(Date.now() + 9 * 60 * 60 * 1000).toISOString();
      await ok(
        organiser.client.rpc("publish_event_stage_roadmap", {
          p_event_id: eventId,
          p_stage_config: {
            round_number: 1,
            stage_name: "Qualifier",
            stage_type: "qualifier",
            group_size: 2,
            qualifiers_per_group: 1,
            qualified_team_count: 2,
            direct_entry_count: 0,
            matches_per_group: 2,
            interval_minutes: 5,
            first_match_at: firstMatchAt,
          },
        }),
        "Could not publish Stage 1 roadmap",
      );
      const roadmap = await ok(
        organiser.client.rpc("generate_event_roadmap", {
          p_event_id: eventId,
          p_matches_per_group: 2,
          p_interval_minutes: 5,
        }),
        "Could not generate Stage 1 groups and matches",
      );
      assert(roadmap.group_count === 2, `Expected two groups; got ${roadmap.group_count}`);
      assert(roadmap.matches_created === 4, `Expected four generated matches; got ${roadmap.matches_created}`);

      const eventGroups = await ok(
        admin.from("event_groups").select("id,label,sort_order,event_rounds!inner(event_id,round_number)")
          .eq("event_rounds.event_id", eventId)
          .eq("event_rounds.round_number", 1)
          .order("sort_order"),
        "Could not inspect generated groups",
      );
      assert(eventGroups.length === 2, "Stage 1 did not persist two groups");
      const idpChannels = await ok(
        admin.from("channels").select("id,name,group_id").eq("event_id", eventId)
          .not("group_id", "is", null).like("name", "%-idp"),
        "Could not inspect group IDP channels",
      );
      assert(idpChannels.length === 2, `Expected two private group IDP channels; got ${idpChannels.length}`);
      assert(idpChannels.every((channel) => channel.name.endsWith("-idp")), "Unexpected IDP channel name");
      const idpMembershipCount = await exactCount(
        admin.from("channel_members").select("channel_id,user_id", { count: "exact", head: true })
          .in("channel_id", idpChannels.map((channel) => channel.id)),
        "Could not inspect IDP channel memberships",
      );
      assert(idpMembershipCount === 16, `Expected 16 player IDP memberships; got ${idpMembershipCount}`);

      const teamAGroup = await ok(
        admin.from("event_group_teams").select("group_id").eq("team_id", teams[0].id).single(),
        "Could not find Team 1's generated group",
      );
      const teamBGroup = await ok(
        admin.from("event_group_teams").select("group_id").eq("team_id", teams[3].id).single(),
        "Could not find a second-group team",
      );
      const ownIdp = idpChannels.find((channel) => channel.group_id === teamAGroup.group_id);
      const otherIdp = idpChannels.find((channel) => channel.group_id === teamBGroup.group_id);
      assert(ownIdp && otherIdp && ownIdp.id !== otherIdp.id, "The two group IDP channels were not separated");

      const ownChannelRead = await teams[0].roster[1].client.from("channels")
        .select("id").eq("id", ownIdp.id).maybeSingle();
      assert(!ownChannelRead.error && ownChannelRead.data?.id === ownIdp.id, "Group member could not read their own IDP channel");
      const otherChannelRead = await teams[0].roster[1].client.from("channels")
        .select("id").eq("id", otherIdp.id).maybeSingle();
      assert(!otherChannelRead.error && otherChannelRead.data === null, "Group member could read another group's private IDP channel");
      const outsiderRead = await outsider.client.from("channels")
        .select("id").eq("id", ownIdp.id).maybeSingle();
      assert(!outsiderRead.error && outsiderRead.data === null, "Private IDP channel was visible outside the tournament community");

      const groupMatches = await ok(
        admin.from("matches").select("id,group_id,match_number,starts_at")
          .eq("event_id", eventId).eq("group_id", ownIdp.group_id).order("match_number"),
        "Could not inspect generated Match IDs",
      );
      assert(groupMatches.length === 2, "The selected group did not receive two matches");

      const lobby = await ok(
        organiser.client.rpc("create_event_lobby", {
          p_event_id: eventId,
          p_match_ids: groupMatches.map((match) => match.id),
          p_idempotency_key: `api-e2e-lobby-${crypto.randomUUID()}`,
        }),
        "Could not create a platform Lobby ID",
      );
      assert(Boolean(lobby.lobby_id && lobby.lobby_code), "The Lobby ID creation returned no identifiers");

      const roomReleaseAt = new Date(new Date(groupMatches[0].starts_at).getTime() - 10 * 60_000).toISOString();
      const room = await ok(
        organiser.client.rpc("publish_match_room_credentials", {
          p_match_id: groupMatches[0].id,
          p_room_code: "QA-ROOM-8101",
          p_room_password: "QA-PASS-8101",
          p_release_at: roomReleaseAt,
        }),
        "Could not schedule Room ID/password release",
      );
      assert(room.status === "scheduled", "Room credentials were not scheduled for release");

      const checkin = await teams[0].roster[1].client.functions.invoke("check-in", {
        body: { match_id: groupMatches[0].id },
      });
      if (checkin.error) throw new Error("Participant check-in failed: " + String(checkin.error));
      assert(checkin.data?.checked_in === true, "The eligible player did not check in");
      const outsiderCheckin = await outsider.client.functions.invoke("check-in", {
        body: { match_id: groupMatches[0].id },
      });
      assert(Boolean(outsiderCheckin.error), "An outsider was incorrectly allowed to check in");

      const finalCount = await exactCount(
        admin.from("event_registrations").select("id", { count: "exact", head: true }).eq("event_id", eventId),
        "Could not verify final registration count",
      );
      assert(finalCount === 4, "Final registration count changed unexpectedly");
    } finally {
      // This test runs only against the local disposable stack.
      if (eventId) await admin.from("events").delete().eq("id", eventId);
      if (communityId) {
        await admin.from("teams").delete().eq("community_id", communityId);
        await admin.from("communities").delete().eq("id", communityId);
      }
      for (const user of users) {
        try {
          await admin.auth.admin.deleteUser(user.id);
        } catch {
          // Continue best-effort cleanup for the remaining synthetic identities.
        }
      }
    }
  },
});
