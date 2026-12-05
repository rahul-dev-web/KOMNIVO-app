-- Keep the permission catalogue complete on clean installs.
-- The resolver already implements these Match-level checks and the event staff
-- role catalogue already grants them, but older clean-install seeds omitted the
-- definitions. resolve_permission fails closed when a definition is absent.

INSERT INTO app_private.permission_definitions (
  permission_key,
  scope_type,
  owner_override,
  description
)
VALUES
  (
    'match.results.review',
    'match',
    false,
    'Review results and evidence for one match'
  ),
  (
    'match.disputes.review',
    'match',
    false,
    'Review disputes for one match'
  )
ON CONFLICT (permission_key) DO UPDATE
SET scope_type = EXCLUDED.scope_type,
    owner_override = EXCLUDED.owner_override,
    description = EXCLUDED.description;
