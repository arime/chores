-- Setup codes: bound to their family, limited in guesses, consumed once.
--
-- 1. Only the RPCs write claim_codes, and a code's profile must be in its
--    family (composite key, checked again on redemption).
-- 2. Wrong guesses are limited: 5 per phone in 15 minutes, 100 overall in an
--    hour, then P0006. Claims serialise on an advisory lock so parallel
--    requests cannot all pass the count. Refusals are returned with
--    response.status 400 and a PostgREST-shaped body rather than raised, so the
--    attempt log survives; the shipped client reads P0001-P0003 as before.
-- 3. New codes are 8 characters. A parent's lasts 24 hours, a child's 7 days.
-- 4. A code is consumed in the same transaction as the binding.
--
-- A profile that moves to a new phone drops the old phone's push registration.

-- ---------------------------------------------------------------------------
-- 1. Codes belong to their profile's family, and only the RPCs write them
-- ---------------------------------------------------------------------------

alter table public.profiles
  add constraint profiles_id_family_key unique (id, family_id);

-- Codes whose profile is in another family cannot be legitimate.
do $$
declare v_count int;
begin
  delete from public.claim_codes c
   using public.profiles p
   where p.id = c.profile_id and p.family_id <> c.family_id;
  get diagnostics v_count = row_count;
  if v_count > 0 then
    raise notice 'deleted % setup codes whose profile was in another family', v_count;
  end if;
end $$;

alter table public.claim_codes
  add constraint claim_codes_profile_family_fkey
  foreign key (profile_id, family_id) references public.profiles (id, family_id)
  on delete cascade;

drop policy claim_codes_all on public.claim_codes;
revoke all on public.claim_codes from authenticated, anon;
-- RLS with no policy: only the SECURITY DEFINER functions reach it.

-- ---------------------------------------------------------------------------
-- 2. The attempt log
-- ---------------------------------------------------------------------------

create table public.claim_attempts (
  id           bigint generated always as identity primary key,
  auth_user_id uuid not null,
  attempted_at timestamptz not null default now()
);
create index claim_attempts_user_idx on public.claim_attempts (auth_user_id, attempted_at);
create index claim_attempts_time_idx on public.claim_attempts (attempted_at);

alter table public.claim_attempts enable row level security;
revoke all on public.claim_attempts from authenticated, anon;

-- A refusal that looks like a PostgREST error but does not roll back.
create or replace function public.claim_refusal(p_code text, p_message text)
returns json language plpgsql set search_path = public
as $$
begin
  perform set_config('response.status', '400', true);
  return json_build_object('code', p_code, 'message', p_message,
                           'details', null, 'hint', null);
end $$;
revoke execute on function public.claim_refusal(text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Longer codes, shorter-lived for parents
-- ---------------------------------------------------------------------------

create or replace function public.generate_claim_code(p_profile_id uuid)
returns text language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_code text;
  v_bytes bytea;
  v_family uuid;
  v_role text;
  -- No I, O, 0 or 1; 32 symbols, so byte % 32 is unbiased.
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if not public.is_parent() then
    raise exception 'only a parent may generate claim codes';
  end if;

  select family_id, role into v_family, v_role from public.profiles where id = p_profile_id;
  if v_family is null or v_family <> public.current_family_id() then
    raise exception 'profile not in caller family';
  end if;

  loop
    v_code := '';
    v_bytes := extensions.gen_random_bytes(8);
    for i in 1..8 loop
      v_code := v_code || substr(v_alphabet, 1 + (get_byte(v_bytes, i - 1) % 32), 1);
    end loop;
    exit when not exists (select 1 from public.claim_codes where code = v_code);
  end loop;

  -- Issuing a new code invalidates any outstanding unclaimed one.
  delete from public.claim_codes where profile_id = p_profile_id and claimed_at is null;

  insert into public.claim_codes (code, family_id, profile_id, expires_at)
    values (v_code, v_family, p_profile_id,
            now() + case when v_role = 'parent' then interval '24 hours'
                          else interval '7 days' end);

  return v_code;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Redemption: throttled, atomic, family-checked
--
-- Returns json instead of uuid; PostgREST sends both the same on success.
-- ---------------------------------------------------------------------------

drop function public.claim_profile(text);

create function public.claim_profile(p_code text)
returns json language plpgsql security definer set search_path = public
as $$
declare
  v_norm    text := upper(trim(p_code));
  v_code    public.claim_codes;
  v_profile public.profiles;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if exists (select 1 from public.profiles where auth_user_id = auth.uid()) then
    raise exception 'device already claimed';
  end if;

  -- One claim at a time, so each count includes the attempts before it.
  perform pg_advisory_xact_lock(hashtext('public.claim_profile'));

  -- Before the code is looked at, and not itself logged.
  if (select count(*) from public.claim_attempts
       where auth_user_id = auth.uid()
         and attempted_at > now() - interval '15 minutes') >= 5
     or (select count(*) from public.claim_attempts
          where attempted_at > now() - interval '1 hour') >= 100 then
    return public.claim_refusal('P0006', 'too many attempts');
  end if;

  -- One statement, so of two racing callers exactly one wins.
  update public.claim_codes
     set claimed_at = now()
   where code = v_norm and claimed_at is null and expires_at >= now()
  returning * into v_code;

  if not found then
    insert into public.claim_attempts (auth_user_id) values (auth.uid());
    delete from public.claim_attempts where attempted_at < now() - interval '1 day';

    select * into v_code from public.claim_codes where code = v_norm;
    if v_code.code is null then
      return public.claim_refusal('P0001', 'unknown code');
    elsif v_code.claimed_at is not null then
      return public.claim_refusal('P0002', 'code already used');
    else
      return public.claim_refusal('P0003', 'code expired');
    end if;
  end if;

  select * into v_profile from public.profiles where id = v_code.profile_id for update;
  -- Also guaranteed by the foreign key; raising rolls back the consumption.
  if v_profile.id is null or v_profile.family_id <> v_code.family_id then
    raise exception 'code does not belong to its profile''s family';
  end if;

  perform set_config('app.allow_claim', 'on', true);
  update public.profiles set auth_user_id = auth.uid() where id = v_profile.id;

  delete from public.device_tokens where profile_id = v_profile.id;

  return to_json(v_profile.id);
end $$;

grant execute on function public.claim_profile(text) to authenticated;
