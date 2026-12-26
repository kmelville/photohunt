-- =====================================================================
-- Photo Hunt — upgrade for databases set up with the FIRST version of
-- schema.sql. Only run this if you already ran the old schema.sql.
-- (A fresh setup only needs the current schema.sql.)
-- =====================================================================

alter table public.locations add column if not exists lat double precision;
alter table public.locations add column if not exists lng double precision;

alter table public.hints alter column text drop not null;
alter table public.hints add column if not exists radius_m int;
alter table public.hints add column if not exists center_lat double precision;
alter table public.hints add column if not exists center_lng double precision;

-- Players must not be able to read a spot's exact coordinates
revoke select on public.locations from anon, authenticated;
grant select (id, sort, name, photo_path) on public.locations to anon, authenticated;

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
                          '{}')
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

grant execute on function
  public.admin_spots(text),
  public.admin_save_spot(text, jsonb),
  public.admin_delete_spot(text, int),
  public.admin_save_team(text, jsonb),
  public.admin_delete_team(text, int),
  public.admin_save_settings(text, jsonb),
  public.admin_change_pin(text, text)
to anon, authenticated;

drop policy if exists "app uploads originals" on storage.objects;
create policy "app uploads originals" on storage.objects
  for insert to anon, authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = 'originals');
