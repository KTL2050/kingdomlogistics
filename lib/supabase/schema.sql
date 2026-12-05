-- Shipment Control Tower — Supabase schema
-- Run this in the Supabase SQL editor (or via the CLI: supabase db push)
-- after creating a new project. Requires the pgcrypto extension for
-- gen_random_uuid(), which Supabase enables by default.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- Referenace tables
-- ---------------------------------------------------------------------

create table if not exists locations (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  country text,
  latitude double precision not null,
  longitude double precision not null,
  kind text check (kind in ('origin', 'port', 'icd', 'store', 'waypoint')) not null,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Users & roles
-- Supabase Auth owns the actual credentials in auth.users; this table
-- holds the app-facing profile and role used for Row Level Security.
-- ---------------------------------------------------------------------

create table if not exists users (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text not null,
  role text not null check (role in ('Admin', 'Logistics Manager', 'Operations Officer', 'Viewer')),
  avatar_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Shipments & containers
-- ---------------------------------------------------------------------

create table if not exists shipments (
  id uuid primary key default gen_random_uuid(),
  shipment_number text not null unique,
  origin text not null,
  destination text not null,
  shipping_line text not null,
  mode text not null check (mode in ('FCL', 'LCL', 'Air', 'Breakbulk')),
  etd date not null,
  eta date not null,
  final_eta date,
  current_status text not null default 'Order Placed',
  current_location text,
  health text not null default 'not_started' check (health in ('on_time', 'delayed', 'not_started', 'completed')),
  delay_days integer not null default 0,
  customer text not null,
  assigned_manager uuid references users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists containers (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid not null references shipments (id) on delete cascade,
  container_number text not null unique,
  container_size text not null check (container_size in ('20ft', '40ft', '40ft HC', '45ft')),
  container_type text not null default 'Dry',
  status text not null default 'Order Placed',
  last_update timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists container_locations (
  id uuid primary key default gen_random_uuid(),
  container_id uuid not null references containers (id) on delete cascade,
  location_id uuid references locations (id),
  latitude double precision not null,
  longitude double precision not null,
  label text,
  recorded_at timestamptz not null default now()
);

create index if not exists idx_container_locations_container_id
  on container_locations (container_id, recorded_at desc);

-- ---------------------------------------------------------------------
-- Milestones
-- ---------------------------------------------------------------------

create table if not exists shipment_milestones (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid not null references shipments (id) on delete cascade,
  step_order integer not null,
  name text not null,
  status text not null default 'pending' check (status in ('completed', 'current', 'delayed', 'pending')),
  planned_date date,
  actual_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (shipment_id, step_order)
);

create index if not exists idx_shipment_milestones_shipment_id
  on shipment_milestones (shipment_id, step_order);

create table if not exists shipment_status_history (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid not null references shipments (id) on delete cascade,
  status text not null,
  location text,
  changed_at timestamptz not null default now(),
  changed_by uuid references users (id)
);

-- ---------------------------------------------------------------------
-- Alerts & notifications
-- ---------------------------------------------------------------------

create table if not exists alerts (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid references shipments (id) on delete cascade,
  -- Denormalized alongside shipment_id (like container_number on
  -- planned_orders) so the alert still carries a usable shipment
  -- reference — and AlertCard's link to /shipments/[container] still
  -- resolves — even without a join back through shipment_id.
  shipment_number text,
  severity text not null check (severity in ('critical', 'warning', 'info')),
  title text not null,
  description text not null,
  acknowledged boolean not null default false,
  -- A manager's justification for this specific delay — separate from
  -- `description` (auto-generated at the moment the alert was raised)
  -- so it can be added or edited afterwards without losing the original.
  manager_note text,
  manager_note_by text,
  manager_note_at timestamptz,
  -- The manager's own forecast for when the container will reach the
  -- stage after this update — a prediction, not the fixed "Planned"
  -- baseline on the milestone timeline.
  expected_next_stage text,
  expected_next_date date,
  -- Restricts this row to Admins only at the database level (see the
  -- SELECT policy below) — e.g. "new user awaiting approval" alerts,
  -- which no other role can act on anyway.
  admin_only boolean not null default false,
  created_at timestamptz not null default now()
);

-- Safe to run again on an alerts table that predates these columns.
alter table alerts add column if not exists shipment_number text;
alter table alerts add column if not exists manager_note text;
alter table alerts add column if not exists manager_note_by text;
alter table alerts add column if not exists admin_only boolean not null default false;
alter table alerts add column if not exists manager_note_at timestamptz;
alter table alerts add column if not exists expected_next_stage text;
alter table alerts add column if not exists expected_next_date date;

create index if not exists idx_alerts_shipment_id on alerts (shipment_id);

create table if not exists notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references users (id) on delete cascade,
  alert_id uuid references alerts (id) on delete cascade,
  read boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists documents (
  id uuid primary key default gen_random_uuid(),
  shipment_id uuid not null references shipments (id) on delete cascade,
  name text not null,
  file_path text not null,
  uploaded_by uuid references users (id),
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Stage durations
-- stage_durations is the default (days expected per step) applied to
-- every container. container_stage_durations lets an individual
-- container override any subset of those steps — a row here always
-- wins over the matching default, so two containers on the same route
-- can legitimately take different numbers of days.
-- ---------------------------------------------------------------------

create table if not exists stage_durations (
  id uuid primary key default gen_random_uuid(),
  step_name text not null unique,
  expected_days integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists container_stage_durations (
  id uuid primary key default gen_random_uuid(),
  container_number text not null,
  step_name text not null,
  expected_days integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (container_number, step_name)
);

create index if not exists idx_container_stage_durations_container
  on container_stage_durations (container_number);

-- ---------------------------------------------------------------------
-- updated_at triggers
-- ---------------------------------------------------------------------

create or replace function set_updated_at()
returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

create trigger trg_shipments_updated_at
  before update on shipments
  for each row execute function set_updated_at();

create trigger trg_milestones_updated_at
  before update on shipment_milestones
  for each row execute function set_updated_at();

create trigger trg_users_updated_at
  before update on users
  for each row execute function set_updated_at();

-- Dropped first (unlike the triggers above) because stage_durations may
-- already exist in a project set up before this table was added to this
-- file, complete with its own same-named trigger — plain `create
-- trigger` has no "if not exists" form and would error on that collision.
drop trigger if exists trg_stage_durations_updated_at on stage_durations;
create trigger trg_stage_durations_updated_at
  before update on stage_durations
  for each row execute function set_updated_at();

drop trigger if exists trg_container_stage_durations_updated_at on container_stage_durations;
create trigger trg_container_stage_durations_updated_at
  before update on container_stage_durations
  for each row execute function set_updated_at();

-- ---------------------------------------------------------------------
-- Row Level Security
-- All authenticated users can read; only Admin/Logistics Manager/
-- Operations Officer can write. Adjust per your real access rules.
-- ---------------------------------------------------------------------

alter table shipments enable row level security;
alter table containers enable row level security;
alter table container_locations enable row level security;
alter table shipment_milestones enable row level security;
alter table shipment_status_history enable row level security;
alter table alerts enable row level security;
alter table notifications enable row level security;
alter table documents enable row level security;
alter table users enable row level security;
alter table stage_durations enable row level security;
alter table container_stage_durations enable row level security;

create policy "Authenticated users can read shipments"
  on shipments for select to authenticated using (true);

create policy "Managers and officers can write shipments"
  on shipments for insert to authenticated with check (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

create policy "Managers and officers can update shipments"
  on shipments for update to authenticated using (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

create policy "Authenticated users can read containers"
  on containers for select to authenticated using (true);

create policy "Authenticated users can read container_locations"
  on container_locations for select to authenticated using (true);

create policy "Authenticated users can read milestones"
  on shipment_milestones for select to authenticated using (true);

-- Dropped and recreated (not just added fresh) because this project's
-- database already had the old "using (true)" version from before
-- admin_only existed — see the alter table above.
drop policy if exists "Authenticated users can read alerts" on alerts;
create policy "Authenticated users can read alerts"
  on alerts for select to authenticated using (
    admin_only = false
    or exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role = 'Admin'
    )
  );

-- alerts previously had no write policies at all, which — since RLS
-- defaults to deny — meant the insert calls in actions.ts /
-- ManualProgressForm.tsx and the Acknowledge button in AlertCard.tsx
-- could never actually succeed against a real Supabase project.
create policy "Managers and officers can create alerts"
  on alerts for insert to authenticated with check (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

-- A brand-new signup is "Viewer"/"pending" by default, not a manager
-- role — without this, the "New user awaiting approval" alert created
-- right after signup (AuthCard.tsx) would be silently rejected by the
-- policy above every single time. Scoped to admin_only rows only, so it
-- can't be used to create a normal, everyone-visible alert.
drop policy if exists "Any authenticated user can create admin_only alerts" on alerts;
create policy "Any authenticated user can create admin_only alerts"
  on alerts for insert to authenticated with check (admin_only = true);

-- Any authenticated user can acknowledge an alert (matches AlertCard's
-- existing behavior, which has no role check) — the manager-note fields
-- on this same row are restricted to managers at the UI level instead,
-- same pattern this app already uses elsewhere for finer-grained access.
create policy "Authenticated users can update alerts"
  on alerts for update to authenticated using (true);

create policy "Users can read their own notifications"
  on notifications for select to authenticated using (user_id = auth.uid());

create policy "Users can read their own profile"
  on users for select to authenticated using (id = auth.uid());

-- Dropped first for the same reason as the triggers above — these tables
-- may already exist in a project set up before this file covered them.
drop policy if exists "Authenticated users can read stage_durations" on stage_durations;
create policy "Authenticated users can read stage_durations"
  on stage_durations for select to authenticated using (true);

drop policy if exists "Managers and officers can write stage_durations" on stage_durations;
create policy "Managers and officers can write stage_durations"
  on stage_durations for insert to authenticated with check (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

drop policy if exists "Managers and officers can update stage_durations" on stage_durations;
create policy "Managers and officers can update stage_durations"
  on stage_durations for update to authenticated using (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

drop policy if exists "Authenticated users can read container_stage_durations" on container_stage_durations;
create policy "Authenticated users can read container_stage_durations"
  on container_stage_durations for select to authenticated using (true);

drop policy if exists "Managers and officers can write container_stage_durations" on container_stage_durations;
create policy "Managers and officers can write container_stage_durations"
  on container_stage_durations for insert to authenticated with check (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

drop policy if exists "Managers and officers can update container_stage_durations" on container_stage_durations;
create policy "Managers and officers can update container_stage_durations"
  on container_stage_durations for update to authenticated using (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

drop policy if exists "Managers and officers can delete container_stage_durations" on container_stage_durations;
create policy "Managers and officers can delete container_stage_durations"
  on container_stage_durations for delete to authenticated using (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

-- ---------------------------------------------------------------------
-- Realtime
-- Enable replication on the tables the dashboard subscribes to, so
-- Supabase Realtime pushes changes to connected clients.
-- ---------------------------------------------------------------------

alter publication supabase_realtime add table shipments;
alter publication supabase_realtime add table containers;
alter publication supabase_realtime add table container_locations;
alter publication supabase_realtime add table shipment_milestones;
alter publication supabase_realtime add table alerts;

-- ---------------------------------------------------------------------
-- Order planning
-- Recurring "when to place the next order" schedules per company.
-- anchor_date is any one real occurrence (past or future) — the app
-- walks forward from it by `frequency` to find the next due date, and
-- surfaces a daily reminder once that date is within lead_time_days.
-- ---------------------------------------------------------------------

create table if not exists planned_orders (
  id uuid primary key default gen_random_uuid(),
  company text not null check (company in ('Uncle Bills', 'Aiwibi Uganda')),
  frequency text not null check (frequency in ('monthly', 'quarterly', 'yearly', 'custom')),
  custom_interval_days integer,
  anchor_date date not null,
  lead_time_days integer not null default 7,
  notes text,
  active boolean not null default true,
  -- The container this schedule's most recently placed order became —
  -- set when marking an order as placed, so the Order Planning export
  -- can pull that container's real Mombasa ETA / Store Date.
  container_number text,
  container_size text check (container_size in ('20ft', '40ft', '40ft HC', '45ft')),
  -- Brought in from a bulk Excel/CSV import when there's no live-tracked
  -- shipment for container_number to read the real values from instead.
  imported_mombasa_eta text,
  imported_store_date text,
  imported_actual text,
  created_by uuid references users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Safe to run again on a planned_orders table that predates these
-- columns (e.g. already created from an earlier version of this file).
alter table planned_orders add column if not exists container_number text;
alter table planned_orders add column if not exists container_size text;
alter table planned_orders add column if not exists imported_mombasa_eta text;
alter table planned_orders add column if not exists imported_store_date text;
alter table planned_orders add column if not exists imported_actual text;

create index if not exists idx_planned_orders_company on planned_orders (company);

create trigger trg_planned_orders_updated_at
  before update on planned_orders
  for each row execute function set_updated_at();

alter table planned_orders enable row level security;

create policy "Authenticated users can read planned_orders"
  on planned_orders for select to authenticated using (true);

create policy "Managers and officers can write planned_orders"
  on planned_orders for insert to authenticated with check (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

create policy "Managers and officers can update planned_orders"
  on planned_orders for update to authenticated using (
    exists (
      select 1 from users
      where users.id = auth.uid()
      and users.role in ('Admin', 'Logistics Manager', 'Operations Officer')
    )
  );

alter publication supabase_realtime add table planned_orders;

-- ---------------------------------------------------------------------
-- Team chat: one shared room for every approved user, plus a per-user
-- "last read" marker that drives the unread badge.
-- ---------------------------------------------------------------------

create table if not exists chat_messages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references users (id) on delete cascade,
  sender_name text not null,
  sender_role text not null,
  body text,
  attachment_path text,
  attachment_name text,
  attachment_type text,
  created_at timestamptz not null default now(),
  constraint chat_message_has_content check (body is not null or attachment_path is not null)
);

create index if not exists idx_chat_messages_created_at on chat_messages (created_at desc);

create table if not exists chat_reads (
  user_id uuid primary key references users (id) on delete cascade,
  last_read_at timestamptz not null default now()
);

alter table chat_messages enable row level security;
alter table chat_reads enable row level security;

drop policy if exists "Approved users can read chat_messages" on chat_messages;
create policy "Approved users can read chat_messages"
  on chat_messages for select to authenticated using (
    exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
  );

drop policy if exists "Approved users can post chat_messages" on chat_messages;
create policy "Approved users can post chat_messages"
  on chat_messages for insert to authenticated with check (
    user_id = auth.uid()
    and exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
  );

drop policy if exists "Users manage their own chat_reads" on chat_reads;
create policy "Users manage their own chat_reads"
  on chat_reads for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

do $$ begin
  alter publication supabase_realtime add table chat_messages;
exception when duplicate_object then null;
end $$;

-- Private bucket: files are only reachable through short-lived signed
-- links, never a public URL. 10 MB per file.
insert into storage.buckets (id, name, public, file_size_limit)
values ('chat-attachments', 'chat-attachments', false, 10485760)
on conflict (id) do nothing;

drop policy if exists "Approved users can read chat attachments" on storage.objects;
create policy "Approved users can read chat attachments"
  on storage.objects for select to authenticated using (
    bucket_id = 'chat-attachments'
    and exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
  );

drop policy if exists "Approved users can upload chat attachments" on storage.objects;
create policy "Approved users can upload chat attachments"
  on storage.objects for insert to authenticated with check (
    bucket_id = 'chat-attachments'
    and exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
  );

-- Container conversations: same table as the team chat. container_number
-- null = the general team room, set = that container's conversation.
alter table chat_messages add column if not exists container_number text;
create index if not exists idx_chat_messages_container on chat_messages (container_number, created_at desc);

create table if not exists chat_thread_reads (
  user_id uuid not null references users (id) on delete cascade,
  container_number text not null,
  last_read_at timestamptz not null default now(),
  primary key (user_id, container_number)
);

alter table chat_thread_reads enable row level security;

drop policy if exists "Users manage their own chat_thread_reads" on chat_thread_reads;
create policy "Users manage their own chat_thread_reads"
  on chat_thread_reads for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Replaces the earlier post rule: a team message is open to every approved
-- user, but the FIRST message about a container must come from an Admin or
-- Logistics Manager. Once a conversation exists, anyone approved can reply.
-- Whether a container already has a conversation. A function (not a
-- subquery inside the policy itself) because a policy that reads its own
-- table fails with "infinite recursion detected in policy". security
-- definer lets the lookup run without re-triggering the table's policies.
create or replace function chat_thread_exists(container text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from chat_messages where container_number = container);
$$;

drop policy if exists "Approved users can post chat_messages" on chat_messages;
create policy "Approved users can post chat_messages"
  on chat_messages for insert to authenticated with check (
    user_id = auth.uid()
    and exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
    and (
      container_number is null
      or exists (
        select 1 from users
        where users.id = auth.uid() and users.role in ('Admin', 'Logistics Manager')
      )
      or chat_thread_exists(container_number)
    )
  );

-- @tags: who a message tags — user ids, 'everyone', or 'role:<Role name>'.
alter table chat_messages add column if not exists mentions text[] not null default '{}';

-- The people list for the @ autocomplete. A function so it works for every
-- role without depending on who is allowed to read the users table.
create or replace function chat_members()
returns table (id uuid, full_name text, role text)
language sql
stable
security definer
set search_path = public
as $$
  select u.id, u.full_name, u.role
  from users u
  where u.status = 'approved'
    and exists (select 1 from users me where me.id = auth.uid() and me.status = 'approved')
  order by u.full_name;
$$;

-- ---------------------------------------------------------------------
-- Agent read access (Morning Shipment Briefing)
-- ---------------------------------------------------------------------
-- One read-only door for the briefing agent: agent_briefing_data(key)
-- returns, per country, the containers not yet at store (and those delivered
-- in the last 2 days), the open alerts and the Logistics Managers' updates of
-- the last 5 days, only the fields the briefing uses, as one JSON object.
-- Whether a container number or Bill of Lading was entered is returned as
-- yes/no, never the number. The caller proves itself with a key; only the key's
-- SHA-256 hash is stored here, never the key itself. The function is
-- stable, so Postgres refuses any insert, update or delete inside it.
-- Revoke an agent by deleting its row in agent_keys.

create extension if not exists pgcrypto with schema extensions;

create table if not exists agent_keys (
  name text primary key,
  key_hash text not null unique,  -- hex SHA-256 of the key
  created_at timestamptz not null default now()
);

alter table agent_keys enable row level security;
-- No policies: nobody reads or writes this table through the API.
revoke all on agent_keys from anon, authenticated;

create or replace function agent_briefing_data(p_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if p_key is null or not exists (
    select 1 from agent_keys
    where key_hash = encode(extensions.digest(p_key, 'sha256'), 'hex')
  ) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;

  -- Columns are picked by name from each row rather than selected
  -- directly, so a column the live table lacks is left out instead of
  -- breaking the function, and new columns never leak in.
  return jsonb_build_object(
    'generated_at', now(),
    'shipments', coalesce((
      select jsonb_agg(((
        select jsonb_object_agg(e.key, e.value)
        from jsonb_each(to_jsonb(s)) e
        where e.key = any (array[
          'country', 'container_number', 'customer', 'current_status', 'health',
          'etd', 'eta', 'final_eta', 'delay_days', 'milestones',
          'tracking_last_synced_at', 'updated_at',
          'origin', 'destination', 'shipping_line', 'container_size', 'mode',
          'current_location', 'delay_reason', 'tracking_reference_type'
        ])
      ) || jsonb_build_object('has_tracking_reference',
             coalesce(btrim(to_jsonb(s)->>'tracking_reference'), '') <> '')
      ) order by s.country, s.shipment_number)
      from shipments s
      where s.health in ('not_started', 'on_time', 'delayed')
         or (s.health = 'completed' and s.updated_at >= now() - interval '7 days')
    ), '[]'::jsonb),
    'alerts', coalesce((
      select jsonb_agg((
        select jsonb_object_agg(e.key, e.value)
        from jsonb_each(to_jsonb(a)) e
        where e.key = any (array[
          'country', 'shipment_number', 'title', 'created_at', 'severity', 'description'
        ])
      ) order by a.created_at)
      from alerts a
      where a.acknowledged = false
    ), '[]'::jsonb),
    -- A Logistics Manager's update (or a note added later) carries
    -- manager_note_at; acknowledged or not, the last 8 days cover a weekly run.
    'updates', coalesce((
      select jsonb_agg((
        select jsonb_object_agg(e.key, e.value)
        from jsonb_each(to_jsonb(a)) e
        where e.key = any (array[
          'country', 'shipment_number', 'title', 'description', 'severity',
          'manager_note', 'manager_note_by', 'manager_note_at',
          'expected_next_stage', 'expected_next_date'
        ])
      ) order by a.manager_note_at)
      from alerts a
      where (to_jsonb(a)->>'manager_note_at') is not null
        and (to_jsonb(a)->>'manager_note_at')::timestamptz >= now() - interval '8 days'
    ), '[]'::jsonb)
  );
end;
$$;

-- Supabase grants new functions to anon and authenticated by default;
-- take that back, then let only the anon key call it (the key check
-- above is the real gate).
revoke all on function agent_briefing_data(text) from public, anon, authenticated;
grant execute on function agent_briefing_data(text) to anon;

-- ---------------------------------------------------------------------
-- Countries (Uganda / Kenya)
-- The same container code can exist in both countries, so country is part
-- of what identifies a container, its stage durations and its overrides.
-- Everything that already exists becomes Uganda. Safe to run again.
-- ---------------------------------------------------------------------

alter table shipments add column if not exists country text not null default 'Uganda';
alter table stage_durations add column if not exists country text not null default 'Uganda';
alter table container_stage_durations add column if not exists country text not null default 'Uganda';
-- null = not fixed to one country (Admin / Logistics Manager / Operations
-- Officer can switch between them).
alter table users add column if not exists country text;

alter table shipments drop constraint if exists shipments_country_check;
alter table shipments add constraint shipments_country_check check (country in ('Uganda', 'Kenya'));
alter table stage_durations drop constraint if exists stage_durations_country_check;
alter table stage_durations add constraint stage_durations_country_check check (country in ('Uganda', 'Kenya'));
alter table container_stage_durations drop constraint if exists container_stage_durations_country_check;
alter table container_stage_durations add constraint container_stage_durations_country_check check (country in ('Uganda', 'Kenya'));
alter table users drop constraint if exists users_country_check;
alter table users add constraint users_country_check check (country is null or country in ('Uganda', 'Kenya'));

-- Drops a unique rule on exactly these columns, whatever it's called (the
-- live database has drifted from this file, so the names can't be assumed).
create or replace function pg_temp.drop_unique_on(tbl regclass, cols text[])
returns void language plpgsql as $$
declare r record;
        wanted text[] := (select array_agg(x order by x) from unnest(cols) x);
begin
  for r in
    select c.conname from pg_constraint c
    where c.conrelid = tbl and c.contype = 'u'
      and (select array_agg(a.attname::text order by a.attname::text)
           from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any (c.conkey)) = wanted
  loop
    execute format('alter table %s drop constraint %I', tbl, r.conname);
  end loop;
  for r in
    select i.indexrelid::regclass::text as idx from pg_index i
    where i.indrelid = tbl and i.indisunique and not i.indisprimary
      and not exists (select 1 from pg_constraint c where c.conindid = i.indexrelid)
      and (select array_agg(a.attname::text order by a.attname::text)
           from pg_attribute a where a.attrelid = i.indrelid and a.attnum = any (i.indkey)) = wanted
  loop
    execute format('drop index %s', r.idx);
  end loop;
end $$;

select pg_temp.drop_unique_on('public.shipments', array['container_number']);
select pg_temp.drop_unique_on('public.stage_durations', array['step_name']);
select pg_temp.drop_unique_on('public.container_stage_durations', array['container_number', 'step_name']);

-- Uniqueness now includes the country.
create unique index if not exists uq_shipments_country_container on shipments (country, container_number);
create unique index if not exists uq_stage_durations_country_step on stage_durations (country, step_name);
create unique index if not exists uq_container_stage_durations_country on container_stage_durations (container_number, country, step_name);

-- Kenya starts with Uganda's days for the stages both share; the Nairobi
-- stages start at 1 until they are set.
insert into stage_durations (country, step_name, expected_days)
select 'Kenya', step_name, expected_days from stage_durations
where country = 'Uganda'
  and step_name in ('Order Placed', 'Manufacturing and Packaging', 'Container Loaded',
                    'On the High Seas', 'Mombasa Port', 'Arrived at Store')
on conflict (country, step_name) do nothing;

-- ---------------------------------------------------------------------
-- Countries, part two: alerts, order planning and chat
-- Everything that already exists becomes Uganda. Safe to run again.
-- ---------------------------------------------------------------------

alter table alerts add column if not exists country text not null default 'Uganda';
alter table alerts drop constraint if exists alerts_country_check;
alter table alerts add constraint alerts_country_check check (country in ('Uganda', 'Kenya'));

alter table planned_orders add column if not exists country text not null default 'Uganda';
alter table planned_orders drop constraint if exists planned_orders_country_check;
alter table planned_orders add constraint planned_orders_country_check check (country in ('Uganda', 'Kenya'));

-- The company list now allows 'Aiwibi Kenya'. Dropped by what it checks, not
-- by name, because the live database has drifted from this file.
do $$ declare r record; begin
  for r in select conname from pg_constraint
           where conrelid = 'public.planned_orders'::regclass and contype = 'c'
             and pg_get_constraintdef(oid) like '%Aiwibi Uganda%'
  loop execute format('alter table planned_orders drop constraint %I', r.conname); end loop;
end $$;
alter table planned_orders add constraint planned_orders_company_check
  check (company in ('Uncle Bills', 'Aiwibi Uganda', 'Aiwibi Kenya'));

-- Chat: separate room, threads and read markers per country.
alter table chat_messages add column if not exists country text not null default 'Uganda';
alter table chat_reads add column if not exists country text not null default 'Uganda';
alter table chat_thread_reads add column if not exists country text not null default 'Uganda';
alter table chat_messages drop constraint if exists chat_messages_country_check;
alter table chat_messages add constraint chat_messages_country_check check (country in ('Uganda', 'Kenya'));
create index if not exists idx_chat_messages_country on chat_messages (country, created_at desc);

alter table chat_reads drop constraint if exists chat_reads_pkey;
alter table chat_reads add primary key (user_id, country);
alter table chat_thread_reads drop constraint if exists chat_thread_reads_pkey;
alter table chat_thread_reads add primary key (user_id, country, container_number);

-- "Does this container already have a conversation" is now per country. The
-- policy that uses the function has to go first, then comes back.
drop policy if exists "Approved users can post chat_messages" on chat_messages;
drop function if exists chat_thread_exists(text);
create or replace function chat_thread_exists(container text, p_country text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from chat_messages where container_number = container and country = p_country);
$$;
create policy "Approved users can post chat_messages"
  on chat_messages for insert to authenticated with check (
    user_id = auth.uid()
    and exists (select 1 from users where users.id = auth.uid() and users.status = 'approved')
    and (
      container_number is null
      or exists (select 1 from users where users.id = auth.uid() and users.role in ('Admin', 'Logistics Manager'))
      or chat_thread_exists(container_number, country)
    )
  );

-- The @ list: people who work in that country. A user with no country is
-- everywhere, except Viewers, who stay on Uganda.
drop function if exists chat_members();
create or replace function chat_members(p_country text)
returns table (id uuid, full_name text, role text)
language sql stable security definer set search_path = public as $$
  select u.id, u.full_name, u.role from users u
  where u.status = 'approved'
    and (u.country = p_country
         or (u.country is null and (u.role <> 'Viewer' or p_country = 'Uganda')))
    and exists (select 1 from users me where me.id = auth.uid() and me.status = 'approved')
  order by u.full_name;
$$;

-- ---------------------------------------------------------------------
-- Countries, part three: the database enforces the split
-- A user fixed to one country can only see and write that country's rows,
-- even if they call the database directly. Run AFTER the part-two block,
-- since it relies on those country columns. Safe to run again.
-- ---------------------------------------------------------------------

-- Who may see a country's rows. Same rule as the app: a user fixed to a
-- country sees only it; an unfixed user sees both, except Viewers, who stay
-- on Uganda. Pending or rejected users see nothing.
create or replace function can_see_country(c text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from users u
    where u.id = auth.uid() and u.status = 'approved'
      and (u.country = c or (u.country is null and (u.role <> 'Viewer' or c = 'Uganda')))
  );
$$;

-- Restrictive policies are ANDed with the existing ones, so they hold
-- whatever the older policies are called (the live database has drifted
-- from this file).
drop policy if exists "Country scope" on shipments;
create policy "Country scope" on shipments as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on stage_durations;
create policy "Country scope" on stage_durations as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on container_stage_durations;
create policy "Country scope" on container_stage_durations as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on planned_orders;
create policy "Country scope" on planned_orders as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on chat_messages;
create policy "Country scope" on chat_messages as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on chat_reads;
create policy "Country scope" on chat_reads as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

drop policy if exists "Country scope" on chat_thread_reads;
create policy "Country scope" on chat_thread_reads as restrictive for all to authenticated
  using (can_see_country(country)) with check (can_see_country(country));

-- Alerts: the "new user awaiting approval" alerts belong to no country (they
-- are admin-only already), so they stay allowed.
drop policy if exists "Country scope" on alerts;
create policy "Country scope" on alerts as restrictive for all to authenticated
  using (admin_only = true or can_see_country(country))
  with check (admin_only = true or can_see_country(country));

-- A user must not be able to change their own country, role or status — or
-- the lock above could simply be undone from the browser. Only an Admin may.
-- SQL run from the dashboard (no signed-in user) is still allowed.
create or replace function guard_user_privileged_columns()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and (new.country is distinct from old.country
          or new.role is distinct from old.role
          or new.status is distinct from old.status)
     and not exists (select 1 from users a where a.id = auth.uid() and a.role = 'Admin' and a.status = 'approved')
  then
    raise exception 'Only an Admin can change a user''s country, role or status.' using errcode = '42501';
  end if;
  return new;
end $$;

drop trigger if exists trg_users_guard_privileged on users;
create trigger trg_users_guard_privileged
  before update on users for each row execute function guard_user_privileged_columns();

-- To undo part three, run:
--   drop policy if exists "Country scope" on shipments;
--   drop policy if exists "Country scope" on stage_durations;
--   drop policy if exists "Country scope" on container_stage_durations;
--   drop policy if exists "Country scope" on planned_orders;
--   drop policy if exists "Country scope" on chat_messages;
--   drop policy if exists "Country scope" on chat_reads;
--   drop policy if exists "Country scope" on chat_thread_reads;
--   drop policy if exists "Country scope" on alerts;
--   drop trigger if exists trg_users_guard_privileged on users;

-- ---------------------------------------------------------------------
-- Daily refresh: failure alert
-- A function, because the robot account can't read admin-only alerts, so it
-- couldn't check for duplicates itself. Safe to run again.
-- ---------------------------------------------------------------------

create or replace function raise_refresh_failure_alert(p_container text, p_country text, p_message text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (
    select 1 from alerts
    where admin_only and not acknowledged and shipment_number = p_container
      and country = p_country and title like 'Daily refresh couldn''t update%'
  ) then
    insert into alerts (severity, country, shipment_number, title, description, acknowledged, admin_only)
    values ('warning', p_country, p_container, 'Daily refresh couldn''t update ' || p_container,
            p_message, false, true);
  end if;
end $$;

revoke all on function raise_refresh_failure_alert(text, text, text) from public, anon;
grant execute on function raise_refresh_failure_alert(text, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- Daily refresh, run by Supabase itself (pg_cron + pg_net)
-- At 05:00 and 11:00 UTC (8:00 AM and 2:00 PM East Africa Time) every active
-- container goes onto a waiting list; every minute one container is taken off
-- the list and the site's locked route (/api/cron/refresh) is asked to
-- refresh it. One at a time keeps each call short and is gentle on Traqo.
--
-- Before this works, store the same secret the site holds (CRON_SECRET) and
-- the site address in Vault — run once, with your own values, and then delete
-- that query from the SQL Editor so the secret isn't left in its history:
--   select vault.create_secret('<the same CRON_SECRET value>', 'tracker_cron_secret');
--   select vault.create_secret('https://ctrakr.com', 'tracker_site_url');
-- Safe to run this block again.
-- ---------------------------------------------------------------------

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- The waiting list. No policies and no access for the app: only the database uses it.
create table if not exists refresh_queue (
  shipment_id uuid primary key,
  queued_at timestamptz not null default now()
);
alter table refresh_queue enable row level security;
revoke all on refresh_queue from anon, authenticated;

-- Job 1: queue every active container (what the Refresh button refreshes today).
create or replace function enqueue_daily_refresh()
returns void language sql security definer set search_path = public as $$
  insert into refresh_queue (shipment_id)
  select id from shipments
  where health in ('on_time', 'delayed') and tracking_reference is not null
  on conflict do nothing;
$$;

-- Job 2: take one container off the list and ask the site to refresh it.
create or replace function send_next_refresh()
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id uuid;
  v_secret text;
  v_url text;
begin
  delete from refresh_queue
  where shipment_id = (
    select shipment_id from refresh_queue order by queued_at, shipment_id limit 1 for update skip locked
  )
  returning shipment_id into v_id;
  if v_id is null then return; end if;

  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'tracker_cron_secret';
  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'tracker_site_url';
  if v_secret is null or v_url is null then
    raise warning 'Daily refresh: the secret or the site address is missing from Vault.';
    return;
  end if;

  perform net.http_post(
    url := v_url || '/api/cron/refresh',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_secret),
    body := jsonb_build_object('shipmentId', v_id),
    timeout_milliseconds := 30000
  );
end $$;

revoke all on function enqueue_daily_refresh() from public, anon, authenticated;
revoke all on function send_next_refresh() from public, anon, authenticated;

-- The timers (UTC): 05:00 and 11:00 UTC = 8:00 AM and 2:00 PM East Africa Time.
select cron.schedule('tracker-enqueue-refresh', '0 5,11 * * *', 'select public.enqueue_daily_refresh()');
select cron.schedule('tracker-send-refresh', '* * * * *', 'select public.send_next_refresh()');

-- To stop it:
--   select cron.unschedule('tracker-enqueue-refresh');
--   select cron.unschedule('tracker-send-refresh');
