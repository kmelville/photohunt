-- =====================================================================
-- Photo Hunt — upgrade 4: adds the play area outline.
-- Run once in Supabase > SQL Editor.
-- =====================================================================

alter table public.game add column if not exists boundary jsonb not null default '[]'::jsonb;
alter table public.game add column if not exists area_note text;
grant select (boundary, area_note) on public.game to anon, authenticated;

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

grant execute on function public.admin_save_area(text, jsonb, text) to anon, authenticated;
