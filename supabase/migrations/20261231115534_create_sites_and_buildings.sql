create schema if not exists private;
revoke all on schema private from public;

-- Tables -------------------------------------------------------------------

create table public.projects (
  id bigint generated always as identity primary key,
  code text not null unique check (btrim(code) <> ''),
  name_ar text not null check (btrim(name_ar) <> ''),
  name_en text,
  status text not null default 'active'
    check (status in ('planned', 'active', 'on_hold', 'completed')),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.project_members (
  project_id bigint not null references public.projects (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null default 'viewer' check (role in ('owner', 'editor', 'viewer')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (project_id, user_id)
);

create table public.sites (
  id bigint generated always as identity primary key,
  project_id bigint not null references public.projects (id) on delete restrict,
  code text not null check (btrim(code) <> ''),
  name_ar text not null check (btrim(name_ar) <> ''),
  name_en text,
  city text,
  latitude numeric(9, 6) check (latitude between -90 and 90),
  longitude numeric(9, 6) check (longitude between -180 and 180),
  area_m2 numeric(14, 2) check (area_m2 > 0),
  status text not null default 'active'
    check (status in ('planned', 'active', 'on_hold', 'completed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sites_coordinates_pair check ((latitude is null) = (longitude is null)),
  unique (project_id, code),
  unique (project_id, id)
);

create table public.building_types (
  id bigint generated always as identity primary key,
  project_id bigint not null references public.projects (id) on delete restrict,
  code text not null check (btrim(code) <> ''),
  name_ar text not null check (btrim(name_ar) <> ''),
  name_en text,
  category text,
  floors_count smallint check (floors_count > 0),
  footprint_m2 numeric(12, 2) check (footprint_m2 > 0),
  gross_area_m2 numeric(12, 2) check (gross_area_m2 > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (project_id, code),
  unique (project_id, id)
);

-- project_id is repeated here so the composite foreign keys can guarantee that
-- a building, its site and its type all belong to the same project.
create table public.buildings (
  id bigint generated always as identity primary key,
  project_id bigint not null,
  site_id bigint not null,
  building_type_id bigint,
  code text not null check (btrim(code) <> ''),
  name_ar text not null check (btrim(name_ar) <> ''),
  latitude numeric(9, 6) check (latitude between -90 and 90),
  longitude numeric(9, 6) check (longitude between -180 and 180),
  rotation_deg numeric(5, 2) not null default 0
    check (rotation_deg >= 0 and rotation_deg < 360),
  status text not null default 'planned'
    check (status in ('planned', 'under_construction', 'completed', 'handed_over')),
  progress_pct numeric(5, 2) not null default 0 check (progress_pct between 0 and 100),
  handover_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint buildings_coordinates_pair check ((latitude is null) = (longitude is null)),
  unique (site_id, code),
  foreign key (project_id, site_id)
    references public.sites (project_id, id) on delete restrict,
  foreign key (project_id, building_type_id)
    references public.building_types (project_id, id) on delete restrict
);

create index projects_created_by_idx on public.projects (created_by);
create index project_members_user_id_idx on public.project_members (user_id);
create index buildings_project_site_idx on public.buildings (project_id, site_id);
create index buildings_project_type_idx on public.buildings (project_id, building_type_id);

-- Private helpers ----------------------------------------------------------

create function private.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Projects in which the calling user holds one of the given roles.
create function private.my_project_ids(roles text[]) returns setof bigint
language sql stable security definer set search_path = '' as $$
  select m.project_id
  from public.project_members m
  where m.user_id = (select auth.uid())
    and m.role = any (roles);
$$;

-- Lets a creator read back a project before its first membership row exists.
create function private.is_unclaimed_own_project(pid bigint, creator uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select creator = (select auth.uid())
    and not exists (select 1 from public.project_members m where m.project_id = pid);
$$;

create function private.add_project_owner() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.created_by is not null then
    insert into public.project_members (project_id, user_id, role)
    values (new.id, new.created_by, 'owner');
  end if;
  return new;
end;
$$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.my_project_ids(text[]) to authenticated;
grant execute on function private.is_unclaimed_own_project(bigint, uuid) to authenticated;

create trigger projects_add_owner after insert on public.projects
  for each row execute function private.add_project_owner();
create trigger projects_updated_at before update on public.projects
  for each row execute function private.set_updated_at();
create trigger project_members_updated_at before update on public.project_members
  for each row execute function private.set_updated_at();
create trigger sites_updated_at before update on public.sites
  for each row execute function private.set_updated_at();
create trigger building_types_updated_at before update on public.building_types
  for each row execute function private.set_updated_at();
create trigger buildings_updated_at before update on public.buildings
  for each row execute function private.set_updated_at();

-- Privileges: nothing for anon ---------------------------------------------

revoke all on public.projects, public.project_members, public.sites,
  public.building_types, public.buildings from anon, authenticated;
grant select, insert, delete on public.projects to authenticated;
grant update (code, name_ar, name_en, status) on public.projects to authenticated;
grant select, insert, delete on public.project_members to authenticated;
grant update (role) on public.project_members to authenticated;
grant select, insert, update, delete
  on public.sites, public.building_types, public.buildings to authenticated;
grant select, insert, update, delete
  on public.projects, public.project_members, public.sites,
     public.building_types, public.buildings to service_role;

-- Row level security -------------------------------------------------------

alter table public.projects enable row level security;
alter table public.project_members enable row level security;
alter table public.sites enable row level security;
alter table public.building_types enable row level security;
alter table public.buildings enable row level security;

create policy projects_select on public.projects for select to authenticated
  using (id in (select private.my_project_ids('{owner,editor,viewer}'))
         or private.is_unclaimed_own_project(id, created_by));
create policy projects_insert on public.projects for insert to authenticated
  with check (created_by = (select auth.uid()));
create policy projects_update on public.projects for update to authenticated
  using (id in (select private.my_project_ids('{owner,editor}')))
  with check (id in (select private.my_project_ids('{owner,editor}')));
create policy projects_delete on public.projects for delete to authenticated
  using (id in (select private.my_project_ids('{owner}')));

-- Owners cannot change or remove their own row, so a project keeps an owner.
create policy project_members_select on public.project_members for select to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor,viewer}')));
create policy project_members_insert on public.project_members for insert to authenticated
  with check (project_id in (select private.my_project_ids('{owner}')));
create policy project_members_update on public.project_members for update to authenticated
  using (project_id in (select private.my_project_ids('{owner}'))
         and user_id <> (select auth.uid()))
  with check (project_id in (select private.my_project_ids('{owner}')));
create policy project_members_delete on public.project_members for delete to authenticated
  using (project_id in (select private.my_project_ids('{owner}'))
         and user_id <> (select auth.uid()));

create policy sites_select on public.sites for select to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor,viewer}')));
create policy sites_insert on public.sites for insert to authenticated
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy sites_update on public.sites for update to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')))
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy sites_delete on public.sites for delete to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')));

create policy building_types_select on public.building_types for select to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor,viewer}')));
create policy building_types_insert on public.building_types for insert to authenticated
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy building_types_update on public.building_types for update to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')))
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy building_types_delete on public.building_types for delete to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')));

create policy buildings_select on public.buildings for select to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor,viewer}')));
create policy buildings_insert on public.buildings for insert to authenticated
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy buildings_update on public.buildings for update to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')))
  with check (project_id in (select private.my_project_ids('{owner,editor}')));
create policy buildings_delete on public.buildings for delete to authenticated
  using (project_id in (select private.my_project_ids('{owner,editor}')));
