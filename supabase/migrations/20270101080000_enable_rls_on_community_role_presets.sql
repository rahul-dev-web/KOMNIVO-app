-- The preset catalogue has no direct client read/write grants; access is through trusted
-- SECURITY DEFINER seeding/guard functions and service_role. Keep it fail-closed
-- at the PostgREST table layer without adding a client policy.
alter table public.community_role_presets enable row level security;
