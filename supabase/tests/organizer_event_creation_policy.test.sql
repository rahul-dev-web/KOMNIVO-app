-- P0.1 Organizer Desk / event-creation authorization regression.
-- The same community-level permissions used by the Organizer Desk entry point
-- must protect community-linked Event creation at the database boundary.
-- Run with: supabase test db

BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.plan(10);

INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,raw_user_meta_data)
VALUES
  ('91000000-0000-4000-8000-000000000001','authenticated','authenticated','p01-owner@example.test',now(),'{"full_name":"P01 Owner"}'),
  ('91000000-0000-4000-8000-000000000002','authenticated','authenticated','p01-admin@example.test',now(),'{"full_name":"P01 Admin"}'),
  ('91000000-0000-4000-8000-000000000003','authenticated','authenticated','p01-organiser@example.test',now(),'{"full_name":"P01 Organiser"}'),
  ('91000000-0000-4000-8000-000000000004','authenticated','authenticated','p01-moderator@example.test',now(),'{"full_name":"P01 Moderator"}'),
  ('91000000-0000-4000-8000-000000000005','authenticated','authenticated','p01-member@example.test',now(),'{"full_name":"P01 Member"}')
ON CONFLICT (id) DO NOTHING;

UPDATE public.profiles SET username='p01_owner'
WHERE id='91000000-0000-4000-8000-000000000001';
UPDATE public.profiles SET username='p01_admin'
WHERE id='91000000-0000-4000-8000-000000000002';
UPDATE public.profiles SET username='p01_organiser'
WHERE id='91000000-0000-4000-8000-000000000003';
UPDATE public.profiles SET username='p01_moderator'
WHERE id='91000000-0000-4000-8000-000000000004';
UPDATE public.profiles SET username='p01_member'
WHERE id='91000000-0000-4000-8000-000000000005';

INSERT INTO public.games(id,code,name,platform,is_active)
VALUES ('92000000-0000-4000-8000-000000000001','p01-auth-test','P0.1 Authorization Test','mobile',true)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.communities(id,name,slug,description,visibility,owner_user_id)
VALUES (
  '93000000-0000-4000-8000-000000000001',
  'P0.1 Organizer Authorization Community',
  'p01-organizer-authorization-community',
  'Disposable database regression fixture',
  'private',
  '91000000-0000-4000-8000-000000000001'
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.community_members(community_id,user_id,role)
VALUES
  ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','owner'),
  ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002','admin'),
  ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000003','organiser'),
  ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000004','moderator'),
  ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000005','member')
ON CONFLICT (community_id,user_id) DO UPDATE SET role=EXCLUDED.role;

-- Guard against an unnoticed extra permissive INSERT policy or regression to
-- the old manage_structure-only predicate.
SELECT extensions.ok(
  (
    SELECT position('community.manage_structure' in coalesce(with_check,'')) > 0
       AND position('community.manage_invites' in coalesce(with_check,'')) > 0
    FROM pg_policies
    WHERE schemaname='public'
      AND tablename='events'
      AND policyname='events_create_organizer'
      AND cmd='INSERT'
  ),
  'community-linked Event INSERT policy requires both organizer-level grants'
);

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '91000000-0000-4000-8000-000000000004';

SELECT extensions.is(
  app_private.resolve_permission(
    'community.manage_structure','community',
    '93000000-0000-4000-8000-000000000001',NULL,NULL
  ),
  true,
  'Moderator retains community structure permission'
);
SELECT extensions.is(
  app_private.resolve_permission(
    'community.manage_invites','community',
    '93000000-0000-4000-8000-000000000001',NULL,NULL
  ),
  false,
  'Moderator does not receive organizer-level invite permission'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000001',
      '93000000-0000-4000-8000-000000000001',
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000004',
      'Moderator linked event must fail',
      now()+interval '1 day'
    )$$,
  '42501',
  'new row violates row-level security policy for table "events"',
  'Moderator cannot create a community-linked Event'
);
SELECT extensions.lives_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000002',
      NULL,
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000004',
      'Moderator standalone event is allowed',
      now()+interval '1 day'
    )$$,
  'Authenticated Moderator may still create their own standalone Event'
);
SELECT extensions.throws_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000003',
      NULL,
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000001',
      'Spoofed organizer Event must fail',
      now()+interval '1 day'
    )$$,
  '42501',
  'new row violates row-level security policy for table "events"',
  'Authenticated user cannot create an Event as another organizer'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '91000000-0000-4000-8000-000000000001';
SELECT extensions.lives_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000004',
      '93000000-0000-4000-8000-000000000001',
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000001',
      'Owner linked Event',
      now()+interval '1 day'
    )$$,
  'Community Owner can create a community-linked Event'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '91000000-0000-4000-8000-000000000002';
SELECT extensions.lives_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000005',
      '93000000-0000-4000-8000-000000000001',
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000002',
      'Admin linked Event',
      now()+interval '1 day'
    )$$,
  'Community Admin can create a community-linked Event'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '91000000-0000-4000-8000-000000000003';
SELECT extensions.lives_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000006',
      '93000000-0000-4000-8000-000000000001',
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000003',
      'Organiser linked Event',
      now()+interval '1 day'
    )$$,
  'Community Organiser can create a community-linked Event'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '91000000-0000-4000-8000-000000000005';
SELECT extensions.throws_ok(
  $$INSERT INTO public.events(
      id,community_id,game_id,organizer_id,name,starts_at
    ) VALUES (
      '94000000-0000-4000-8000-000000000007',
      '93000000-0000-4000-8000-000000000001',
      '92000000-0000-4000-8000-000000000001',
      '91000000-0000-4000-8000-000000000005',
      'Member linked event must fail',
      now()+interval '1 day'
    )$$,
  '42501',
  'new row violates row-level security policy for table "events"',
  'Ordinary community Member cannot create a community-linked Event'
);
RESET ROLE;

SELECT * FROM extensions.finish();
ROLLBACK;
