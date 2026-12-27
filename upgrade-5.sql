-- =====================================================================
-- Photo Hunt — upgrade 5: vote points by placement (10 / 5 / 2).
-- Run once in Supabase > SQL Editor.
-- =====================================================================

alter table public.game add column if not exists vote_bonus int[] not null default '{10,5,2}';
grant select (vote_bonus) on public.game to anon, authenticated;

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
