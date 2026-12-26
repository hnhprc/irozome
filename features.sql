-- Apply in Supabase SQL Editor to enable palette covers, canvases, and memory deletion.
-- Monthly images use the existing owner-scoped iro_months row; no public storage bucket is needed.
alter table public.iro_months
  add column if not exists image_data text,
  add column if not exists image_crop jsonb not null
    default '{"x":50,"y":50,"zoom":1}'::jsonb;

alter table public.iro_months enable row level security;

do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_policies
    where schemaname = 'public'
      and tablename = 'iro_months'
      and policyname = 'iro_months_owner_guard'
  ) then
    create policy iro_months_owner_guard
      on public.iro_months
      as restrictive
      for all
      to authenticated
      using (owner = (select auth.uid()))
      with check (owner = (select auth.uid()));
  end if;
end;
$$;

alter table public.iro_themes
  add column if not exists cover_color text;

alter table public.iro_canvases
  add column if not exists theme_id uuid references public.iro_themes(id) on delete set null;

with unique_theme_matches as (
  select c.id, (array_agg(t.id))[1] as theme_id
  from public.iro_canvases c
  join public.iro_themes t
    on t.title = c.title
   and t.prompt = c.prompt
  where c.theme_id is null
  group by c.id
  having count(*) = 1
)
update public.iro_canvases c
set theme_id = matches.theme_id
from unique_theme_matches matches
where c.id = matches.id;

create or replace function public.iro_create_canvas(theme_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.iro_themes;
  c uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in first.';
  end if;

  select * into t
  from public.iro_themes
  where id = theme_id;

  if not found then
    raise exception 'Theme no longer exists.';
  end if;

  insert into public.iro_canvases(owner, title, prompt, theme_id)
  values(auth.uid(), t.title, t.prompt, theme_id)
  returning id into c;

  insert into public.iro_canvas_members(canvas, person)
  values(c, auth.uid());

  return c;
end;
$$;

grant execute on function public.iro_create_canvas(uuid) to authenticated;

create or replace function public.iro_delete_canvas(canvas_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  deleted_theme_id uuid;
  deleted_title text;
  deleted_prompt text;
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
    )
  returning c.theme_id, c.title, c.prompt
    into deleted_theme_id, deleted_title, deleted_prompt;

  if not found then
    raise exception 'Canvas not found or you are not allowed to delete it.'
      using errcode = '42501';
  end if;

  if deleted_theme_id is null then
    select (array_agg(t.id))[1]
      into deleted_theme_id
    from public.iro_themes t
    where t.title = deleted_title
      and t.prompt = deleted_prompt
      and t.owner = auth.uid()
    group by t.title, t.prompt
    having count(*) = 1;
  end if;

  if deleted_theme_id is not null
     and exists (
       select 1 from public.iro_themes t
       where t.id = deleted_theme_id
         and t.owner = auth.uid()
     ) then
    delete from public.iro_canvases c
    where c.theme_id = deleted_theme_id
       or (
         c.theme_id is null
         and c.title = deleted_title
         and c.prompt = deleted_prompt
         and (
           select count(*)
           from public.iro_themes matching
           where matching.title = deleted_title
             and matching.prompt = deleted_prompt
         ) = 1
       );

    delete from public.iro_themes t
    where t.id = deleted_theme_id
      and t.owner = auth.uid()
      and not exists (
        select 1
        from public.iro_canvases remaining
        where remaining.theme_id = deleted_theme_id
           or (
             remaining.theme_id is null
             and remaining.title = deleted_title
             and remaining.prompt = deleted_prompt
           )
      );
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
         or (
           c.theme_id is null
           and c.title = t.title
           and c.prompt = t.prompt
         )
    );

  if not found then
    raise exception 'Delete canvases created from this theme before removing its proposal.'
      using errcode = '42501';
  end if;
end;
$$;

revoke all on function public.iro_delete_theme_proposal(uuid) from public;
grant execute on function public.iro_delete_theme_proposal(uuid) to authenticated;

create or replace function public.iro_delete_entry(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not exists (
    select 1
    from public.iro_entries e
    where e.id = entry_id
      and e.owner = auth.uid()
  ) then
    raise exception 'Memory not found or you are not allowed to delete it.'
      using errcode = '42501';
  end if;

  delete from public.iro_stars
  where entry = entry_id;

  delete from public.iro_entries
  where id = entry_id
    and owner = auth.uid();
end;
$$;

revoke all on function public.iro_delete_entry(uuid) from public;
grant execute on function public.iro_delete_entry(uuid) to authenticated;

create or replace function public.iro_friend_media(target_owner uuid)
returns table(entry_id uuid, photo text, music text)
language sql
stable
security definer
set search_path = ''
as $$
  select e.id, e.photo, e.music
  from public.iro_entries e
  where e.owner = target_owner
    and auth.uid() is not null
    and exists (
      select 1
      from public.iro_friends f
      where f.accepted is true
        and (
          (f.sender = auth.uid() and f.recipient = target_owner)
          or (f.recipient = auth.uid() and f.sender = target_owner)
        )
    );
$$;

revoke all on function public.iro_friend_media(uuid) from public;
grant execute on function public.iro_friend_media(uuid) to authenticated;

notify pgrst, 'reload schema';
