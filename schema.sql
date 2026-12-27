-- =====================================================================
-- Photo Hunt — Supabase schema
-- Paste this whole file into Supabase > SQL Editor and click Run.
-- Then edit the SEED DATA section at the bottom (or use the Table Editor).
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------

create table if not exists public.game (
  id                int primary key default 1 check (id = 1),
  title             text not null default 'Photo Hunt',
  phase             text not null default 'setup'
                    check (phase in ('setup','hunt','voting','results')),
  hunt_started_at   timestamptz,
  hunt_ends_at      timestamptz,
  hint_interval_min int  not null default 15 check (hint_interval_min > 0),
  points_found      int  not null default 10,
  speed_bonus       int[] not null default '{5,3,1}',  -- 1st, 2nd, 3rd team to find a spot
  hint_cost         int  not null default 2,           -- subtracted per hint used on a spot you find
  points_per_vote   int  not null default 2,           -- no longer used
  vote_bonus        int[] not null default '{10,5,2}', -- 1st, 2nd, 3rd most votes on a spot
  boundary          jsonb not null default '[]'::jsonb,  -- play area corners: [[lat, lng], ...]
  area_note         text,
  admin_pin_hash    text not null
);

create table if not exists public.locations (
  id          serial primary key,
  sort        int  not null default 0,
  name        text not null,              -- shown to players, e.g. 'Spot 1' or a playful title
  photo_path  text not null,              -- path in the 'photos' bucket, e.g. 'originals/spot-1.jpg'
  lat         double precision,           -- exact spot (never shown to players)
  lng         double precision
);

create table if not exists public.hints (
  id           serial primary key,
  location_id  int  not null references public.locations(id) on delete cascade,
  level        int  not null check (level between 1 and 5),
  text         text,                       -- optional note shown with the hint
  radius_m     int,                        -- map circle size in meters
  center_lat   double precision,           -- circle center, offset from the real spot
  center_lng   double precision,
  map_url      text,                       -- optional https link (legacy; the admin screen uses circles)
  unique (location_id, level)
);

create table if not exists public.teams (
  id         serial primary key,
  name       text not null,
  color      text not null default '#0f6e6e',
  join_code  text not null unique
);

create table if not exists public.submissions (
  id                  serial primary key,
  team_id             int not null references public.teams(id) on delete cascade,
  location_id         int not null references public.locations(id) on delete cascade,
  photo_path          text not null,
  first_submitted_at  timestamptz not null default now(),  -- used for speed bonus
  updated_at          timestamptz not null default now(),
  unique (team_id, location_id)
);

create table if not exists public.hint_uses (
  team_id      int not null references public.teams(id) on delete cascade,
  location_id  int not null references public.locations(id) on delete cascade,
  level        int not null,
  used_at      timestamptz not null default now(),
  primary key (team_id, location_id, level)
);

create table if not exists public.votes (
  voter_id       uuid not null,             -- random id stored on each phone
  voter_team_id  int  references public.teams(id) on delete cascade,  -- no longer used
  location_id    int  not null references public.locations(id) on delete cascade,
  team_id        int  not null references public.teams(id) on delete cascade,
  created_at     timestamptz not null default now(),
  primary key (voter_id, location_id)
);

-- ---------------------------------------------------------------------
-- Row-level security: the public key can only READ what's safe to show.
-- All writes go through the functions below, which enforce the rules.
-- ---------------------------------------------------------------------

alter table public.game        enable row level security;
alter table public.locations   enable row level security;
alter table public.hints       enable row level security;
alter table public.teams       enable row level security;
alter table public.submissions enable row level security;
alter table public.hint_uses   enable row level security;
alter table public.votes       enable row level security;

revoke all on public.game, public.locations, public.hints, public.teams,
              public.submissions, public.hint_uses, public.votes
  from anon, authenticated;

-- Game settings (everything except the admin PIN hash)
create policy "read game" on public.game for select using (true);
grant select (id, title, phase, hunt_started_at, hunt_ends_at, hint_interval_min,
              points_found, speed_bonus, hint_cost, points_per_vote,
              boundary, area_note, vote_bonus)
  on public.game to anon, authenticated;

-- Spots and team names are public; team join codes are not
create policy "read locations" on public.locations for select using (true);
grant select (id, sort, name, photo_path) on public.locations to anon, authenticated;

create policy "read teams" on public.teams for select using (true);
grant select (id, name, color) on public.teams to anon, authenticated;

-- Hints: never readable directly (only via my_hints after unlocking)

-- Other teams' photos stay hidden until voting starts
create policy "read submissions after hunt" on public.submissions for select
  using ((select phase from public.game where id = 1) in ('voting','results'));
grant select on public.submissions to anon, authenticated;

-- Hint usage and votes are revealed with the results
create policy "read hint uses at results" on public.hint_uses for select
  using ((select phase from public.game where id = 1) = 'results');
grant select on public.hint_uses to anon, authenticated;

create policy "read votes at results" on public.votes for select
  using ((select phase from public.game where id = 1) = 'results');
grant select on public.votes to anon, authenticated;

-- ---------------------------------------------------------------------
-- Internal helpers (not callable from the app)
-- ---------------------------------------------------------------------

create or replace function public._team_by_code(p_code text)
returns public.teams
language sql security definer stable
set search_path = public
as $$
  select * from public.teams
  where upper(join_code) = upper(trim(p_code))
  limit 1;
$$;

create or replace function public._is_admin(p_pin text)
returns boolean
language sql security definer stable
set search_path = public, extensions
as $$
  select exists (
    select 1 from public.game
    where id = 1 and admin_pin_hash = crypt(p_pin, admin_pin_hash)
  );
$$;

revoke execute on function public._team_by_code(text) from public, anon, authenticated;
revoke execute on function public._is_admin(text)    from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Player functions
-- ---------------------------------------------------------------------

create or replace function public.join_team(p_code text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare t public.teams;
begin
  t := public._team_by_code(p_code);
  if t.id is null then
    raise exception 'That team code doesn’t match any team.';
  end if;
  return jsonb_build_object('id', t.id, 'name', t.name, 'color', t.color);
end $$;

create or replace function public.hint_levels()
returns jsonb
language sql security definer stable
set search_path = public
as $$
  select coalesce(jsonb_object_agg(location_id, n), '{}'::jsonb)
  from (select location_id, count(*) as n from public.hints group by location_id) x;
$$;

create or replace function public.my_submissions(p_code text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare t public.teams;
begin
  t := public._team_by_code(p_code);
  if t.id is null then raise exception 'Unknown team code.'; end if;
  return coalesce((
    select jsonb_agg(to_jsonb(s)) from public.submissions s where s.team_id = t.id
  ), '[]'::jsonb);
end $$;

create or replace function public.my_hints(p_code text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare t public.teams;
begin
  t := public._team_by_code(p_code);
  if t.id is null then raise exception 'Unknown team code.'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'location_id', h.location_id, 'level', h.level,
             'text', h.text, 'map_url', h.map_url, 'radius_m', h.radius_m,
             'center_lat', h.center_lat, 'center_lng', h.center_lng, 'used_at', u.used_at)
           order by h.location_id, h.level)
    from public.hint_uses u
    join public.hints h on h.location_id = u.location_id and h.level = u.level
    where u.team_id = t.id
  ), '[]'::jsonb);
end $$;

create or replace function public.submit_photo(p_code text, p_location int, p_path text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  g public.game;
  t public.teams;
  r public.submissions;
begin
  select * into g from public.game where id = 1;
  if g.phase <> 'hunt' then
    raise exception 'Submissions are closed.';
  end if;
  -- one minute of grace for slow uploads
  if g.hunt_ends_at is not null and now() > g.hunt_ends_at + interval '1 minute' then
    raise exception 'Time is up. Submissions are closed.';
  end if;

  t := public._team_by_code(p_code);
  if t.id is null then raise exception 'Unknown team code.'; end if;
  if not exists (select 1 from public.locations l where l.id = p_location) then
    raise exception 'Unknown spot.';
  end if;
  if p_path not like ('submissions/' || t.id || '/%') then
    raise exception 'Invalid photo path.';
  end if;

  insert into public.submissions as s (team_id, location_id, photo_path)
  values (t.id, p_location, p_path)
  on conflict (team_id, location_id)
  do update set photo_path = excluded.photo_path, updated_at = now()
  returning * into r;

  return to_jsonb(r);
end $$;

create or replace function public.use_hint(p_code text, p_location int)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  g public.game;
  t public.teams;
  earned int;
  used int;
  next_level int;
  hh public.hints;
begin
  select * into g from public.game where id = 1;
  if g.phase <> 'hunt' or g.hunt_started_at is null then
    raise exception 'Hints are only available during the hunt.';
  end if;

  t := public._team_by_code(p_code);
  if t.id is null then raise exception 'Unknown team code.'; end if;

  if exists (select 1 from public.submissions s
             where s.team_id = t.id and s.location_id = p_location) then
    raise exception 'Your team already found this spot.';
  end if;

  earned := floor(extract(epoch from (now() - g.hunt_started_at)) / (g.hint_interval_min * 60));
  select count(*) into used from public.hint_uses u where u.team_id = t.id;
  if used >= earned then
    raise exception 'No hint tokens available yet.';
  end if;

  select count(*) + 1 into next_level
  from public.hint_uses u where u.team_id = t.id and u.location_id = p_location;

  select * into hh from public.hints h
  where h.location_id = p_location and h.level = next_level;
  if hh.id is null then
    raise exception 'No more hints for this spot.';
  end if;

  insert into public.hint_uses (team_id, location_id, level)
  values (t.id, p_location, next_level);

  return jsonb_build_object('location_id', p_location, 'level', next_level,
                            'text', hh.text, 'map_url', hh.map_url, 'radius_m', hh.radius_m,
                            'center_lat', hh.center_lat, 'center_lng', hh.center_lng, 'used_at', now());
end $$;

create or replace function public.my_votes(p_voter uuid)
returns jsonb
language sql security definer stable
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('location_id', location_id, 'team_id', team_id)), '[]'::jsonb)
  from public.votes where voter_id = p_voter;
$$;

create or replace function public.cast_vote(p_voter uuid, p_location int, p_team int)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare g public.game;
begin
  select * into g from public.game where id = 1;
  if g.phase <> 'voting' then
    raise exception 'Voting is closed.';
  end if;
  if not exists (select 1 from public.submissions s
                 where s.team_id = p_team and s.location_id = p_location) then
    raise exception 'That team didn’t submit a photo for this spot.';
  end if;

  insert into public.votes (voter_id, location_id, team_id)
  values (p_voter, p_location, p_team)
  on conflict (voter_id, location_id)
  do update set team_id = excluded.team_id, created_at = now();

  return jsonb_build_object('location_id', p_location, 'team_id', p_team);
end $$;

-- ---------------------------------------------------------------------
-- Admin functions (all require the admin PIN)
-- ---------------------------------------------------------------------

create or replace function public.admin_login(p_pin text)
returns boolean
language sql security definer stable
set search_path = public
as $$ select public._is_admin(p_pin); $$;

create or replace function public.admin_set_phase(p_pin text, p_phase text, p_minutes int default null)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if p_phase not in ('setup','hunt','voting','results') then
    raise exception 'Unknown phase.';
  end if;

  if p_phase = 'hunt' then
    update public.game set hunt_started_at = coalesce(hunt_started_at, now()) where id = 1;
    if p_minutes is not null then
      update public.game set hunt_ends_at = now() + make_interval(mins => p_minutes) where id = 1;
    end if;
  end if;

  update public.game set phase = p_phase where id = 1;
end $$;

create or replace function public.admin_reset(p_pin text)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  -- Supabase blocks deletes without a WHERE clause, so these say "where true"
  delete from public.votes where true;
  delete from public.hint_uses where true;
  delete from public.submissions where true;
  update public.game
     set phase = 'setup', hunt_started_at = null, hunt_ends_at = null
   where id = 1;
end $$;

create or replace function public.admin_status(p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  return jsonb_build_object(
    'teams',       coalesce((select jsonb_agg(jsonb_build_object(
                     'id', id, 'name', name, 'color', color, 'join_code', join_code) order by id)
                   from public.teams), '[]'::jsonb),
    'submissions', coalesce((select jsonb_agg(to_jsonb(s) order by s.first_submitted_at)
                   from public.submissions s), '[]'::jsonb),
    'hint_uses',   coalesce((select jsonb_agg(to_jsonb(u)) from public.hint_uses u), '[]'::jsonb),
    'votes_cast',  (select count(*) from public.votes),
    'voters',      (select count(distinct voter_id) from public.votes)
  );
end $$;

-- Spot, hint, team and settings editing (used by the admin screen)

create or replace function public.admin_spots(p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', l.id, 'sort', l.sort, 'name', l.name, 'photo_path', l.photo_path,
      'lat', l.lat, 'lng', l.lng,
      'hints', coalesce((
        select jsonb_agg(jsonb_build_object(
          'level', h.level, 'text', h.text, 'radius_m', h.radius_m,
          'center_lat', h.center_lat, 'center_lng', h.center_lng) order by h.level)
        from public.hints h where h.location_id = l.id), '[]'::jsonb)
    ) order by l.sort, l.id)
    from public.locations l
  ), '[]'::jsonb);
end $$;

create or replace function public.admin_save_spot(p_pin text, p_spot jsonb)
returns int
language plpgsql security definer
set search_path = public
as $$
declare v_id int;
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if coalesce(trim(p_spot->>'name'), '') = '' then raise exception 'Give the spot a name.'; end if;
  if coalesce(p_spot->>'photo_path', '') not like 'originals/%' then raise exception 'Add a photo for the spot.'; end if;
  if jsonb_array_length(coalesce(p_spot->'hints', '[]'::jsonb)) > 5 then raise exception 'A spot can have at most 5 hints.'; end if;

  v_id := nullif(p_spot->>'id', '')::int;
  if v_id is null then
    insert into public.locations (sort, name, photo_path, lat, lng)
    values (coalesce((p_spot->>'sort')::int, 0), trim(p_spot->>'name'), p_spot->>'photo_path',
            (p_spot->>'lat')::float8, (p_spot->>'lng')::float8)
    returning id into v_id;
  else
    update public.locations
       set sort = coalesce((p_spot->>'sort')::int, 0),
           name = trim(p_spot->>'name'),
           photo_path = p_spot->>'photo_path',
           lat = (p_spot->>'lat')::float8,
           lng = (p_spot->>'lng')::float8
     where id = v_id;
    if not found then raise exception 'That spot no longer exists.'; end if;
  end if;

  delete from public.hints where location_id = v_id;
  insert into public.hints (location_id, level, text, radius_m, center_lat, center_lng)
  select v_id, e.ord::int, nullif(trim(e.x->>'text'), ''),
         (e.x->>'radius_m')::int, (e.x->>'center_lat')::float8, (e.x->>'center_lng')::float8
  from jsonb_array_elements(coalesce(p_spot->'hints', '[]'::jsonb)) with ordinality as e(x, ord);

  return v_id;
end $$;

create or replace function public.admin_delete_spot(p_pin text, p_id int)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  delete from public.locations where id = p_id;
end $$;

create or replace function public.admin_save_team(p_pin text, p_team jsonb)
returns int
language plpgsql security definer
set search_path = public
as $$
declare v_id int;
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if coalesce(trim(p_team->>'name'), '') = '' then raise exception 'Give the team a name.'; end if;
  if coalesce(trim(p_team->>'join_code'), '') = '' then raise exception 'Give the team a code.'; end if;
  v_id := nullif(p_team->>'id', '')::int;
  begin
    if v_id is null then
      insert into public.teams (name, color, join_code)
      values (trim(p_team->>'name'), coalesce(p_team->>'color', '#0f6e6e'), upper(trim(p_team->>'join_code')))
      returning id into v_id;
    else
      update public.teams
         set name = trim(p_team->>'name'),
             color = coalesce(p_team->>'color', color),
             join_code = upper(trim(p_team->>'join_code'))
       where id = v_id;
    end if;
  exception when unique_violation then
    raise exception 'Another team already uses that code.';
  end;
  return v_id;
end $$;

create or replace function public.admin_delete_team(p_pin text, p_id int)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  delete from public.teams where id = p_id;
end $$;

create or replace function public.admin_save_settings(p_pin text, p_s jsonb)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if coalesce((p_s->>'hint_interval_min')::int, 0) < 1 then raise exception 'Hint interval must be at least 1 minute.'; end if;
  update public.game set
    title             = coalesce(nullif(trim(p_s->>'title'), ''), title),
    hint_interval_min = (p_s->>'hint_interval_min')::int,
    points_found      = coalesce((p_s->>'points_found')::int, points_found),
    hint_cost         = coalesce((p_s->>'hint_cost')::int, hint_cost),
    points_per_vote   = coalesce((p_s->>'points_per_vote')::int, points_per_vote),
    speed_bonus       = coalesce(
                          (select array_agg(v::int) from jsonb_array_elements_text(p_s->'speed_bonus') as v),
                          '{}'),
    vote_bonus        = case when p_s ? 'vote_bonus' then coalesce(
                          (select array_agg(v::int) from jsonb_array_elements_text(p_s->'vote_bonus') as v),
                          '{}') else vote_bonus end
  where id = 1;
end $$;

create or replace function public.admin_change_pin(p_pin text, p_new text)
returns void
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if length(coalesce(p_new, '')) < 4 then raise exception 'Use at least 4 characters for the PIN.'; end if;
  update public.game set admin_pin_hash = crypt(p_new, gen_salt('bf')) where id = 1;
end $$;

create or replace function public.admin_save_area(p_pin text, p_boundary jsonb, p_note text)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public._is_admin(p_pin) then raise exception 'Wrong admin PIN.'; end if;
  if p_boundary is null or jsonb_typeof(p_boundary) <> 'array' then
    raise exception 'The outline is not valid.';
  end if;
  if jsonb_array_length(p_boundary) in (1, 2) or jsonb_array_length(p_boundary) > 200 then
    raise exception 'An outline needs between 3 and 200 corners.';
  end if;
  update public.game
     set boundary = p_boundary, area_note = nullif(trim(p_note), '')
   where id = 1;
end $$;

grant execute on function
  public.join_team(text),
  public.hint_levels(),
  public.my_submissions(text),
  public.my_hints(text),
  public.submit_photo(text, int, text),
  public.use_hint(text, int),
  public.my_votes(uuid),
  public.cast_vote(uuid, int, int),
  public.admin_login(text),
  public.admin_set_phase(text, text, int),
  public.admin_reset(text),
  public.admin_status(text),
  public.admin_spots(text),
  public.admin_save_spot(text, jsonb),
  public.admin_delete_spot(text, int),
  public.admin_save_team(text, jsonb),
  public.admin_delete_team(text, int),
  public.admin_save_settings(text, jsonb),
  public.admin_change_pin(text, text),
  public.admin_save_area(text, jsonb, text)
to anon, authenticated;

-- ---------------------------------------------------------------------
-- Photo storage: a public bucket. The app uploads team photos into
-- submissions/ and your original photos (from the admin screen) into
-- originals/. Uploads can only add files, never replace or delete them.
-- ---------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', true, 15728640,
        array['image/jpeg','image/png','image/webp','image/heic','image/heif'])
on conflict (id) do nothing;

create policy "app uploads submissions" on storage.objects
  for insert to anon, authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = 'submissions');

create policy "app uploads originals" on storage.objects
  for insert to anon, authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = 'originals');

-- =====================================================================
-- SEED DATA — edit before running, or change it later in Table Editor
-- =====================================================================

-- Admin PIN is 1234 until you change it. To change it later, run:
--   update public.game set admin_pin_hash = extensions.crypt('your-new-pin', extensions.gen_salt('bf')) where id = 1;
insert into public.game (id, title, admin_pin_hash)
values (1, 'Photo Hunt', extensions.crypt('1234', extensions.gen_salt('bf')))
on conflict (id) do nothing;

-- Teams: give each team its code on the day.
insert into public.teams (name, color, join_code) values
  ('Team Red',   '#c8372d', 'RED7'),
  ('Team Blue',  '#2457a6', 'BLUE4'),
  ('Team Green', '#2f7d3b', 'GRN2');

-- Spots and hints: add them on the app's admin screen (your-link/#admin > Spots).
-- Teams and scoring settings can be changed there too.
