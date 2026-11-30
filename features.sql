-- Apply in Supabase SQL Editor to enable owner and proposer canvas deletion.
create or replace function public.iro_delete_canvas(canvas_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  delete from public.iro_canvases c
  where c.id = canvas_id
    and (
      c.owner = auth.uid()
      or exists (
        select 1
        from public.iro_themes t
        where t.id = c.theme_id
          and t.owner = auth.uid()
      )
    );

  if not found then
    raise exception 'Canvas not found or you are not allowed to delete it.'
      using errcode = '42501';
  end if;
end;
$$;

revoke all on function public.iro_delete_canvas(uuid) from public;
grant execute on function public.iro_delete_canvas(uuid) to authenticated;

create or replace function public.iro_delete_theme_proposal(target_theme_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  delete from public.iro_themes t
  where t.id = target_theme_id
    and t.owner = auth.uid()
    and not exists (
      select 1
      from public.iro_canvases c
      where c.theme_id = t.id
    );

  if not found then
    raise exception 'Delete canvases created from this theme before removing its proposal.'
      using errcode = '42501';
  end if;
end;
$$;

revoke all on function public.iro_delete_theme_proposal(uuid) from public;
grant execute on function public.iro_delete_theme_proposal(uuid) to authenticated;
