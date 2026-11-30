-- Setup codes, family references, timezones and device token format, each
-- with its legitimate path.

begin;
set local search_path to public, extensions;

select plan(30);

create schema tests;
grant usage on schema tests to authenticated;

create function tests.auth_as(p_uid uuid, p_anonymous boolean default false)
returns void language plpgsql as $$
begin
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_uid::text,
                      'role', 'authenticated',
                      'is_anonymous', p_anonymous)::text, true);
end $$;

create function tests.as_admin() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

-- ---------------------------------------------------------------------------
-- Fixtures: household X (parent, three children waiting for phones) and
-- household Y (one child, one chore).
-- ---------------------------------------------------------------------------

insert into auth.users (id) values
  ('a1000000-0000-0000-0000-000000000001'),  -- parent X
  ('a1000000-0000-0000-0000-000000000002'),  -- child X1's phone
  ('d1000000-0000-0000-0000-000000000001'),  -- a guessing phone
  ('d1000000-0000-0000-0000-000000000002'),  -- a legitimate phone
  ('d1000000-0000-0000-0000-000000000003'),  -- another legitimate phone
  ('d1000000-0000-0000-0000-000000000004'),  -- parent X's new phone
  ('d1000000-0000-0000-0000-000000000005'),  -- a phone whose binding fails
  ('e1000000-0000-0000-0000-000000000001');  -- a new parent starting a family

insert into public.families (id, name, timezone) values
  ('33333333-3333-3333-3333-333333333333', 'Household X', 'Europe/Helsinki'),
  ('44444444-4444-4444-4444-444444444444', 'Household Y', 'Europe/Helsinki');

insert into public.profiles (id, family_id, auth_user_id, display_name, role) values
  ('aa100000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333',
   'a1000000-0000-0000-0000-000000000001', 'Parent X', 'parent'),
  ('aa100000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333',
   'a1000000-0000-0000-0000-000000000002', 'Child X1', 'child'),
  ('aa100000-0000-0000-0000-000000000003', '33333333-3333-3333-3333-333333333333',
   null, 'Child X2', 'child'),
  ('aa100000-0000-0000-0000-000000000004', '33333333-3333-3333-3333-333333333333',
   null, 'Child X3', 'child'),
  ('aa100000-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333',
   null, 'Child X4', 'child'),
  ('bb100000-0000-0000-0000-000000000001', '44444444-4444-4444-4444-444444444444',
   null, 'Child Y', 'child');

insert into public.chores (id, family_id, name) values
  ('cc100000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333', 'Laundry'),
  ('cc100000-0000-0000-0000-000000000002', '44444444-4444-4444-4444-444444444444', 'Y chore');

-- ---------------------------------------------------------------------------
-- Setup codes: only the RPCs write them
-- ---------------------------------------------------------------------------

select tests.auth_as('a1000000-0000-0000-0000-000000000001');   -- parent X

select throws_ok(
  $$insert into public.claim_codes (code, family_id, profile_id, expires_at)
    values ('SNEAKY12', '33333333-3333-3333-3333-333333333333',
            'bb100000-0000-0000-0000-000000000001', now() + interval '1 day')$$,
  '42501', null, 'a parent cannot write a setup code directly');

select throws_ok(
  $$select public.generate_claim_code('bb100000-0000-0000-0000-000000000001')$$,
  'profile not in caller family',
  'a parent cannot issue a code for another household''s child');

select public.generate_claim_code('aa100000-0000-0000-0000-000000000003') as child_code \gset
select public.generate_claim_code('aa100000-0000-0000-0000-000000000001') as parent_code \gset

select is(length(:'child_code'), 8, 'new codes are 8 characters');

select tests.as_admin();
select ok(
  (select expires_at between now() + interval '7 days' - interval '1 minute'
                         and now() + interval '7 days'
     from public.claim_codes where code = :'child_code'),
  'a child''s code lasts seven days');
select ok(
  (select expires_at between now() + interval '24 hours' - interval '1 minute'
                         and now() + interval '24 hours'
     from public.claim_codes where code = :'parent_code'),
  'a parent''s code lasts 24 hours');

-- The composite key refuses a code whose profile is in another family, even
-- when written by the owner.
select throws_ok(
  $$insert into public.claim_codes (code, family_id, profile_id, expires_at)
    values ('CROSSFAM', '33333333-3333-3333-3333-333333333333',
            'bb100000-0000-0000-0000-000000000001', now() + interval '1 day')$$,
  '23503', null, 'a code cannot name a profile in another family');

-- ---------------------------------------------------------------------------
-- Setup codes: refusals are returned, logged and throttled
-- ---------------------------------------------------------------------------

select tests.auth_as('d1000000-0000-0000-0000-000000000001', true);   -- guesser

select is(public.claim_profile('WRONG001')->>'code', 'P0001',
          'an unknown code is refused with P0001');
select is(current_setting('response.status', true), '400',
          'and PostgREST is told to answer 400');

select tests.as_admin();
select is((select count(*)::int from public.claim_attempts
            where auth_user_id = 'd1000000-0000-0000-0000-000000000001'), 1,
          'the failed attempt is logged, without the code');

select tests.auth_as('d1000000-0000-0000-0000-000000000001', true);
select public.claim_profile('WRONG002');
select public.claim_profile('WRONG003');
select public.claim_profile('WRONG004');
select public.claim_profile('WRONG005');
select is(public.claim_profile(:'child_code')->>'code', 'P0006',
          'after five wrong codes a phone is refused, even with a right one');

select tests.as_admin();
select is((select claimed_at from public.claim_codes where code = :'child_code'), null,
          'and the right code is not used up by the refusal');

-- Fifteen minutes later the same phone may try again.
update public.claim_attempts set attempted_at = now() - interval '16 minutes'
 where auth_user_id = 'd1000000-0000-0000-0000-000000000001';
select tests.auth_as('d1000000-0000-0000-0000-000000000001', true);
select is(public.claim_profile(:'child_code')::text,
          to_json('aa100000-0000-0000-0000-000000000003'::uuid)::text,
          'after the cooldown a right code works, and returns the profile id as before');

-- A hundred failures across all phones in an hour pause everyone.
select tests.as_admin();
insert into public.claim_attempts (auth_user_id)
  select gen_random_uuid() from generate_series(1, 100);
select tests.auth_as('a1000000-0000-0000-0000-000000000001');   -- parent X
select public.generate_claim_code('aa100000-0000-0000-0000-000000000004') as code_x3 \gset
select tests.auth_as('d1000000-0000-0000-0000-000000000002', true);   -- legitimate phone
select is(public.claim_profile(:'code_x3')->>'code', 'P0006',
          'a hundred failures in an hour pause pairing for every phone');

select tests.as_admin();
update public.claim_attempts set attempted_at = now() - interval '2 hours';
select tests.auth_as('d1000000-0000-0000-0000-000000000002', true);
select is(public.claim_profile(:'code_x3')::text,
          to_json('aa100000-0000-0000-0000-000000000004'::uuid)::text,
          'and pairing recovers once the hour has passed');

-- ---------------------------------------------------------------------------
-- Setup codes: consumption and binding are one transaction
-- ---------------------------------------------------------------------------

select tests.auth_as('a1000000-0000-0000-0000-000000000001');
select public.generate_claim_code('aa100000-0000-0000-0000-000000000005') as code_x4 \gset

-- Make the binding itself fail, as any error after consumption would.
select tests.as_admin();
create function tests.refuse_binding() returns trigger language plpgsql as $$
begin
  raise exception 'binding refused for the test';
end $$;
create trigger refuse_binding before update of auth_user_id on public.profiles
  for each row execute function tests.refuse_binding();

select tests.auth_as('d1000000-0000-0000-0000-000000000005', true);
select throws_ok(format($$select public.claim_profile(%L)$$, :'code_x4'),
                 'binding refused for the test',
                 'a binding that fails fails the claim');

select tests.as_admin();
drop trigger refuse_binding on public.profiles;
select is((select claimed_at from public.claim_codes where code = :'code_x4'), null,
          'and the code is still unused, so it can be tried again');

-- ---------------------------------------------------------------------------
-- Setup codes: a profile that moves leaves its push registration behind
-- ---------------------------------------------------------------------------

select tests.auth_as('a1000000-0000-0000-0000-000000000001');   -- parent X, old phone
select public.device_token_register(repeat('e1', 32), 'production');
select public.generate_claim_code('aa100000-0000-0000-0000-000000000001') as code_px \gset

select tests.auth_as('d1000000-0000-0000-0000-000000000004', true);   -- parent X, new phone
select public.claim_profile(:'code_px');

select tests.as_admin();
select is((select count(*)::int from public.device_tokens
            where profile_id = 'aa100000-0000-0000-0000-000000000001'), 0,
          'claiming a profile removes the previous phone''s registration');

-- ---------------------------------------------------------------------------
-- Device tokens: only token-shaped strings
-- ---------------------------------------------------------------------------

select tests.auth_as('d1000000-0000-0000-0000-000000000004');   -- parent X, new phone
select throws_ok(
  $$select public.device_token_register('not-a-token', 'production')$$,
  '22023', null, 'a string that is not an APNs token is refused');
select lives_ok(
  $$select public.device_token_register(repeat('f1', 32), 'production')$$,
  'a 32-byte hex token is accepted');

-- ---------------------------------------------------------------------------
-- Completions and schedule rows stay inside their family
-- ---------------------------------------------------------------------------

select tests.auth_as('a1000000-0000-0000-0000-000000000002');   -- child X1

insert into public.completions (family_id, profile_id, chore_id, due_on, completed_by)
  values ('33333333-3333-3333-3333-333333333333',
          'aa100000-0000-0000-0000-000000000002',
          'cc100000-0000-0000-0000-000000000001', date '2026-11-30',
          'aa100000-0000-0000-0000-000000000003');   -- claims a sibling did it
select tests.as_admin();
select is((select completed_by from public.completions
            where profile_id = 'aa100000-0000-0000-0000-000000000002'
              and due_on = date '2026-11-30'),
          'aa100000-0000-0000-0000-000000000002'::uuid,
          'a child''s own tick is recorded as theirs, whatever the client sent');

select tests.auth_as('d1000000-0000-0000-0000-000000000004');   -- parent X
insert into public.completions (family_id, profile_id, chore_id, due_on, completed_by)
  values ('33333333-3333-3333-3333-333333333333',
          'aa100000-0000-0000-0000-000000000002',
          'cc100000-0000-0000-0000-000000000001', date '2026-12-01',
          null);
select tests.as_admin();
select is((select completed_by from public.completions
            where profile_id = 'aa100000-0000-0000-0000-000000000002'
              and due_on = date '2026-12-01'),
          'aa100000-0000-0000-0000-000000000001'::uuid,
          'a parent ticking for a child is recorded as the parent');

select tests.auth_as('d1000000-0000-0000-0000-000000000004');   -- parent X
select throws_ok(
  $$insert into public.completions (family_id, profile_id, chore_id, due_on)
    values ('33333333-3333-3333-3333-333333333333',
            'aa100000-0000-0000-0000-000000000002',
            'cc100000-0000-0000-0000-000000000002', date '2026-11-30')$$,
  '23503', null, 'a completion cannot name another household''s chore');
select throws_ok(
  $$insert into public.completions (family_id, profile_id, chore_id, due_on)
    values ('33333333-3333-3333-3333-333333333333',
            'bb100000-0000-0000-0000-000000000001',
            'cc100000-0000-0000-0000-000000000001', date '2026-11-30')$$,
  '23503', null, 'nor another household''s child');
select throws_ok(
  $$insert into public.schedule_entries (family_id, profile_id, chore_id, weekday, valid_from)
    values ('33333333-3333-3333-3333-333333333333',
            'bb100000-0000-0000-0000-000000000001',
            'cc100000-0000-0000-0000-000000000001', 1, date '2026-11-30')$$,
  '23503', null, 'a schedule row cannot name another household''s child');
select lives_ok(
  $$insert into public.schedule_entries (family_id, profile_id, chore_id, weekday, valid_from)
    values ('33333333-3333-3333-3333-333333333333',
            'aa100000-0000-0000-0000-000000000002',
            'cc100000-0000-0000-0000-000000000001', 1, date '2026-11-30')$$,
  'while one inside the household is fine');

-- ---------------------------------------------------------------------------
-- Timezones
-- ---------------------------------------------------------------------------

select tests.auth_as('e1000000-0000-0000-0000-000000000001');   -- new parent, signed in
select public.create_family('Household Z', 'Parent Z', 'Mars/Olympus_Mons') as family_z \gset
select tests.as_admin();
select is((select timezone from public.families where id = :'family_z'),
          'Europe/Helsinki',
          'a family started with an unknown timezone falls back to Helsinki');

select tests.auth_as('d1000000-0000-0000-0000-000000000004');   -- parent X
select throws_ok(
  $$update public.families set timezone = 'Mars/Olympus_Mons'
     where id = '33333333-3333-3333-3333-333333333333'$$,
  '22023', null, 'a parent cannot set an unknown timezone');
select lives_ok(
  $$update public.families set timezone = 'America/New_York'
     where id = '33333333-3333-3333-3333-333333333333'$$,
  'a real one is fine');

-- The reminder query across New York's clocks going back (2026-11-01 06:00 UTC)
-- with a family in another zone beside it.
select tests.as_admin();
select lives_ok(
  $$select * from public.evening_reminder_work(timestamptz '2026-11-01 05:30+00')$$,
  'the evening reminder runs just before a daylight-saving change');
select lives_ok(
  $$select * from public.evening_reminder_work(timestamptz '2026-11-01 06:30+00')$$,
  'and just after it');

select * from finish();
rollback;
