-- Disposable end-to-end tournament operations test.
-- Runs only inside the clean local Supabase database created by GitHub Actions.
-- Every fixture and side effect is rolled back at the end of this file.
-- Synthetic Free Fire accounts are marked verified in this test database only;
-- no production ownership-verification rule is changed or bypassed.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT extensions.no_plan();

-- Stable synthetic identities: 1 organiser, 20 players (five four-player teams),
-- plus one private-community outsider.
INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,raw_user_meta_data)
VALUES
 ('51000000-0000-4000-8000-000000000001','authenticated','authenticated','qa-organiser@komnivo.example.test',now(),'{"full_name":"QA Organiser"}'),
 ('51000000-0000-4000-8000-000000000002','authenticated','authenticated','qa-player-02@komnivo.example.test',now(),'{"full_name":"QA Player 02"}'),
 ('51000000-0000-4000-8000-000000000003','authenticated','authenticated','qa-player-03@komnivo.example.test',now(),'{"full_name":"QA Player 03"}'),
 ('51000000-0000-4000-8000-000000000004','authenticated','authenticated','qa-player-04@komnivo.example.test',now(),'{"full_name":"QA Player 04"}'),
 ('51000000-0000-4000-8000-000000000005','authenticated','authenticated','qa-player-05@komnivo.example.test',now(),'{"full_name":"QA Player 05"}'),
 ('51000000-0000-4000-8000-000000000006','authenticated','authenticated','qa-player-06@komnivo.example.test',now(),'{"full_name":"QA Player 06"}'),
 ('51000000-0000-4000-8000-000000000007','authenticated','authenticated','qa-player-07@komnivo.example.test',now(),'{"full_name":"QA Player 07"}'),
 ('51000000-0000-4000-8000-000000000008','authenticated','authenticated','qa-player-08@komnivo.example.test',now(),'{"full_name":"QA Player 08"}'),
 ('51000000-0000-4000-8000-000000000009','authenticated','authenticated','qa-player-09@komnivo.example.test',now(),'{"full_name":"QA Player 09"}'),
 ('51000000-0000-4000-8000-000000000010','authenticated','authenticated','qa-player-10@komnivo.example.test',now(),'{"full_name":"QA Player 10"}'),
 ('51000000-0000-4000-8000-000000000011','authenticated','authenticated','qa-player-11@komnivo.example.test',now(),'{"full_name":"QA Player 11"}'),
 ('51000000-0000-4000-8000-000000000012','authenticated','authenticated','qa-player-12@komnivo.example.test',now(),'{"full_name":"QA Player 12"}'),
 ('51000000-0000-4000-8000-000000000013','authenticated','authenticated','qa-player-13@komnivo.example.test',now(),'{"full_name":"QA Player 13"}'),
 ('51000000-0000-4000-8000-000000000014','authenticated','authenticated','qa-player-14@komnivo.example.test',now(),'{"full_name":"QA Player 14"}'),
 ('51000000-0000-4000-8000-000000000015','authenticated','authenticated','qa-player-15@komnivo.example.test',now(),'{"full_name":"QA Player 15"}'),
 ('51000000-0000-4000-8000-000000000016','authenticated','authenticated','qa-player-16@komnivo.example.test',now(),'{"full_name":"QA Player 16"}'),
 ('51000000-0000-4000-8000-000000000017','authenticated','authenticated','qa-player-17@komnivo.example.test',now(),'{"full_name":"QA Player 17"}'),
 ('51000000-0000-4000-8000-000000000018','authenticated','authenticated','qa-player-18@komnivo.example.test',now(),'{"full_name":"QA Player 18"}'),
 ('51000000-0000-4000-8000-000000000019','authenticated','authenticated','qa-player-19@komnivo.example.test',now(),'{"full_name":"QA Player 19"}'),
 ('51000000-0000-4000-8000-000000000020','authenticated','authenticated','qa-player-20@komnivo.example.test',now(),'{"full_name":"QA Player 20"}'),
 ('51000000-0000-4000-8000-000000000021','authenticated','authenticated','qa-player-21@komnivo.example.test',now(),'{"full_name":"QA Player 21"}'),
 ('51000000-0000-4000-8000-000000000022','authenticated','authenticated','qa-outsider@komnivo.example.test',now(),'{"full_name":"QA Outsider"}')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.profiles(id,display_name,username)
SELECT id, 'KOMNIVO QA ' || right(id::text,2), 'komnivo_qa_' || right(id::text,2)
FROM auth.users
WHERE email LIKE 'qa-%@komnivo.example.test'
ON CONFLICT (id) DO UPDATE
SET display_name=EXCLUDED.display_name, username=EXCLUDED.username;

-- Owner-created private community. The create trigger should add the owner and
-- provision the default community channels.
INSERT INTO public.communities(id,name,slug,description,visibility,owner_user_id)
VALUES (
 '53000000-0000-4000-8000-000000000001',
 'KOMNIVO E2E QA Community',
 'komnivo-e2e-qa-community',
 'Disposable synthetic fixture for the tournament E2E test',
 'private',
 '51000000-0000-4000-8000-000000000001'
);
SELECT extensions.ok(
  EXISTS(SELECT 1 FROM public.community_members
         WHERE community_id='53000000-0000-4000-8000-000000000001'
           AND user_id='51000000-0000-4000-8000-000000000001' AND role='owner'),
  'Community creation gives its creator the owner membership'
);
SELECT extensions.ok(
  (SELECT count(*) FROM public.channels
   WHERE community_id='53000000-0000-4000-8000-000000000001'
     AND name IN ('announcements','general','looking-for-team','scrim-hub','voice-lounge')) = 5,
  'Community creation provisions the default channels'
);

-- All synthetic players join the private tournament community through the
-- fixture's admin-side invite acceptance postcondition.
INSERT INTO public.community_members(community_id,user_id,role)
SELECT '53000000-0000-4000-8000-000000000001',id,'member'
FROM auth.users
WHERE email LIKE 'qa-player-%@komnivo.example.test'
ON CONFLICT (community_id,user_id) DO NOTHING;

-- Only the first 16 synthetic players have a fixture account with verified
-- ownership. The final four deliberately remain linked_unverified and must fail
-- the real Free Fire MAX registration eligibility check.
INSERT INTO public.game_accounts(
  id,user_id,game_id,uid,region,nickname,provider,ownership_status,sync_status,last_synced_at,raw_profile
)
SELECT
  ('56000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
  ('51000000-0000-4000-8000-' || lpad((n+1)::text,12,'0'))::uuid,
  '11111111-1111-4111-8111-111111111111',
  '97000000' || lpad(n::text,4,'0'),
  'ind',
  'QA Player ' || lpad(n::text,2,'0'),
  'komnivo_e2e_fixture',
  CASE WHEN n <= 16 THEN 'verified' ELSE 'linked_unverified' END,
  'synced',
  now(),
  jsonb_build_object('fixture',true,'display_name','QA Player ' || lpad(n::text,2,'0'))
FROM generate_series(1,20) AS n;

SELECT extensions.is(
  (SELECT count(*) FROM public.game_accounts WHERE ownership_status='verified'),16::bigint,
  'The local fixture has 16 synthetic verified UIDs and does not need a provider API key'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.game_accounts WHERE ownership_status='linked_unverified'),4::bigint,
  'The negative-test roster remains unverified'
);

-- Create five four-player teams through the authenticated client/RLS path.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000002',true);
INSERT INTO public.teams(id,name,tag,description,game_id,community_id,owner_user_id,is_public)
VALUES ('52000000-0000-4000-8000-000000000001','QA Team Alpha','QAA','Synthetic squad A','11111111-1111-4111-8111-111111111111','53000000-0000-4000-8000-000000000001',auth.uid(),false);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000006',true);
INSERT INTO public.teams(id,name,tag,description,game_id,community_id,owner_user_id,is_public)
VALUES ('52000000-0000-4000-8000-000000000002','QA Team Bravo','QAB','Synthetic squad B','11111111-1111-4111-8111-111111111111','53000000-0000-4000-8000-000000000001',auth.uid(),false);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000010',true);
INSERT INTO public.teams(id,name,tag,description,game_id,community_id,owner_user_id,is_public)
VALUES ('52000000-0000-4000-8000-000000000003','QA Team Charlie','QAC','Synthetic squad C','11111111-1111-4111-8111-111111111111','53000000-0000-4000-8000-000000000001',auth.uid(),false);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000014',true);
INSERT INTO public.teams(id,name,tag,description,game_id,community_id,owner_user_id,is_public)
VALUES ('52000000-0000-4000-8000-000000000004','QA Team Delta','QAD','Synthetic squad D','11111111-1111-4111-8111-111111111111','53000000-0000-4000-8000-000000000001',auth.uid(),false);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000018',true);
INSERT INTO public.teams(id,name,tag,description,game_id,community_id,owner_user_id,is_public)
VALUES ('52000000-0000-4000-8000-000000000005','QA Team Echo','QAE','Negative ownership-verification squad','11111111-1111-4111-8111-111111111111','53000000-0000-4000-8000-000000000001',auth.uid(),false);
RESET ROLE;

SELECT extensions.is(
  (SELECT count(*) FROM public.team_members WHERE role='owner'
   AND team_id BETWEEN '52000000-0000-4000-8000-000000000001'::uuid
                   AND '52000000-0000-4000-8000-000000000005'::uuid),5::bigint,
  'Creating each team automatically creates its owner membership'
);

-- Captains create their own invitations through the authenticated RLS path.
-- The subsequent service-side membership + accepted status mirrors the
-- accept-team-invite Edge Function's persisted postcondition.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000002',true);
INSERT INTO public.team_invites(id,team_id,invited_user_id,invited_by,status) VALUES
 ('55000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000003',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000002','52000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000004',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000003','52000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000005',auth.uid(),'pending');
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000006',true);
INSERT INTO public.team_invites(id,team_id,invited_user_id,invited_by,status) VALUES
 ('55000000-0000-4000-8000-000000000004','52000000-0000-4000-8000-000000000002','51000000-0000-4000-8000-000000000007',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000005','52000000-0000-4000-8000-000000000002','51000000-0000-4000-8000-000000000008',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000006','52000000-0000-4000-8000-000000000002','51000000-0000-4000-8000-000000000009',auth.uid(),'pending');
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000010',true);
INSERT INTO public.team_invites(id,team_id,invited_user_id,invited_by,status) VALUES
 ('55000000-0000-4000-8000-000000000007','52000000-0000-4000-8000-000000000003','51000000-0000-4000-8000-000000000011',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000008','52000000-0000-4000-8000-000000000003','51000000-0000-4000-8000-000000000012',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000009','52000000-0000-4000-8000-000000000003','51000000-0000-4000-8000-000000000013',auth.uid(),'pending');
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000014',true);
INSERT INTO public.team_invites(id,team_id,invited_user_id,invited_by,status) VALUES
 ('55000000-0000-4000-8000-000000000010','52000000-0000-4000-8000-000000000004','51000000-0000-4000-8000-000000000015',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000011','52000000-0000-4000-8000-000000000004','51000000-0000-4000-8000-000000000016',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000012','52000000-0000-4000-8000-000000000004','51000000-0000-4000-8000-000000000017',auth.uid(),'pending');
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000018',true);
INSERT INTO public.team_invites(id,team_id,invited_user_id,invited_by,status) VALUES
 ('55000000-0000-4000-8000-000000000013','52000000-0000-4000-8000-000000000005','51000000-0000-4000-8000-000000000019',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000014','52000000-0000-4000-8000-000000000005','51000000-0000-4000-8000-000000000020',auth.uid(),'pending'),
 ('55000000-0000-4000-8000-000000000015','52000000-0000-4000-8000-000000000005','51000000-0000-4000-8000-000000000021',auth.uid(),'pending');
RESET ROLE;
-- The Edge Function inserts the membership with service_role, then the
-- invitee's authenticated client accepts the invitation so auth.uid() and RLS
-- match the real API request. This exercises the immutable invite-response guard.
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
INSERT INTO public.team_members(team_id,user_id,role)
SELECT team_id, invited_user_id, 'member' FROM public.team_invites
WHERE id BETWEEN '55000000-0000-4000-8000-000000000001'::uuid
             AND '55000000-0000-4000-8000-000000000015'::uuid;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000003',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000001' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000004',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000002' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000005',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000003' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000007',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000004' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000008',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000005' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000009',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000006' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000011',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000007' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000012',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000008' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000013',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000009' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000015',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000010' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000016',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000011' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000017',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000012' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000019',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000013' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000020',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000014' AND invited_user_id=auth.uid();
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000021',true);
UPDATE public.team_invites SET status='accepted' WHERE id='55000000-0000-4000-8000-000000000015' AND invited_user_id=auth.uid();
RESET ROLE;
SELECT extensions.is(
  (SELECT count(*) FROM public.team_members WHERE team_id BETWEEN
    '52000000-0000-4000-8000-000000000001'::uuid AND '52000000-0000-4000-8000-000000000005'::uuid),
  20::bigint,
  'All five synthetic team rosters contain four persisted members'
);
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
SELECT extensions.is(
  (SELECT count(*) FROM public.team_invites WHERE status='accepted'),15::bigint,
  'Accepted team invites are persisted against the invited players'
);
RESET ROLE;

-- Create a tournament through the same proposal -> organiser approval -> draft
-- -> publish sequence used by organizer-tournament-workflow.
INSERT INTO public.tournament_proposals(
  id,owner_user_id,community_id,idempotency_key,payload,source_refs
)
VALUES (
 '54000000-0000-4000-8000-000000000001',
 '51000000-0000-4000-8000-000000000001',
 '53000000-0000-4000-8000-000000000001',
 'qa-e2e-proposal-001',
 jsonb_build_object(
   'name','KOMNIVO QA Free Fire Squad Cup',
   'description','Synthetic end-to-end QA tournament. No real players or prize money.',
   'format','squad',
   'capacity',4,
   'game_id','11111111-1111-4111-8111-111111111111',
   'starts_at',(now()+interval '9 hours')::text,
   'registration_opens_at',(now()+interval '1 hour')::text,
   'registration_closes_at',(now()+interval '4 hours')::text,
   'rules_json',jsonb_build_object(
     'require_game_uid',true,'min_roster_size',4,'max_roster_size',4
   ),
   'scoring_config',jsonb_build_object(
     'kill_point',1,'placement_points',jsonb_build_object('1',12,'2',9,'3',8)
   ),
   'event_config',jsonb_build_object(
     'entry_type','free','entry_fee',null,'prize_pool_amount',0,
     'prize_pool_currency','INR','prize_distribution','QA only',
     'stage_count',2,'stage_names',jsonb_build_array('Qualifier','Final'),
     'roadmap',null
   ),
   'banner_path',null
 ),
 '[]'::jsonb
);

SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000001',true);
SELECT set_config(
  'komnivo_e2e.event_id',
  public.resolve_tournament_proposal(
    '54000000-0000-4000-8000-000000000001',
    '51000000-0000-4000-8000-000000000001',
    'approve'
  )->>'event_id',
  true
);
SELECT extensions.ok(
  (SELECT status='draft' FROM public.events WHERE id=current_setting('komnivo_e2e.event_id')::uuid),
  'Organiser approval creates a DRAFT tournament and does not auto-publish it'
);
SELECT set_config(
  'komnivo_e2e.publish_result',
  public.publish_tournament_proposal(
    '54000000-0000-4000-8000-000000000001',
    '51000000-0000-4000-8000-000000000001'
  )::text,
  true
);
SELECT extensions.is(
  (SELECT status FROM public.events WHERE id=current_setting('komnivo_e2e.event_id')::uuid),
  'published',
  'Explicit publish transitions the DRAFT tournament to published'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_publications
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid),1::bigint,
  'Tournament publication creates its publication audit record'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.channels
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND name IN ('info','updates','roadmap','schedule','results','registration',
                  'test-registration','registration-confirmation','help-desk',
                  'help-desk-voice','staff')),11::bigint,
  'Publishing provisions the eleven tournament channels'
);
RESET ROLE;

-- Fast-forward the registration opening clock only in the disposable test DB.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000001',true);
UPDATE public.events
SET registration_opens_at=now()-interval '1 minute',
    registration_closes_at=now()+interval '3 hours',
    status='registration_open'
WHERE id=current_setting('komnivo_e2e.event_id')::uuid;
SELECT extensions.ok(
  (SELECT status='registration_open' AND registration_opens_at <= now()
   FROM public.events WHERE id=current_setting('komnivo_e2e.event_id')::uuid),
  'The organiser can open registration when its configured opening time is reached'
);

-- Registration is submitted by actual synthetic member identities (not the
-- organiser), through the same public RPC called by register-event Edge Function.
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000003',true);
SELECT set_config(
 'komnivo_e2e.registration_1',
 (public.register_for_event(current_setting('komnivo_e2e.event_id')::uuid,
   '52000000-0000-4000-8000-000000000001'::uuid)->>'registration_id'),true
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000007',true);
SELECT set_config(
 'komnivo_e2e.registration_2',
 (public.register_for_event(current_setting('komnivo_e2e.event_id')::uuid,
   '52000000-0000-4000-8000-000000000002'::uuid)->>'registration_id'),true
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000011',true);
SELECT set_config(
 'komnivo_e2e.registration_3',
 (public.register_for_event(current_setting('komnivo_e2e.event_id')::uuid,
   '52000000-0000-4000-8000-000000000003'::uuid)->>'registration_id'),true
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000015',true);
SELECT set_config(
 'komnivo_e2e.registration_4',
 (public.register_for_event(current_setting('komnivo_e2e.event_id')::uuid,
   '52000000-0000-4000-8000-000000000004'::uuid)->>'registration_id'),true
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_registrations
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid),4::bigint,
  'Four eligible synthetic squads complete real tournament registration'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.registration_players rp
   JOIN public.event_registrations er ON er.id=rp.registration_id
   WHERE er.event_id=current_setting('komnivo_e2e.event_id')::uuid),16::bigint,
  'All 16 roster players are snapshotted into registration_players'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_registrations
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid AND status='pending'),4::bigint,
  'Registrations enter the organiser review queue as pending'
);
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);

-- An unverified Free Fire MAX roster is not accepted even in the test run.
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000018',true);
SELECT extensions.throws_ok(
  $$SELECT public.register_for_event(
      current_setting('komnivo_e2e.event_id')::uuid,
      '52000000-0000-4000-8000-000000000005'::uuid
    )$$,
  'P0001',
  'At least 4 team member(s) must complete Free Fire MAX UID ownership verification before registration',
  'The real registration path rejects a squad without four verified Free Fire UIDs'
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_registrations
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid),4::bigint,
  'The rejected unverified squad does not create a registration row'
);
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);

-- A second member cannot register a team a second time.
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000004',true);
SELECT extensions.throws_ok(
  $$SELECT public.register_for_event(
      current_setting('komnivo_e2e.event_id')::uuid,
      '52000000-0000-4000-8000-000000000001'::uuid
    )$$,
  'P0001',
  'This player or team is already registered',
  'A second roster member cannot create a duplicate team registration'
);

-- The organiser reviews and approves the four real registrations.
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000001',true);
UPDATE public.event_registrations
SET status='approved',approved_at=now()
WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
  AND status='pending';
SELECT extensions.is(
  (SELECT count(*) FROM public.event_registrations
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid AND status='approved'),4::bigint,
  'Authorised tournament staff can approve all four pending registrations'
);

-- Stage 1 road map -> group generation -> private IDP provisioning -> scheduled
-- matches. Each group must contain at least two approved squads.
SELECT public.publish_event_stage_roadmap(
  current_setting('komnivo_e2e.event_id')::uuid,
  jsonb_build_object(
    'round_number',1,
    'stage_name','Qualifier',
    'stage_type','qualifier',
    'group_size',2,
    'qualifiers_per_group',1,
    'qualified_team_count',2,
    'direct_entry_count',0,
    'matches_per_group',2,
    'interval_minutes',5,
    'first_match_at',(now()+interval '9 hours')::text
  )
);
SELECT set_config(
  'komnivo_e2e.roadmap_result',
  public.generate_event_roadmap(current_setting('komnivo_e2e.event_id')::uuid,2,5)::text,
  true
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_rounds
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid AND round_number=1),1::bigint,
  'The published first-stage roadmap generates a stage'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_groups g
   JOIN public.event_rounds r ON r.id=g.round_id
   WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid AND r.round_number=1),2::bigint,
  'Four approved squads are deterministically split into two groups'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_group_teams gt
   JOIN public.event_groups g ON g.id=gt.group_id
   JOIN public.event_rounds r ON r.id=g.round_id
   WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid),4::bigint,
  'Every approved squad is assigned to exactly one generated group'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.channels
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND group_id IS NOT NULL AND lower(name) LIKE '%-idp'),2::bigint,
  'A private IDP channel is provisioned automatically for each group'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.channel_members cm
   JOIN public.channels c ON c.id=cm.channel_id
   WHERE c.event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND c.group_id IS NOT NULL AND lower(c.name) LIKE '%-idp'),16::bigint,
  'All 16 registered team players receive membership in their own group IDP channel'
);
SELECT extensions.ok(
  (SELECT bool_and(c.is_private)
   FROM public.channels c
   WHERE c.event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND c.group_id IS NOT NULL AND lower(c.name) LIKE '%-idp'),
  'Group IDP channels are private'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.matches
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND stage_id IS NOT NULL),4::bigint,
  'Two groups with two matches each generate four scheduled Match IDs'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.match_participants mp
   JOIN public.matches m ON m.id=mp.match_id
   WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND m.stage_id IS NOT NULL),8::bigint,
  'Every generated match receives its two group squads as participants'
);

-- Exercise private group visibility as one Group 1 member, then as a user who
-- is not part of the private tournament community.
SELECT set_config(
  'komnivo_e2e.group1_idp',
  (SELECT c.id::text
   FROM public.channels c
   JOIN public.event_groups g ON g.id=c.group_id
   JOIN public.event_rounds r ON r.id=g.round_id
   WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND r.round_number=1 AND lower(c.name) LIKE '%-idp'
   ORDER BY g.sort_order LIMIT 1),
  true
);
SELECT set_config(
  'komnivo_e2e.group2_idp',
  (SELECT c.id::text
   FROM public.channels c
   JOIN public.event_groups g ON g.id=c.group_id
   JOIN public.event_rounds r ON r.id=g.round_id
   WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND r.round_number=1 AND lower(c.name) LIKE '%-idp'
   ORDER BY g.sort_order DESC LIMIT 1),
  true
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000003',true);
SELECT extensions.is(
  (SELECT count(*) FROM public.channels
   WHERE id=current_setting('komnivo_e2e.group1_idp')::uuid),1::bigint,
  'A member of Group 1 can read the Group 1 IDP channel'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.channels
   WHERE id=current_setting('komnivo_e2e.group2_idp')::uuid),0::bigint,
  'A member of Group 1 cannot read the Group 2 IDP channel'
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000022',true);
SELECT extensions.is(
  (SELECT count(*) FROM public.channels
   WHERE id=current_setting('komnivo_e2e.group1_idp')::uuid),0::bigint,
  'A user outside the private community cannot read either group IDP channel'
);

-- Verify the registration channel write gate: an eligible team player can post
-- during the registration window; a non-member cannot.
-- Resolve the channel ID with the test administrator context; then
-- run the write-eligibility assertions as ordinary authenticated users.
RESET ROLE;
SELECT set_config(
  'komnivo_e2e.registration_channel',
  (SELECT id::text FROM public.channels
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND name='registration' AND stage_id IS NULL AND group_id IS NULL
   LIMIT 1),
  true
);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000003',true);
SELECT extensions.ok(
  public.can_write_event_registration_channel(
    current_setting('komnivo_e2e.registration_channel')::uuid
  ),
  'An eligible roster member can post in the registration channel during the open window'
);
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000022',true);
SELECT extensions.ok(
  NOT public.can_write_event_registration_channel(
    current_setting('komnivo_e2e.registration_channel')::uuid
  ),
  'A non-member cannot post in the tournament registration channel'
);

-- Lobby ID creation is idempotent. Publish a synthetic room ID/password with a
-- release time before the scheduled Match start.
SELECT set_config('request.jwt.claim.sub','51000000-0000-4000-8000-000000000001',true);
SELECT set_config(
  'komnivo_e2e.lobby_result',
  public.create_event_lobby(
    current_setting('komnivo_e2e.event_id')::uuid,
    (SELECT array_agg(m.id ORDER BY m.match_number)
     FROM public.matches m
     WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid
       AND m.group_id=(
         SELECT g.id FROM public.event_groups g
         JOIN public.event_rounds r ON r.id=g.round_id
         WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid
           AND r.round_number=1
         ORDER BY g.sort_order LIMIT 1
       )),
    'qa-e2e-lobby-0001'
  )::text,
  true
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_lobbies
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid),1::bigint,
  'The organiser can create a platform Lobby ID for generated matches'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.event_lobby_matches lm
   JOIN public.event_lobbies l ON l.id=lm.lobby_id
   WHERE l.event_id=current_setting('komnivo_e2e.event_id')::uuid),2::bigint,
  'The Lobby ID preserves both ordered Match IDs'
);
SELECT extensions.ok(
  (public.create_event_lobby(
    current_setting('komnivo_e2e.event_id')::uuid,
    (SELECT array_agg(m.id ORDER BY m.match_number)
     FROM public.matches m
     WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid
       AND m.group_id=(
         SELECT g.id FROM public.event_groups g
         JOIN public.event_rounds r ON r.id=g.round_id
         WHERE r.event_id=current_setting('komnivo_e2e.event_id')::uuid
           AND r.round_number=1
         ORDER BY g.sort_order LIMIT 1
       )),
    'qa-e2e-lobby-0001'
  )->>'already_created')::boolean,
  'Retrying the same Lobby ID request does not duplicate the lobby'
);
SELECT set_config(
  'komnivo_e2e.room_result',
  public.publish_match_room_credentials(
    (SELECT m.id FROM public.matches m
     WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid
     ORDER BY m.match_number LIMIT 1),
    'QA-ROOM-9701'::text,
    'QA-PASS-9701'::text,
    (SELECT m.starts_at-interval '10 minutes' FROM public.matches m
     WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid
     ORDER BY m.match_number LIMIT 1)
  )::text,
  true
);
SELECT extensions.is(
  (SELECT count(*) FROM public.room_credentials rc
   JOIN public.matches m ON m.id=rc.match_id
   WHERE m.event_id=current_setting('komnivo_e2e.event_id')::uuid),1::bigint,
  'The assigned match host can schedule a synthetic Room ID/password release'
);
SELECT extensions.ok(
  (current_setting('komnivo_e2e.room_result')::jsonb->>'status')='scheduled',
  'Room credentials are scheduled rather than exposed before their release time'
);

-- Final summary assertions before transaction rollback.
RESET ROLE;
SELECT extensions.is(
  (SELECT count(*) FROM public.audit_logs
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND action='tournament_published'),
  1::bigint,
  'Explicit tournament publication is audit logged'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.audit_logs
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND action='roadmap_stage_one_generated'),
  1::bigint,
  'Stage-one group and match generation is audit logged'
);
SELECT extensions.is(
  (SELECT count(*) FROM public.audit_logs
   WHERE event_id=current_setting('komnivo_e2e.event_id')::uuid
     AND action='event_lobby_created'),
  1::bigint,
  'Lobby creation is audit logged'
);
SELECT * FROM extensions.finish();
ROLLBACK;
