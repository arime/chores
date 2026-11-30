-- The schema as of version 1.3, in one file.
--
-- Seventeen migrations (2026-08-10 to 2026-09-21) were squashed into this one
-- with `supabase migration squash` on 2026-11-30. It keeps the version of the
-- last of them, 20260921100000, so the hosted project's history only had to
-- mark the older sixteen as reverted. A database built from this file is the
-- same schema those seventeen built; the pgTAP suite in supabase/tests checks
-- it. Everything below the cron job is a schema dump, so the reasoning that
-- used to sit beside each statement is summarised here instead.
--
-- Tenancy. Every table carries family_id and every policy scopes to the
-- caller's family. current_profile_id(), current_family_id() and is_parent()
-- are SECURITY DEFINER because they are called from policies on profiles,
-- which would otherwise recurse.
--
-- Identity. Each phone signs in (anonymously, or with Apple for a parent who
-- starts a family) and is bound to one profile through auth_user_id. Only
-- claim_profile() may set that column: a trigger refuses any other writer.
-- The first parent of a family must sign in with Apple, so every family has a
-- seat that survives a lost phone; children and further parents join with a
-- one-time setup code.
--
-- Grants mirror policies. RLS decides which rows a caller may touch, the
-- table grants decide whether it may touch the table at all, and every table
-- spells its grants out rather than trusting Supabase's default privileges,
-- which have changed once already. Functions are executable by PUBLIC unless
-- revoked, so the service-role-only ones revoke explicitly.
--
-- Completions are keyed by (profile_id, chore_id, due_on), never by a
-- schedule row, so the template can change without corrupting history and an
-- offline outbox can replay inserts blindly. A completion is created or
-- deleted, never updated. completed_by is set null when that profile goes,
-- because the child's history is the data worth keeping.
--
-- The schedule has history. schedule_entries is the current template, each
-- row with its first day; a removed row moves to schedule_entry_history with
-- its last. chores.archived_on and chores.is_archived are kept in step by a
-- trigger. "Today" is always the family's day, from families.timezone.
--
-- Reminders. Children's are scheduled on their own phone from the times in
-- profiles. A parent's evening reminder is sent by the server:
-- evening_reminder_work() claims whoever is due and returns their phones'
-- APNs tokens (device_tokens) to the evening-reminder Edge Function, which
-- the cron job at the end of this file calls every five minutes. The claim
-- comes before the send, so a reminder never arrives twice.
--
-- Compatibility. A TestFlight build talks to production, and the store build
-- can be installed at any time, so every later migration must keep the
-- shipped client working: expand, never contract. docs/RELEASING.md has the
-- rule and how to check it.

-- The dump sets these for itself; check_function_bodies is off because some
-- functions refer to tables created further down.
set check_function_bodies = false;

CREATE EXTENSION IF NOT EXISTS "pg_cron" WITH SCHEMA "pg_catalog";

CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";

COMMENT ON SCHEMA "public" IS 'standard public schema';

CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";

CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";

CREATE EXTENSION IF NOT EXISTS "pgtap" WITH SCHEMA "extensions";

CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";

CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";

CREATE OR REPLACE FUNCTION "public"."chores_sync_archived"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if tg_op = 'INSERT' then
    if new.archived_on is not null then
      new.is_archived := true;
    elsif new.is_archived then
      new.archived_on := public.family_today(new.family_id);
    end if;
  elsif new.archived_on is distinct from old.archived_on then
    new.is_archived := new.archived_on is not null;
  elsif new.is_archived is distinct from old.is_archived then
    new.archived_on := case when new.is_archived then public.family_today(new.family_id) end;
  end if;
  return new;
end $$;

ALTER FUNCTION "public"."chores_sync_archived"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."claim_profile"("p_code" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_norm text := upper(trim(p_code));
  v_profile_id uuid;
  v_expires timestamptz;
  v_claimed timestamptz;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if exists (select 1 from public.profiles where auth_user_id = auth.uid()) then
    raise exception 'device already claimed';
  end if;

  select profile_id, expires_at, claimed_at
    into v_profile_id, v_expires, v_claimed
    from public.claim_codes where code = v_norm;

  if v_profile_id is null then
    raise exception 'unknown code' using errcode = 'P0001';
  end if;
  if v_claimed is not null then
    raise exception 'code already used' using errcode = 'P0002';
  end if;
  if v_expires < now() then
    raise exception 'code expired' using errcode = 'P0003';
  end if;

  perform set_config('app.allow_claim', 'on', true);
  update public.profiles set auth_user_id = auth.uid() where id = v_profile_id;
  update public.claim_codes set claimed_at = now() where code = v_norm;

  return v_profile_id;
end $$;

ALTER FUNCTION "public"."claim_profile"("p_code" "text") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."create_family"("family_name" "text", "parent_name" "text", "family_timezone" "text" DEFAULT 'Europe/Helsinki'::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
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
    values (family_name, family_timezone)
    returning id into v_family_id;

  insert into public.profiles (family_id, auth_user_id, display_name, role, color, sort_order)
    values (v_family_id, auth.uid(), parent_name, 'parent', '#4C8BF5', 0);

  return v_family_id;
end $$;

ALTER FUNCTION "public"."create_family"("family_name" "text", "parent_name" "text", "family_timezone" "text") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."current_family_id"() RETURNS "uuid"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$ select family_id from public.profiles where auth_user_id = auth.uid() limit 1 $$;

ALTER FUNCTION "public"."current_family_id"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."current_profile_id"() RETURNS "uuid"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$ select id from public.profiles where auth_user_id = auth.uid() limit 1 $$;

ALTER FUNCTION "public"."current_profile_id"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."delete_account"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = 'P0005';
  end if;

  -- A caller with no profile may still delete their account: they signed in and
  -- never joined a family, which is exactly when someone changes their mind.
  if exists (select 1 from public.profiles where auth_user_id = auth.uid()) then
    perform public.leave_family();
  end if;

  delete from auth.users where id = auth.uid();
end $$;

ALTER FUNCTION "public"."delete_account"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."delete_child"("p_profile_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_family_id uuid;
  v_role text;
begin
  if not public.is_parent() then
    raise exception 'only a parent may delete a child' using errcode = 'P0005';
  end if;

  select family_id, role into v_family_id, v_role
    from public.profiles where id = p_profile_id;

  if v_family_id is null or v_family_id <> public.current_family_id() then
    raise exception 'profile not in caller family' using errcode = 'P0005';
  end if;
  if v_role <> 'child' then
    raise exception 'only a child may be deleted' using errcode = 'P0005';
  end if;

  delete from public.profiles where id = p_profile_id;
end $$;

ALTER FUNCTION "public"."delete_child"("p_profile_id" "uuid") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."device_token_forget"("p_token" "text") RETURNS "void"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  delete from public.device_tokens
   where token = p_token
     and profile_id = public.current_profile_id();
$$;

ALTER FUNCTION "public"."device_token_forget"("p_token" "text") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."device_token_register"("p_token" "text", "p_environment" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_profile public.profiles%rowtype;
begin
  select * into v_profile from public.profiles where auth_user_id = auth.uid();
  if v_profile.id is null or v_profile.role <> 'parent' then
    raise exception 'only a parent may register a device' using errcode = 'P0005';
  end if;

  insert into public.device_tokens (token, family_id, profile_id, environment)
  values (p_token, v_profile.family_id, v_profile.id, p_environment)
  on conflict (token) do update
    set family_id   = excluded.family_id,
        profile_id  = excluded.profile_id,
        environment = excluded.environment,
        updated_at  = now();
end $$;

ALTER FUNCTION "public"."device_token_register"("p_token" "text", "p_environment" "text") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."device_tokens_forget"("p_tokens" "text"[]) RETURNS "void"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  delete from public.device_tokens where token = any(p_tokens);
$$;

ALTER FUNCTION "public"."device_tokens_forget"("p_tokens" "text"[]) OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."evening_reminder_record"("p_profile_id" "uuid", "p_local_date" "date", "p_sent_at" timestamp with time zone, "p_failure" "text") RETURNS "void"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  update public.evening_reminder_sends
     set sent_at = p_sent_at, failure = p_failure
   where profile_id = p_profile_id and local_date = p_local_date;
$$;

ALTER FUNCTION "public"."evening_reminder_record"("p_profile_id" "uuid", "p_local_date" "date", "p_sent_at" timestamp with time zone, "p_failure" "text") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."evening_reminder_work"("p_now" timestamp with time zone DEFAULT "now"()) RETURNS TABLE("profile_id" "uuid", "local_date" "date", "undone_count" integer, "token" "text", "environment" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
#variable_conflict use_column
begin
  return query
  with due as (
    select p.id                                       as profile_id,
           (p_now at time zone f.timezone)::date      as local_date,
           f.id                                       as family_id
      from public.profiles p
      join public.families f on f.id = p.family_id
     where p.role = 'parent'
       and p.evening_reminder_at is not null
       -- The hour after the configured time, on timestamps rather than times so
       -- a 23:30 setting is clipped at midnight instead of wrapping.
       and (p_now at time zone f.timezone)
             >= (p_now at time zone f.timezone)::date + p.evening_reminder_at
       and (p_now at time zone f.timezone)
             <  (p_now at time zone f.timezone)::date + p.evening_reminder_at + interval '1 hour'
       and not exists (select 1 from public.evening_reminder_sends s
                        where s.profile_id = p.id
                          and s.local_date = (p_now at time zone f.timezone)::date)
  ),
  claimed as (
    insert into public.evening_reminder_sends (profile_id, local_date, undone_count, device_count)
    select d.profile_id,
           d.local_date,
           public.family_undone_count(d.family_id, d.local_date),
           (select count(*) from public.device_tokens t where t.profile_id = d.profile_id)
      from due d
     where public.family_undone_count(d.family_id, d.local_date) > 0
    returning evening_reminder_sends.profile_id,
              evening_reminder_sends.local_date,
              evening_reminder_sends.undone_count
  )
  select c.profile_id, c.local_date, c.undone_count, t.token, t.environment
    from claimed c
    join public.device_tokens t on t.profile_id = c.profile_id;
end $$;

ALTER FUNCTION "public"."evening_reminder_work"("p_now" timestamp with time zone) OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."family_today"("p_family_id" "uuid") RETURNS "date"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select (now() at time zone f.timezone)::date from public.families f where f.id = p_family_id
$$;

ALTER FUNCTION "public"."family_today"("p_family_id" "uuid") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."family_undone_count"("p_family_id" "uuid", "p_date" "date") RETURNS integer
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select count(*)::int
    from public.schedule_entries_all se
    join public.chores   c on c.id = se.chore_id
                          and (c.archived_on is null or c.archived_on > p_date)
    join public.profiles p on p.id = se.profile_id and p.role = 'child'
   where se.family_id = p_family_id
     and se.weekday = extract(isodow from p_date)
     and se.valid_from <= p_date
     and (se.valid_until is null or se.valid_until > p_date)
     and not exists (select 1 from public.completions co
                      where co.profile_id = se.profile_id
                        and co.chore_id   = se.chore_id
                        and co.due_on     = p_date);
$$;

ALTER FUNCTION "public"."family_undone_count"("p_family_id" "uuid", "p_date" "date") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."generate_claim_code"("p_profile_id" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions'
    AS $$
declare
  v_code text;
  v_bytes bytea;
  v_family uuid;
  -- Unambiguous alphabet: no I, O, 0 or 1.
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if not public.is_parent() then
    raise exception 'only a parent may generate claim codes';
  end if;

  select family_id into v_family from public.profiles where id = p_profile_id;
  if v_family is null or v_family <> public.current_family_id() then
    raise exception 'profile not in caller family';
  end if;

  loop
    v_code := '';
    v_bytes := extensions.gen_random_bytes(6);
    for i in 1..6 loop
      v_code := v_code || substr(v_alphabet, 1 + (get_byte(v_bytes, i - 1) % 32), 1);
    end loop;
    exit when not exists (select 1 from public.claim_codes where code = v_code);
  end loop;

  -- Issuing a new code invalidates any outstanding unclaimed one.
  delete from public.claim_codes where profile_id = p_profile_id and claimed_at is null;

  insert into public.claim_codes (code, family_id, profile_id, expires_at)
    values (v_code, v_family, p_profile_id, now() + interval '7 days');

  return v_code;
end $$;

ALTER FUNCTION "public"."generate_claim_code"("p_profile_id" "uuid") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."is_anonymous_caller"() RETURNS boolean
    LANGUAGE "sql" STABLE
    AS $$ select coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) $$;

ALTER FUNCTION "public"."is_anonymous_caller"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."is_parent"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$ select exists (
  select 1 from public.profiles
  where auth_user_id = auth.uid() and role = 'parent') $$;

ALTER FUNCTION "public"."is_parent"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."leave_family"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_profile_id uuid;
  v_family_id uuid;
  v_other_parents int;
begin
  select id, family_id into v_profile_id, v_family_id
    from public.profiles where auth_user_id = auth.uid();
  if v_profile_id is null then
    raise exception 'caller has no profile' using errcode = 'P0005';
  end if;

  select count(*) into v_other_parents
    from public.profiles
    where family_id = v_family_id and role = 'parent' and id <> v_profile_id;

  if v_other_parents = 0 then
    -- Last parent out deletes the family; the cascades clear profiles, chores,
    -- schedule entries, completions and claim codes.
    delete from public.families where id = v_family_id;
  else
    delete from public.profiles where id = v_profile_id;
  end if;
end $$;

ALTER FUNCTION "public"."leave_family"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."prevent_auth_user_id_change"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if new.auth_user_id is distinct from old.auth_user_id
     and coalesce(current_setting('app.allow_claim', true), '') <> 'on' then
    raise exception 'auth_user_id may only be set by claim_profile()';
  end if;
  return new;
end $$;

ALTER FUNCTION "public"."prevent_auth_user_id_change"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."profiles_default_reminders"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if new.role = 'parent' then
    new.evening_reminder_at   := coalesce(new.evening_reminder_at, time '21:00');
    new.afternoon_reminder_at := null;
  else
    new.afternoon_reminder_at := coalesce(new.afternoon_reminder_at, time '15:00');
    new.evening_reminder_at   := coalesce(new.evening_reminder_at,   time '20:00');
  end if;
  return new;
end $$;

ALTER FUNCTION "public"."profiles_default_reminders"() OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."schedule_copy_day"("p_family_id" "uuid", "p_from" integer, "p_to" integer[], "p_today" "date") RETURNS "void"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
declare
  v_target int;
  v_entry  record;
begin
  foreach v_target in array p_to loop
    continue when v_target = p_from;

    for v_entry in
      select id from public.schedule_entries
       where family_id = p_family_id and weekday = v_target
    loop
      perform public.schedule_entry_remove(v_entry.id, p_today);
    end loop;

    for v_entry in
      select profile_id, chore_id from public.schedule_entries
       where family_id = p_family_id and weekday = p_from
    loop
      perform public.schedule_entry_add(p_family_id, v_entry.profile_id, v_entry.chore_id,
                                        v_target, p_today);
    end loop;
  end loop;
end $$;

ALTER FUNCTION "public"."schedule_copy_day"("p_family_id" "uuid", "p_from" integer, "p_to" integer[], "p_today" "date") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."schedule_entries_default_valid_from"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if new.valid_from is null then
    new.valid_from := public.family_today(new.family_id);
  end if;
  return new;
end $$;

ALTER FUNCTION "public"."schedule_entries_default_valid_from"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";

CREATE TABLE IF NOT EXISTS "public"."schedule_entries" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "family_id" "uuid" NOT NULL,
    "profile_id" "uuid" NOT NULL,
    "chore_id" "uuid" NOT NULL,
    "weekday" smallint NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "valid_from" "date" NOT NULL,
    CONSTRAINT "schedule_entries_weekday_check" CHECK ((("weekday" >= 1) AND ("weekday" <= 7)))
);

ALTER TABLE "public"."schedule_entries" OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."schedule_entry_add"("p_family_id" "uuid", "p_profile_id" "uuid", "p_chore_id" "uuid", "p_weekday" integer, "p_today" "date") RETURNS "public"."schedule_entries"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
declare
  v_row  public.schedule_entries;
  v_past public.schedule_entry_history;
begin
  select * into v_row from public.schedule_entries
   where profile_id = p_profile_id and chore_id = p_chore_id and weekday = p_weekday;
  if found then return v_row; end if;

  delete from public.schedule_entry_history
   where id = (select id from public.schedule_entry_history
                where profile_id = p_profile_id and chore_id = p_chore_id
                  and weekday = p_weekday and valid_until = p_today
                limit 1)
  returning * into v_past;
  if found then
    insert into public.schedule_entries (id, family_id, profile_id, chore_id, weekday, valid_from, created_at)
    values (v_past.id, v_past.family_id, v_past.profile_id, v_past.chore_id, v_past.weekday,
            v_past.valid_from, v_past.created_at)
    returning * into v_row;
    return v_row;
  end if;

  insert into public.schedule_entries (family_id, profile_id, chore_id, weekday, valid_from)
  values (p_family_id, p_profile_id, p_chore_id, p_weekday, p_today)
  returning * into v_row;
  return v_row;
end $$;

ALTER FUNCTION "public"."schedule_entry_add"("p_family_id" "uuid", "p_profile_id" "uuid", "p_chore_id" "uuid", "p_weekday" integer, "p_today" "date") OWNER TO "postgres";

CREATE OR REPLACE FUNCTION "public"."schedule_entry_remove"("p_id" "uuid", "p_today" "date") RETURNS "void"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
begin
  delete from public.schedule_entries where id = p_id and valid_from >= p_today;
  if found then return; end if;

  with moved as (
    delete from public.schedule_entries where id = p_id returning *
  )
  insert into public.schedule_entry_history
    (id, family_id, profile_id, chore_id, weekday, valid_from, valid_until, created_at)
  select id, family_id, profile_id, chore_id, weekday, valid_from, p_today, created_at
    from moved;
end $$;

ALTER FUNCTION "public"."schedule_entry_remove"("p_id" "uuid", "p_today" "date") OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."chores" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "family_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "icon" "text",
    "points" integer,
    "is_archived" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "archived_on" "date"
);

ALTER TABLE "public"."chores" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."claim_codes" (
    "code" "text" NOT NULL,
    "family_id" "uuid" NOT NULL,
    "profile_id" "uuid" NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "claimed_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);

ALTER TABLE "public"."claim_codes" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."completions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "family_id" "uuid" NOT NULL,
    "profile_id" "uuid" NOT NULL,
    "chore_id" "uuid" NOT NULL,
    "due_on" "date" NOT NULL,
    "completed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "completed_by" "uuid"
);

ALTER TABLE "public"."completions" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."device_tokens" (
    "token" "text" NOT NULL,
    "family_id" "uuid" NOT NULL,
    "profile_id" "uuid" NOT NULL,
    "environment" "text" NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "device_tokens_environment_check" CHECK (("environment" = ANY (ARRAY['development'::"text", 'production'::"text"])))
);

ALTER TABLE "public"."device_tokens" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."evening_reminder_sends" (
    "profile_id" "uuid" NOT NULL,
    "local_date" "date" NOT NULL,
    "claimed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "sent_at" timestamp with time zone,
    "undone_count" integer NOT NULL,
    "device_count" integer NOT NULL,
    "failure" "text"
);

ALTER TABLE "public"."evening_reminder_sends" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."families" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "timezone" "text" DEFAULT 'Europe/Helsinki'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);

ALTER TABLE "public"."families" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."profiles" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "family_id" "uuid" NOT NULL,
    "auth_user_id" "uuid",
    "display_name" "text" NOT NULL,
    "role" "text" NOT NULL,
    "color" "text" DEFAULT '#4C8BF5'::"text" NOT NULL,
    "sort_order" integer DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "afternoon_reminder_at" time without time zone,
    "evening_reminder_at" time without time zone,
    CONSTRAINT "profiles_role_check" CHECK (("role" = ANY (ARRAY['parent'::"text", 'child'::"text"])))
);

ALTER TABLE "public"."profiles" OWNER TO "postgres";

CREATE TABLE IF NOT EXISTS "public"."schedule_entry_history" (
    "id" "uuid" NOT NULL,
    "family_id" "uuid" NOT NULL,
    "profile_id" "uuid" NOT NULL,
    "chore_id" "uuid" NOT NULL,
    "weekday" smallint NOT NULL,
    "valid_from" "date" NOT NULL,
    "valid_until" "date" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "closed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "schedule_entry_history_range" CHECK (("valid_until" > "valid_from")),
    CONSTRAINT "schedule_entry_history_weekday_check" CHECK ((("weekday" >= 1) AND ("weekday" <= 7)))
);

ALTER TABLE "public"."schedule_entry_history" OWNER TO "postgres";

CREATE OR REPLACE VIEW "public"."schedule_entries_all" WITH ("security_invoker"='true') AS
 SELECT "schedule_entries"."id",
    "schedule_entries"."family_id",
    "schedule_entries"."profile_id",
    "schedule_entries"."chore_id",
    "schedule_entries"."weekday",
    "schedule_entries"."valid_from",
    NULL::"date" AS "valid_until",
    "schedule_entries"."created_at"
   FROM "public"."schedule_entries"
UNION ALL
 SELECT "schedule_entry_history"."id",
    "schedule_entry_history"."family_id",
    "schedule_entry_history"."profile_id",
    "schedule_entry_history"."chore_id",
    "schedule_entry_history"."weekday",
    "schedule_entry_history"."valid_from",
    "schedule_entry_history"."valid_until",
    "schedule_entry_history"."created_at"
   FROM "public"."schedule_entry_history";

ALTER VIEW "public"."schedule_entries_all" OWNER TO "postgres";

ALTER TABLE ONLY "public"."chores"
    ADD CONSTRAINT "chores_pkey" PRIMARY KEY ("id");

ALTER TABLE ONLY "public"."claim_codes"
    ADD CONSTRAINT "claim_codes_pkey" PRIMARY KEY ("code");

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_pkey" PRIMARY KEY ("id");

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_profile_id_chore_id_due_on_key" UNIQUE ("profile_id", "chore_id", "due_on");

ALTER TABLE ONLY "public"."device_tokens"
    ADD CONSTRAINT "device_tokens_pkey" PRIMARY KEY ("token");

ALTER TABLE ONLY "public"."evening_reminder_sends"
    ADD CONSTRAINT "evening_reminder_sends_pkey" PRIMARY KEY ("profile_id", "local_date");

ALTER TABLE ONLY "public"."families"
    ADD CONSTRAINT "families_pkey" PRIMARY KEY ("id");

ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_auth_user_id_key" UNIQUE ("auth_user_id");

ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_pkey" PRIMARY KEY ("id");

ALTER TABLE ONLY "public"."schedule_entries"
    ADD CONSTRAINT "schedule_entries_pkey" PRIMARY KEY ("id");

ALTER TABLE ONLY "public"."schedule_entries"
    ADD CONSTRAINT "schedule_entries_profile_id_chore_id_weekday_key" UNIQUE ("profile_id", "chore_id", "weekday");

ALTER TABLE ONLY "public"."schedule_entry_history"
    ADD CONSTRAINT "schedule_entry_history_pkey" PRIMARY KEY ("id");

CREATE INDEX "chores_family_idx" ON "public"."chores" USING "btree" ("family_id");

CREATE INDEX "claim_codes_profile_idx" ON "public"."claim_codes" USING "btree" ("profile_id");

CREATE INDEX "completions_family_due_idx" ON "public"."completions" USING "btree" ("family_id", "due_on");

CREATE INDEX "device_tokens_profile_idx" ON "public"."device_tokens" USING "btree" ("profile_id");

CREATE INDEX "profiles_family_idx" ON "public"."profiles" USING "btree" ("family_id");

CREATE INDEX "schedule_entries_family_idx" ON "public"."schedule_entries" USING "btree" ("family_id");

CREATE INDEX "schedule_entry_history_family_idx" ON "public"."schedule_entry_history" USING "btree" ("family_id", "valid_until");

CREATE OR REPLACE TRIGGER "chores_sync_archived" BEFORE INSERT OR UPDATE ON "public"."chores" FOR EACH ROW EXECUTE FUNCTION "public"."chores_sync_archived"();

CREATE OR REPLACE TRIGGER "profiles_default_reminders" BEFORE INSERT ON "public"."profiles" FOR EACH ROW EXECUTE FUNCTION "public"."profiles_default_reminders"();

CREATE OR REPLACE TRIGGER "profiles_lock_auth_user_id" BEFORE UPDATE ON "public"."profiles" FOR EACH ROW EXECUTE FUNCTION "public"."prevent_auth_user_id_change"();

CREATE OR REPLACE TRIGGER "schedule_entries_default_valid_from" BEFORE INSERT ON "public"."schedule_entries" FOR EACH ROW EXECUTE FUNCTION "public"."schedule_entries_default_valid_from"();

ALTER TABLE ONLY "public"."chores"
    ADD CONSTRAINT "chores_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."claim_codes"
    ADD CONSTRAINT "claim_codes_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."claim_codes"
    ADD CONSTRAINT "claim_codes_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_chore_id_fkey" FOREIGN KEY ("chore_id") REFERENCES "public"."chores"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_completed_by_fkey" FOREIGN KEY ("completed_by") REFERENCES "public"."profiles"("id") ON DELETE SET NULL;

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."completions"
    ADD CONSTRAINT "completions_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."device_tokens"
    ADD CONSTRAINT "device_tokens_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."device_tokens"
    ADD CONSTRAINT "device_tokens_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."evening_reminder_sends"
    ADD CONSTRAINT "evening_reminder_sends_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_auth_user_id_fkey" FOREIGN KEY ("auth_user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;

ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entries"
    ADD CONSTRAINT "schedule_entries_chore_id_fkey" FOREIGN KEY ("chore_id") REFERENCES "public"."chores"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entries"
    ADD CONSTRAINT "schedule_entries_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entries"
    ADD CONSTRAINT "schedule_entries_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entry_history"
    ADD CONSTRAINT "schedule_entry_history_chore_id_fkey" FOREIGN KEY ("chore_id") REFERENCES "public"."chores"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entry_history"
    ADD CONSTRAINT "schedule_entry_history_family_id_fkey" FOREIGN KEY ("family_id") REFERENCES "public"."families"("id") ON DELETE CASCADE;

ALTER TABLE ONLY "public"."schedule_entry_history"
    ADD CONSTRAINT "schedule_entry_history_profile_id_fkey" FOREIGN KEY ("profile_id") REFERENCES "public"."profiles"("id") ON DELETE CASCADE;

ALTER TABLE "public"."chores" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "chores_select" ON "public"."chores" FOR SELECT USING (("family_id" = "public"."current_family_id"()));

CREATE POLICY "chores_write" ON "public"."chores" USING ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"())) WITH CHECK ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"()));

ALTER TABLE "public"."claim_codes" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "claim_codes_all" ON "public"."claim_codes" USING ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"())) WITH CHECK ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"()));

ALTER TABLE "public"."completions" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "completions_delete" ON "public"."completions" FOR DELETE USING ((("family_id" = "public"."current_family_id"()) AND ("public"."is_parent"() OR ("profile_id" = "public"."current_profile_id"()))));

CREATE POLICY "completions_insert" ON "public"."completions" FOR INSERT WITH CHECK ((("family_id" = "public"."current_family_id"()) AND ("public"."is_parent"() OR ("profile_id" = "public"."current_profile_id"()))));

CREATE POLICY "completions_select" ON "public"."completions" FOR SELECT USING (("family_id" = "public"."current_family_id"()));

ALTER TABLE "public"."device_tokens" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "device_tokens_select" ON "public"."device_tokens" FOR SELECT USING (("profile_id" = "public"."current_profile_id"()));

ALTER TABLE "public"."evening_reminder_sends" ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."families" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "families_select" ON "public"."families" FOR SELECT USING (("id" = "public"."current_family_id"()));

CREATE POLICY "families_update" ON "public"."families" FOR UPDATE USING ((("id" = "public"."current_family_id"()) AND "public"."is_parent"()));

ALTER TABLE "public"."profiles" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "profiles_insert" ON "public"."profiles" FOR INSERT WITH CHECK ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"() AND ("auth_user_id" IS NULL)));

CREATE POLICY "profiles_select" ON "public"."profiles" FOR SELECT USING (("family_id" = "public"."current_family_id"()));

CREATE POLICY "profiles_update" ON "public"."profiles" FOR UPDATE USING ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"()));

ALTER TABLE "public"."schedule_entries" ENABLE ROW LEVEL SECURITY;

ALTER TABLE "public"."schedule_entry_history" ENABLE ROW LEVEL SECURITY;

CREATE POLICY "schedule_history_select" ON "public"."schedule_entry_history" FOR SELECT USING (("family_id" = "public"."current_family_id"()));

CREATE POLICY "schedule_history_write" ON "public"."schedule_entry_history" USING ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"())) WITH CHECK ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"()));

CREATE POLICY "schedule_select" ON "public"."schedule_entries" FOR SELECT USING (("family_id" = "public"."current_family_id"()));

CREATE POLICY "schedule_write" ON "public"."schedule_entries" USING ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"())) WITH CHECK ((("family_id" = "public"."current_family_id"()) AND "public"."is_parent"()));

ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";

GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";

REVOKE ALL ON FUNCTION "public"."device_token_forget"("p_token" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."device_token_forget"("p_token" "text") TO "authenticated";

REVOKE ALL ON FUNCTION "public"."device_token_register"("p_token" "text", "p_environment" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."device_token_register"("p_token" "text", "p_environment" "text") TO "authenticated";

REVOKE ALL ON FUNCTION "public"."device_tokens_forget"("p_tokens" "text"[]) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."device_tokens_forget"("p_tokens" "text"[]) TO "service_role";

REVOKE ALL ON FUNCTION "public"."evening_reminder_record"("p_profile_id" "uuid", "p_local_date" "date", "p_sent_at" timestamp with time zone, "p_failure" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."evening_reminder_record"("p_profile_id" "uuid", "p_local_date" "date", "p_sent_at" timestamp with time zone, "p_failure" "text") TO "service_role";

REVOKE ALL ON FUNCTION "public"."evening_reminder_work"("p_now" timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."evening_reminder_work"("p_now" timestamp with time zone) TO "service_role";

REVOKE ALL ON FUNCTION "public"."family_today"("p_family_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."family_today"("p_family_id" "uuid") TO "authenticated";

REVOKE ALL ON FUNCTION "public"."family_undone_count"("p_family_id" "uuid", "p_date" "date") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."family_undone_count"("p_family_id" "uuid", "p_date" "date") TO "service_role";

REVOKE ALL ON FUNCTION "public"."schedule_copy_day"("p_family_id" "uuid", "p_from" integer, "p_to" integer[], "p_today" "date") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."schedule_copy_day"("p_family_id" "uuid", "p_from" integer, "p_to" integer[], "p_today" "date") TO "authenticated";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entries" TO "anon";
GRANT ALL ON TABLE "public"."schedule_entries" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entries" TO "service_role";

REVOKE ALL ON FUNCTION "public"."schedule_entry_add"("p_family_id" "uuid", "p_profile_id" "uuid", "p_chore_id" "uuid", "p_weekday" integer, "p_today" "date") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."schedule_entry_add"("p_family_id" "uuid", "p_profile_id" "uuid", "p_chore_id" "uuid", "p_weekday" integer, "p_today" "date") TO "authenticated";

REVOKE ALL ON FUNCTION "public"."schedule_entry_remove"("p_id" "uuid", "p_today" "date") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."schedule_entry_remove"("p_id" "uuid", "p_today" "date") TO "authenticated";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."chores" TO "anon";
GRANT ALL ON TABLE "public"."chores" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."chores" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."claim_codes" TO "anon";
GRANT ALL ON TABLE "public"."claim_codes" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."claim_codes" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."completions" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."completions" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."completions" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."device_tokens" TO "anon";
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."device_tokens" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."device_tokens" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."evening_reminder_sends" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."evening_reminder_sends" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."evening_reminder_sends" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."families" TO "anon";
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN,UPDATE ON TABLE "public"."families" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."families" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."profiles" TO "anon";
GRANT SELECT,INSERT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN,UPDATE ON TABLE "public"."profiles" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."profiles" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entry_history" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entry_history" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entry_history" TO "service_role";

GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entries_all" TO "anon";
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entries_all" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."schedule_entries_all" TO "service_role";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "service_role";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";

ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "service_role";

-- ---------------------------------------------------------------------------
-- The evening reminder job. Not part of a schema dump, so carried by hand.
-- ---------------------------------------------------------------------------

-- Every five minutes: claim what is due and, only if there is any, hand it to
-- the Edge Function that talks to Apple.
--
-- Most ticks find nothing and stop at the query. The function URL and the
-- bearer secret it expects come from Vault at run time, so this file holds
-- nothing sensitive and the same job works locally and hosted. Seeding the two
-- Vault entries is a once-per-project step; docs/RELEASING.md has it. Until
-- they exist the job runs, claims, and posts nowhere — the null guard below —
-- which is visible as claim rows with sent_at null.
--
-- `materialized` because work() has side effects and is named twice; it must
-- run exactly once per tick.

select cron.schedule('evening-reminder', '*/5 * * * *', $job$
  with work as materialized (
    select * from public.evening_reminder_work()
  ),
  target as (
    select (select decrypted_secret from vault.decrypted_secrets
             where name = 'evening_reminder_url')    as url,
           (select decrypted_secret from vault.decrypted_secrets
             where name = 'evening_reminder_secret') as secret
  )
  select net.http_post(
           url     := target.url,
           headers := jsonb_build_object(
                        'Content-Type',  'application/json',
                        'Authorization', 'Bearer ' || target.secret),
           body    := jsonb_build_object('work', (select jsonb_agg(to_jsonb(w)) from work w)))
    from target
   where exists (select 1 from work)
     and target.url is not null
     and target.secret is not null;
$job$);

reset check_function_bodies;
