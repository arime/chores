-- Completions and schedule rows must name a child and a chore from their own
-- family (composite foreign keys; the single-column ones stay for cascades).
-- completed_by is set to the caller's profile, whatever the client sends.
--
-- A row that already disagrees fails VALIDATE and rolls the migration back.

alter table public.chores
  add constraint chores_id_family_key unique (id, family_id);

-- Added NOT VALID and validated after, so each check reads the table once.
alter table public.completions
  add constraint completions_profile_family_fkey
    foreign key (profile_id, family_id) references public.profiles (id, family_id)
    on delete cascade not valid,
  add constraint completions_chore_family_fkey
    foreign key (chore_id, family_id) references public.chores (id, family_id)
    on delete cascade not valid;

alter table public.schedule_entries
  add constraint schedule_entries_profile_family_fkey
    foreign key (profile_id, family_id) references public.profiles (id, family_id)
    on delete cascade not valid,
  add constraint schedule_entries_chore_family_fkey
    foreign key (chore_id, family_id) references public.chores (id, family_id)
    on delete cascade not valid;

alter table public.schedule_entry_history
  add constraint schedule_entry_history_profile_family_fkey
    foreign key (profile_id, family_id) references public.profiles (id, family_id)
    on delete cascade not valid,
  add constraint schedule_entry_history_chore_family_fkey
    foreign key (chore_id, family_id) references public.chores (id, family_id)
    on delete cascade not valid;

alter table public.completions            validate constraint completions_profile_family_fkey;
alter table public.completions            validate constraint completions_chore_family_fkey;
alter table public.schedule_entries       validate constraint schedule_entries_profile_family_fkey;
alter table public.schedule_entries       validate constraint schedule_entries_chore_family_fkey;
alter table public.schedule_entry_history validate constraint schedule_entry_history_profile_family_fkey;
alter table public.schedule_entry_history validate constraint schedule_entry_history_chore_family_fkey;

-- ---------------------------------------------------------------------------
-- completed_by is the caller
-- ---------------------------------------------------------------------------

-- The coalesce only matters for inserts by the table owner, who has no profile.
create or replace function public.completions_set_actor()
returns trigger language plpgsql set search_path = public
as $$
begin
  new.completed_by := coalesce(public.current_profile_id(), new.completed_by);
  return new;
end $$;

create trigger completions_set_actor
  before insert on public.completions
  for each row execute function public.completions_set_actor();
