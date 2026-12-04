-- Keep community-linked Event creation aligned with the organiser entry-point gate.
-- Moderators have community.manage_structure but do not have community.manage_invites.
-- Standalone events (community_id IS NULL) remain available to their authenticated owner.

DROP POLICY IF EXISTS events_create_organizer ON public.events;

CREATE POLICY events_create_organizer
ON public.events
FOR INSERT
TO authenticated
WITH CHECK (
  organizer_id = (SELECT auth.uid())
  AND (
    community_id IS NULL
    OR (
      app_private.resolve_permission(
        'community.manage_structure', 'community', community_id, NULL, NULL
      )
      AND app_private.resolve_permission(
        'community.manage_invites', 'community', community_id, NULL, NULL
      )
    )
  )
);
