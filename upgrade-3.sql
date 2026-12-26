-- =====================================================================
-- Photo Hunt — upgrade 3: fixes "DELETE requires a WHERE clause" when
-- using Reset game. Run once in Supabase > SQL Editor.
-- =====================================================================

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
