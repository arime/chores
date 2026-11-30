-- Only lowercase hex of 32 to 100 bytes registers as an APNs token (32 today;
-- Apple says it may grow). Taking a token over from another parent stays
-- possible, so a phone that changes hands moves its registration with it.

create or replace function public.device_token_register(p_token text, p_environment text)
returns void language plpgsql security definer set search_path = public
as $$
declare
  v_profile public.profiles%rowtype;
begin
  select * into v_profile from public.profiles where auth_user_id = auth.uid();
  if v_profile.id is null or v_profile.role <> 'parent' then
    raise exception 'only a parent may register a device' using errcode = 'P0005';
  end if;
  if p_token !~ '^([0-9a-f]{2}){32,100}$' then
    raise exception 'not an APNs device token' using errcode = '22023';
  end if;

  insert into public.device_tokens (token, family_id, profile_id, environment)
  values (p_token, v_profile.family_id, v_profile.id, p_environment)
  on conflict (token) do update
    set family_id   = excluded.family_id,
        profile_id  = excluded.profile_id,
        environment = excluded.environment,
        updated_at  = now();
end $$;
