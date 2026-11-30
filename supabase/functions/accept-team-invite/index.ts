import { createClient } from "npm:@supabase/supabase-js@2";
import { corsHeaders, json, readBearer } from "../_shared/http.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const authorization = readBearer(req);
  if (!authorization) return json({ error: "Authentication required" }, 401);
  const url = Deno.env.get("SUPABASE_URL")!;
  const client = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false } });
  const { data: { user }, error: authError } = await client.auth.getUser();
  if (authError || !user) return json({ error: "Invalid session" }, 401);

  try {
    const body = await req.json();
    const inviteId = String(body.invite_id ?? "");
    if (!inviteId) return json({ error: "invite_id is required" }, 400);
    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
    const { data: invite, error } = await admin.from("team_invites").select("*").eq("id", inviteId).maybeSingle();
    if (error || !invite) return json({ error: "Team invitation not found." }, 404);
    if (invite.invited_user_id !== user.id) return json({ error: "This invitation belongs to another user." }, 403);
    if (invite.status !== "pending" || new Date(invite.expires_at) < new Date()) return json({ error: "This invitation has expired or has already been handled." }, 409);

    const { data: existing } = await admin.from("team_members")
      .select("team_id")
      .eq("team_id", invite.team_id)
      .eq("user_id", user.id)
      .maybeSingle();

    let addedMembership = false;
    if (!existing) {
      const { error: addError } = await admin.from("team_members").insert({
        team_id: invite.team_id,
        user_id: user.id,
        role: "member",
      });
      if (addError) return json({ error: addError.message }, 400);
      addedMembership = true;
    }

    // Accept as the invited user, not through the service-role client. The
    // team_invites response trigger and RLS policy both require auth.uid() to
    // equal invited_user_id. The service client above is only for adding the
    // membership row, which invitees cannot insert directly.
    const { data: accepted, error: updateError } = await client.from("team_invites")
      .update({ status: "accepted" })
      .eq("id", inviteId)
      .eq("invited_user_id", user.id)
      .eq("status", "pending")
      .select("id")
      .maybeSingle();

    if (updateError || !accepted) {
      // Avoid leaving a newly-added team membership behind if the invite
      // cannot be transitioned to accepted.
      if (addedMembership) {
        await admin.from("team_members")
          .delete()
          .eq("team_id", invite.team_id)
          .eq("user_id", user.id);
      }
      return json({ error: updateError?.message ?? "Invitation could not be accepted." }, 400);
    }

    return json({ accepted: true, team_id: invite.team_id });
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : "Invalid request" }, 400);
  }
});
