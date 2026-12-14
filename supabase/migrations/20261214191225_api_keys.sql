-- API keys (xdjs/MusicNerdWeb#1761): long-lived keys for partner servers; additive. A key acts as
-- the user who made it. Only the key's HMAC-SHA256 under API_KEY_SECRET is stored (key_hash);
-- revoking sets revoked_at; last_used is when a request last used the key.
-- Written and read by MusicNerdAPI. Moved from MusicNerdWeb#1748 (drizzle 0072).
-- Idempotent: staging already has this table, applied by hand while #1748 was tested.
set local lock_timeout = '5s';

create table if not exists public.api_keys (
  id uuid primary key default extensions.uuid_generate_v4() not null,
  user_id uuid not null,
  name text not null,
  key_hash text not null,
  created_at timestamp with time zone default now() not null,
  revoked_at timestamp with time zone,
  last_used timestamp with time zone,
  constraint api_keys_key_hash unique (key_hash)
);

-- Staging's table predates last_used.
alter table public.api_keys add column if not exists last_used timestamp with time zone;

alter table public.api_keys enable row level security;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'api_keys_user_id_users_id_fk') then
    alter table public.api_keys add constraint api_keys_user_id_users_id_fk
      foreign key (user_id) references public.users (id) on delete cascade on update no action;
  end if;
end $$;

create index if not exists api_keys_user_id on public.api_keys using btree (user_id);

drop policy if exists mnweb_select_api_keys on public.api_keys;
create policy mnweb_select_api_keys on public.api_keys as permissive for select to mnweb using (true);
drop policy if exists mnweb_insert_api_keys on public.api_keys;
create policy mnweb_insert_api_keys on public.api_keys as permissive for insert to mnweb with check (true);
drop policy if exists mnweb_update_api_keys on public.api_keys;
create policy mnweb_update_api_keys on public.api_keys as permissive for update to mnweb using (true) with check (true);

revoke all on public.api_keys from public, anon, authenticated, mnweb;
grant select, insert, update on public.api_keys to mnweb;
