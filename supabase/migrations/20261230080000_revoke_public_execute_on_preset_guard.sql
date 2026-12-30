-- This function is invoked only by the community role preset assignment trigger.
-- Remove default PUBLIC execution so it cannot be called directly by database roles.
-- Trigger execution remains owned by postgres; no application RPC depends on this function.
revoke all on function app_private.guard_non_assignable_community_preset()
  from public, anon, authenticated;
