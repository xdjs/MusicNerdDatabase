-- Research for Stories and artist chat (xdjs/MusicNerdWeb#1724). The server
-- archives originals. Clients cite their public pages, never these tables.
set local lock_timeout = '5s';

create table mn_private.article_queue (
  id uuid primary key default gen_random_uuid(),
  artist_id uuid not null references public.artists(id) on delete cascade,
  url text not null check (url ~ '^https?://' and octet_length(url) <= 2000),
  requested jsonb not null default '[]' check (jsonb_typeof(requested)='array'),
  status text not null default 'pending' check (status in
    ('pending','running','ready','blocked','unavailable','too_large','unsupported','empty','unresolved')),
  attempts int not null default 0 check (attempts >= 0),
  lease uuid,
  due_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (artist_id,url),
  check ((status='running')=(lease is not null))
);
create index article_queue_due on mn_private.article_queue(due_at,id)
  where status in ('pending','running');

-- Immutable revisions. The proof points to an approved source or records
-- an independent catalog match. A match is separate from public eligibility.
create table mn_private.article_editions (
  id uuid primary key default gen_random_uuid(),
  queue_id uuid not null references mn_private.article_queue(id) on delete cascade,
  digest text not null check (digest ~ '^[0-9a-f]{64}$'),
  final_url text not null check (final_url ~ '^https?://'),
  title text not null,
  byline text,
  published_at text,
  captured_at timestamptz not null default now(),
  body text not null check (length(body)>0),
  subjects jsonb not null default '[]' check (jsonb_typeof(subjects)='array'),
  proof text not null check (proof in ('catalog','vault')),
  vault_id uuid references public.artist_vault_sources(id) on delete cascade,
  vault_hash text,
  check ((proof='vault' and vault_id is not null and vault_hash is not null) or
         (proof='catalog' and vault_id is null and vault_hash is null)),
  unique (queue_id,digest)
);
create index article_editions_latest on mn_private.article_editions(queue_id,captured_at desc);
create index article_editions_vault on mn_private.article_editions(vault_id);

create table mn_private.article_passages (
  edition_id uuid not null references mn_private.article_editions(id) on delete cascade,
  ordinal int not null check (ordinal>=0),
  locator text not null,
  body text not null check (length(body)>0),
  terms tsvector generated always as (to_tsvector('simple'::regconfig, body)) stored,
  primary key (edition_id,ordinal)
);
create index article_passages_terms on mn_private.article_passages using gin(terms);

-- Store the source URL even if an image is unavailable. No public bucket.
create table mn_private.article_images (
  edition_id uuid not null references mn_private.article_editions(id) on delete cascade,
  ordinal int not null check (ordinal>=0),
  url text not null check (url ~ '^https?://'),
  final_url text,
  caption text,
  credit text,
  status text not null check (status in ('saved','blocked','too_large','unavailable','unsupported')),
  mime text,
  digest text,
  content bytea,
  primary key (edition_id,ordinal),
  check ((status='saved' and mime in ('image/jpeg','image/png','image/webp') and mime is not null
    and digest is not null and digest ~ '^[0-9a-f]{64}$' and content is not null
    and octet_length(content) between 5000 and 5000000)
    or (status<>'saved' and content is null and digest is null and mime is null))
);

do $$
declare t text;
begin
  foreach t in array array['article_queue','article_editions','article_passages','article_images'] loop
    execute format('alter table mn_private.%I enable row level security',t);
    execute format('revoke all on mn_private.%I from public, anon, authenticated, mnweb',t);
    execute format('grant select, insert on mn_private.%I to mnweb',t);
    execute format('create policy mnweb_read on mn_private.%I for select to mnweb using (true)',t);
    execute format('create policy mnweb_add on mn_private.%I for insert to mnweb with check (true)',t);
  end loop;
end $$;
grant update on mn_private.article_queue to mnweb;
create policy mnweb_claim on mn_private.article_queue for update to mnweb using (true) with check (true);
