-- =====================================================================
-- Photo Hunt — upgrade 2: anyone can vote for any photo, no team needed.
-- Run this once in Supabase > SQL Editor if your database is already set
-- up (it is safe to run after upgrade.sql or on a current schema.sql).
-- =====================================================================

alter table public.votes alter column voter_team_id drop not null;

drop function if exists public.cast_vote(uuid, int, int, int);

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

grant execute on function public.cast_vote(uuid, int, int) to anon, authenticated;
