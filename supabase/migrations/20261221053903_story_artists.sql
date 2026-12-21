-- Story artists (xdjs/MusicNerdWeb#1724): the other artists a story also belongs to; additive.
-- A story is still saved once, under the artist whose research found it (stories.artist_id).
-- A row here adds a second artist it is about, so a story of how two artists made a song
-- shows in both artists' stories without being researched or stored twice.
-- Written and read by MusicNerdAPI. Deleting a story or an artist removes its rows.
set local lock_timeout = '5s';

create table if not exists public.story_artists (
  story_id uuid not null,
  artist_id uuid not null,
  created_at timestamp with time zone default now() not null,
  constraint story_artists_pkey primary key (story_id, artist_id)
);

alter table public.story_artists enable row level security;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'story_artists_story_id_stories_id_fk') then
    alter table public.story_artists add constraint story_artists_story_id_stories_id_fk
      foreign key (story_id) references public.stories (id) on delete cascade on update no action;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'story_artists_artist_id_artists_id_fk') then
    alter table public.story_artists add constraint story_artists_artist_id_artists_id_fk
      foreign key (artist_id) references public.artists (id) on delete cascade on update no action;
  end if;
end $$;

-- The primary key serves "this story's artists"; this serves "this artist's linked stories".
create index if not exists story_artists_artist_id on public.story_artists using btree (artist_id);

drop policy if exists mnweb_select_story_artists on public.story_artists;
create policy mnweb_select_story_artists on public.story_artists as permissive for select to mnweb using (true);
drop policy if exists mnweb_insert_story_artists on public.story_artists;
create policy mnweb_insert_story_artists on public.story_artists as permissive for insert to mnweb with check (true);
drop policy if exists mnweb_delete_story_artists on public.story_artists;
create policy mnweb_delete_story_artists on public.story_artists as permissive for delete to mnweb using (true);

revoke all on public.story_artists from public, anon, authenticated, mnweb;
grant select, insert, delete on public.story_artists to mnweb;
