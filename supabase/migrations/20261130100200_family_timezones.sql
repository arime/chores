-- A family's timezone must be one Postgres knows: one unknown name would abort
-- the evening reminder for every family. create_family() falls back to
-- Europe/Helsinki for an unknown name, any other write of one is refused, and
-- existing ones are moved to Europe/Helsinki.

create or replace function public.is_valid_timezone(p_name text)
returns boolean language sql stable set search_path = pg_catalog
as $$
  select exists (select 1 from pg_catalog.pg_timezone_names where name = p_name)
$$;

do $$
declare v_count int;
begin
  update public.families set timezone = 'Europe/Helsinki'
   where not public.is_valid_timezone(timezone);
  get diagnostics v_count = row_count;
  if v_count > 0 then
    raise notice 'moved % families with an unknown timezone to Europe/Helsinki', v_count;
  end if;
end $$;

create or replace function public.families_check_timezone()
returns trigger language plpgsql set search_path = public
as $$
begin
  if not public.is_valid_timezone(new.timezone) then
    raise exception 'unknown timezone: %', new.timezone using errcode = '22023';
  end if;
  return new;
end $$;

create trigger families_check_timezone
  before insert or update of timezone on public.families
  for each row execute function public.families_check_timezone();

create or replace function public.create_family(
  family_name text,
  parent_name text,
  family_timezone text default 'Europe/Helsinki')
returns uuid language plpgsql security definer set search_path = public
as $$
declare v_family_id uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if public.is_anonymous_caller() then
    raise exception 'parents must sign in' using errcode = 'P0004';
  end if;
  if exists (select 1 from public.profiles where auth_user_id = auth.uid()) then
    raise exception 'caller already has a profile';
  end if;

  insert into public.families (name, timezone)
    values (family_name,
            case when public.is_valid_timezone(family_timezone) then family_timezone
                 else 'Europe/Helsinki' end)
    returning id into v_family_id;

  insert into public.profiles (family_id, auth_user_id, display_name, role, color, sort_order)
    values (v_family_id, auth.uid(), parent_name, 'parent', '#4C8BF5', 0);

  return v_family_id;
end $$;
