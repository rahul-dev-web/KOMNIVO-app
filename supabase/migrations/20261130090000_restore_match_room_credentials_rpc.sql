-- Restore the match room credential RPC in the migration source of truth.
-- Production had this function pair, but clean database replays did not create it.
-- The private SECURITY DEFINER implementation validates the current match host,
-- match lifecycle and release timestamp before writing the private credential row.

CREATE OR REPLACE FUNCTION app_private.publish_match_room_credentials(
  p_match_id uuid,
  p_room_code text,
  p_room_password text,
  p_release_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = 'public', 'pg_temp'
AS $function$
DECLARE
  v_match public.matches%ROWTYPE;
  v_credentials_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_match_id IS NULL THEN
    RAISE EXCEPTION 'Match is required';
  END IF;
  IF p_room_code IS NULL
     OR char_length(trim(p_room_code)) < 3
     OR char_length(trim(p_room_code)) > 64 THEN
    RAISE EXCEPTION 'Room ID must be between 3 and 64 characters';
  END IF;
  IF p_room_password IS NOT NULL AND char_length(p_room_password) > 128 THEN
    RAISE EXCEPTION 'Room password is too long';
  END IF;
  IF p_release_at IS NULL THEN
    RAISE EXCEPTION 'Credential release time is required';
  END IF;

  SELECT * INTO v_match
  FROM public.matches
  WHERE id = p_match_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Match not found';
  END IF;
  IF v_match.status IN ('completed','cancelled') THEN
    RAISE EXCEPTION 'Room credentials cannot be changed for a completed or cancelled match';
  END IF;
  IF NOT app_private.is_match_host(v_match.id) THEN
    RAISE EXCEPTION 'Only the assigned match host or event match operator can publish room credentials';
  END IF;
  IF v_match.starts_at IS NOT NULL AND p_release_at > v_match.starts_at THEN
    RAISE EXCEPTION 'Room credentials must be released no later than match start time';
  END IF;
  IF p_release_at < now() - interval '5 minutes' THEN
    RAISE EXCEPTION 'Release time is too far in the past';
  END IF;

  INSERT INTO public.room_credentials(
    match_id, room_code, room_password, release_at, created_by
  ) VALUES (
    p_match_id, trim(p_room_code), nullif(p_room_password, ''), p_release_at, auth.uid()
  )
  ON CONFLICT (match_id) DO UPDATE
    SET room_code = excluded.room_code,
        room_password = excluded.room_password,
        release_at = excluded.release_at,
        created_by = excluded.created_by,
        created_at = now()
  RETURNING id INTO v_credentials_id;

  INSERT INTO public.audit_logs(
    actor_id,event_id,entity_type,entity_id,action,metadata
  ) VALUES (
    auth.uid(), v_match.event_id, 'room_credentials', v_credentials_id,
    'room_credentials_scheduled',
    jsonb_build_object(
      'match_id', p_match_id,
      'release_at', p_release_at,
      'room_code_last_four', right(trim(p_room_code),4)
    )
  );

  RETURN jsonb_build_object(
    'match_id', p_match_id,
    'credentials_id', v_credentials_id,
    'release_at', p_release_at,
    'status', case when p_release_at <= now() then 'released' else 'scheduled' end
  );
END;
$function$;

REVOKE ALL ON FUNCTION app_private.publish_match_room_credentials(uuid,text,text,timestamptz)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_private.publish_match_room_credentials(uuid,text,text,timestamptz)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.publish_match_room_credentials(
  p_match_id uuid,
  p_room_code text,
  p_room_password text,
  p_release_at timestamptz
)
RETURNS jsonb
LANGUAGE sql
SET search_path = 'public', 'app_private', 'pg_temp'
AS $function$
  SELECT app_private.publish_match_room_credentials(
    p_match_id, p_room_code, p_room_password, p_release_at
  );
$function$;

REVOKE ALL ON FUNCTION public.publish_match_room_credentials(uuid,text,text,timestamptz)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.publish_match_room_credentials(uuid,text,text,timestamptz)
  TO authenticated, service_role;

COMMENT ON FUNCTION public.publish_match_room_credentials(uuid,text,text,timestamptz) IS
  'Schedules or replaces room credentials for a specific Match after checking current host/event operator authority and release timing.';
