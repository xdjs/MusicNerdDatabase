-- Baseline: the live Music Nerd database schema, pulled by .github/workflows/baseline.yml.
-- Marked applied in production with 'supabase migration repair'; it is replayed only on preview branches.
-- Earlier history: MusicNerdWeb drizzle/ in Git history (xdjs/MusicNerdWeb#1756).

-- Roles referenced by the schema. Created without login if missing; passwords and logins are set outside migrations.
do $$
begin
  if not exists (select from pg_roles where rolname = 'mn_bot') then create role "mn_bot" nologin; end if;
  if not exists (select from pg_roles where rolname = 'mnweb') then create role "mnweb" nologin; end if;
  if not exists (select from pg_roles where rolname = 'webmapdata_editor') then create role "webmapdata_editor" nologin; end if;
end
$$;




SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "mn_private";


ALTER SCHEMA "mn_private" OWNER TO "postgres";


CREATE SCHEMA IF NOT EXISTS "musicnerd_private";


ALTER SCHEMA "musicnerd_private" OWNER TO "postgres";


CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgsodium";






COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "fuzzystrmatch" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "pg_graphql" WITH SCHEMA "graphql";






CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pg_trgm" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "postgres_fdw" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "unaccent" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "vector" WITH SCHEMA "public";






CREATE TYPE "public"."claim_status" AS ENUM (
    'pending',
    'approved',
    'rejected'
);


ALTER TYPE "public"."claim_status" OWNER TO "postgres";


CREATE TYPE "public"."confidence_level" AS ENUM (
    'high',
    'medium',
    'low',
    'manual'
);


ALTER TYPE "public"."confidence_level" OWNER TO "postgres";


CREATE TYPE "public"."exclusion_reason" AS ENUM (
    'conflict',
    'name_mismatch',
    'too_ambiguous'
);


ALTER TYPE "public"."exclusion_reason" OWNER TO "postgres";


CREATE TYPE "public"."platform_type" AS ENUM (
    'social',
    'web3',
    'listen'
);


ALTER TYPE "public"."platform_type" OWNER TO "postgres";


CREATE TYPE "public"."source_status" AS ENUM (
    'pending',
    'approved',
    'rejected'
);


ALTER TYPE "public"."source_status" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."account_display_name"("value" "text") RETURNS "text"
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
 select case when value is null or trim(value)='' or position('@' in value)>0
 then 'Music Nerd member' else left(trim(value),60) end
$$;


ALTER FUNCTION "mn_private"."account_display_name"("value" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."consume_legacy_bio_publication"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
 IF TG_TABLE_NAME = 'artists' THEN
  IF OLD.bio IS DISTINCT FROM NEW.bio THEN
   DELETE FROM mn_private.legacy_bio_publications WHERE artist_id=OLD.id;
  END IF;
 ELSIF TG_TABLE_NAME = 'artist_claims' THEN
  IF TG_OP = 'DELETE' THEN
   DELETE FROM mn_private.legacy_bio_publications WHERE claim_id=OLD.id;
  ELSIF OLD.status IS DISTINCT FROM NEW.status OR OLD.user_id IS DISTINCT FROM NEW.user_id OR OLD.artist_id IS DISTINCT FROM NEW.artist_id THEN
   DELETE FROM mn_private.legacy_bio_publications WHERE claim_id=OLD.id;
  END IF;
 ELSIF TG_TABLE_NAME = 'artist_bio_provenance' THEN
  IF TG_OP <> 'INSERT' THEN
   DELETE FROM mn_private.legacy_bio_publications WHERE artist_id=OLD.artist_id;
  END IF;
  IF TG_OP <> 'DELETE' THEN
   DELETE FROM mn_private.legacy_bio_publications WHERE artist_id=NEW.artist_id;
  END IF;
 ELSIF TG_TABLE_NAME = 'artist_vault_sources' THEN
  IF OLD.status='approved' AND OLD.publication <> 'private' THEN
   IF TG_OP='DELETE' THEN
    DELETE FROM mn_private.legacy_bio_publications WHERE artist_id=OLD.artist_id;
   ELSIF NEW.status <> 'approved' OR NEW.publication='private' OR OLD.artist_id IS DISTINCT FROM NEW.artist_id THEN
    DELETE FROM mn_private.legacy_bio_publications WHERE artist_id=OLD.artist_id;
   END IF;
  END IF;
 END IF;
 RETURN NULL;
END $$;


ALTER FUNCTION "mn_private"."consume_legacy_bio_publication"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."guard_app"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$begin
 if tg_op='UPDATE' and (new.id<>old.id or (new.owner_id is distinct from old.owner_id and current_user not in ('postgres','supabase_admin')) or new.creator<>old.creator or new.kind<>old.kind) then raise exception 'App identity cannot be changed';end if;
 if not mn_private.is_moderator() and (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub') is not null then
  if tg_op='UPDATE' and old.status='archived' and new.status<>'archived' then raise exception 'Ask an admin to restore this protocol';end if;
  if new.status not in ('draft','pending','archived') and not(new.status='published' and mn_private.is_publisher()) then raise exception 'Publishing requires a whitelisted account or admin review';end if;
  if tg_op='INSERT' and new.review_note<>'' then raise exception 'Only moderators can add review notes';end if;
  if tg_op='UPDATE' and new.review_note is distinct from old.review_note then raise exception 'Only moderators can change review notes';end if;
  new.review_note='';
  if new.kind<>'external' then raise exception 'Submissions must link to an external app';end if;
 end if;
 new.updated_at=now();return new;end$$;


ALTER FUNCTION "mn_private"."guard_app"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."guard_comment"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$declare p public.mn_comments;begin
 if tg_op='INSERT' then
  if new.status<>'visible' then raise exception 'Invalid comment status';end if;
  if new.parent is not null then select * into p from public.mn_comments where id=new.parent;
   if p.id is null or p.app<>new.app or p.parent is not null or p.status<>'visible' then raise exception 'Reply must target a visible top-level comment on this app';end if;
  end if;
  if exists(select 1 from public.mn_comments where user_id=auth.uid() and created_at>now()-interval '5 seconds') then raise exception 'Please wait a few seconds before posting again';end if;
  select name into new.name from public.mn_profiles where id=new.author;
 else
  if new.id<>old.id or new.user_id<>old.user_id or new.author<>old.author or new.app<>old.app or new.parent is distinct from old.parent or new.name<>old.name or new.created_at<>old.created_at then raise exception 'Comment identity cannot be changed';end if;
  if not mn_private.is_moderator() and (new.status<>'deleted' or new.text<>'[Deleted]') then raise exception 'You can only delete your own comment';end if;
 end if;return new;end$$;


ALTER FUNCTION "mn_private"."guard_comment"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."guard_profile"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$begin
 if new.id<>old.id or (new.user_id is distinct from old.user_id and current_user not in ('postgres','supabase_admin')) then raise exception 'Profile identity cannot be changed';end if;return new;end$$;


ALTER FUNCTION "mn_private"."guard_profile"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."is_moderator"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
 select auth.uid() is not null and (exists(select 1 from public.users where id=auth.uid() and not coalesce(is_hidden,false) and (is_admin or is_super_admin)) or exists(select 1 from mn_private.moderators where user_id=auth.uid()));
$$;


ALTER FUNCTION "mn_private"."is_moderator"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."is_public_creator_avatar"("object_name" "text") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
 select exists (
  select 1 from public.mn_profiles p join public.users u on u.id=p.user_id
  where u.is_hidden is not true and (
   object_name=u.id::text||'/avatar.webp'
   or (u.privy_user_id is not null and object_name='identity-'||
    encode(extensions.digest(u.privy_user_id,'sha256'),'hex')||'/avatar.webp')
  )
 )
$$;


ALTER FUNCTION "mn_private"."is_public_creator_avatar"("object_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."is_publisher"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
 select auth.uid() is not null and (mn_private.is_moderator() or exists(select 1 from public.users where id=auth.uid() and is_white_listed and not coalesce(is_hidden,false)));
$$;


ALTER FUNCTION "mn_private"."is_publisher"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."lock_lore_activity_events"("p_artist_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
  PERFORM e.id FROM public.artist_activity_events e
  WHERE e.artist_id = p_artist_id
    AND e.id IN (
      SELECT v.activity_id FROM public.artist_vault_sources v
      WHERE v.artist_id = p_artist_id
    )
  ORDER BY e.id
  FOR SHARE OF e;
END;
$$;


ALTER FUNCTION "mn_private"."lock_lore_activity_events"("p_artist_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."publish_protocol"("publishing_key" "text", "protocol" "jsonb") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $_$
declare k mn_private.publishing_keys; result public.mn_apps; existing public.mn_apps; item_id text; requested_status text;
begin
 if publishing_key is null or publishing_key !~ '^mnl_[a-f0-9]{64}$' then raise exception using errcode='28000',message='Invalid publishing key';end if;
 select * into k from mn_private.publishing_keys where key_hash=encode(extensions.digest(publishing_key,'sha256'),'hex') and revoked_at is null and expires_at>now() for update;
 if k.id is null then raise exception using errcode='28000',message='Invalid or expired publishing key';end if;
 if k.last_used_at>clock_timestamp()-interval '2 seconds' then raise exception using errcode='P0002',message='Wait two seconds before publishing again';end if;
 if jsonb_typeof(protocol) is distinct from 'object' or octet_length(protocol::text)>65536 then raise exception using errcode='22023',message='Invalid protocol payload';end if;
 if exists(select 1 from jsonb_object_keys(protocol) as t(key) where key not in ('id','name','description','about','instructions','url','screenshot','source_url','github_url','tools_used','category','embed_mode','permissions','status')) then raise exception using errcode='22023',message='Unknown protocol field';end if;
 item_id=protocol->>'id';requested_status=coalesce(protocol->>'status','published');
 if item_id is null or item_id !~ '^[a-z0-9][a-z0-9-]{2,79}$' or requested_status not in ('published','draft') then raise exception using errcode='22023',message='Invalid id or status';end if;
 if coalesce(length(trim(protocol->>'instructions')),0)=0 or coalesce(protocol->>'url','') !~ '^https://' or coalesce(protocol->>'screenshot','') !~ '^https://' then raise exception using errcode='22023',message='Instructions, HTTPS experience URL and cover URL are required';end if;
 -- Serializes competing keys for the same id as well as retries.
 perform pg_advisory_xact_lock(hashtextextended(item_id,0));
 select * into existing from public.mn_apps where id=item_id for update;
 if existing.id is not null and existing.creator<>k.creator then raise exception using errcode='42501',message='This id belongs to another creator';end if;
 if existing.status='archived' then raise exception using errcode='42501',message='Ask an admin to restore this protocol before updating it';end if;
 if existing.id is not null and existing.kind<>'external' then raise exception using errcode='42501',message='Only external experiences can be updated';end if;
 insert into public.mn_apps(id,creator,owner_id,name,description,about,instructions,source_url,github_url,tools_used,url,screenshot,category,embed_mode,permissions,status)
 values(item_id,k.creator,(select user_id from public.mn_profiles where id=k.creator),protocol->>'name',protocol->>'description',protocol->>'about',protocol->>'instructions',coalesce(protocol->>'source_url',''),coalesce(protocol->>'github_url',''),coalesce(protocol->>'tools_used',''),protocol->>'url',protocol->>'screenshot',coalesce(protocol->>'category','Discover'),coalesce(protocol->>'embed_mode','external'),array(select jsonb_array_elements_text(coalesce(protocol->'permissions','[]'::jsonb))),requested_status)
 on conflict(id) do update set name=excluded.name,description=excluded.description,about=excluded.about,instructions=excluded.instructions,source_url=excluded.source_url,github_url=excluded.github_url,tools_used=excluded.tools_used,url=excluded.url,screenshot=excluded.screenshot,category=excluded.category,embed_mode=excluded.embed_mode,permissions=excluded.permissions,status=excluded.status
 returning * into result;
 update mn_private.publishing_keys set last_used_at=clock_timestamp() where id=k.id;
 return jsonb_build_object('id',result.id,'creator',result.creator,'status',result.status,'updated_at',result.updated_at);
end $_$;


ALTER FUNCTION "mn_private"."publish_protocol"("publishing_key" "text", "protocol" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."require_about_writer_version"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
  IF NEW.bio IS DISTINCT FROM OLD.bio
     AND current_setting('musicnerd.about_writer_version', true) IS DISTINCT FROM '1655-v1'
  THEN
    RAISE EXCEPTION 'About writer is outdated; retry on the current deployment'
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "mn_private"."require_about_writer_version"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."sync_account_name"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
 update public.mn_profiles set name=mn_private.account_display_name(new.username) where user_id=new.id;
 return new;
end $$;


ALTER FUNCTION "mn_private"."sync_account_name"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "mn_private"."use_account_name"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
 if new.user_id is not null then
  select mn_private.account_display_name(username) into new.name from public.users where id=new.user_id;
 end if;
 return new;
end $$;


ALTER FUNCTION "mn_private"."use_account_name"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."catalog_link_was_disconnected"("p_artist_id" "uuid", "p_platform" "text") RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
 IF p_artist_id IS NULL OR p_platform IS NULL OR p_platform NOT IN ('spotify','deezer') THEN
  RAISE EXCEPTION 'Invalid catalog identity scope' USING ERRCODE='22023';
 END IF;
 RETURN EXISTS(SELECT 1 FROM musicnerd_private.catalog_link_disconnects WHERE artist_id=p_artist_id AND platform=p_platform);
END;
$$;


ALTER FUNCTION "musicnerd_private"."catalog_link_was_disconnected"("p_artist_id" "uuid", "p_platform" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."disconnect_catalog_link"("p_artist_id" "uuid", "p_platform" "text", "p_expected_value" "text", "p_expected_mapping" "jsonb", "p_actor_user_id" "uuid", "p_expected_claim_id" "uuid", "p_authorization" "text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
  current_value text;
  current_claim_id uuid;
  current_claim_user uuid;
  actor_admin boolean;
  actor_whitelisted boolean;
  mapping_row public.artist_id_mappings%ROWTYPE;
  mapping_json jsonb;
  affected integer;
BEGIN
  IF p_artist_id IS NULL OR p_actor_user_id IS NULL
     OR p_platform IS NULL OR p_platform NOT IN ('spotify', 'deezer')
     OR p_authorization IS NULL OR p_authorization NOT IN ('owner', 'contributor')
     OR (p_expected_value IS NOT NULL AND btrim(p_expected_value) = '') THEN
    RAISE EXCEPTION 'Invalid authenticated catalog disconnect' USING ERRCODE = 'P1581';
  END IF;

  -- Same order and keys as API/Web identity writers. A caller cannot omit locks.
  PERFORM pg_advisory_xact_lock(hashtextextended('musicnerd:artist-platform-slot:' || p_artist_id::text || ':' || p_platform, 0));
  IF p_expected_value IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('musicnerd:artist-platform:' || p_platform || ':' || p_expected_value, 0));
  END IF;
  SELECT CASE WHEN p_platform = 'deezer' THEN a.deezer ELSE a.spotify END
    INTO current_value FROM public.artists a WHERE a.id = p_artist_id FOR UPDATE;
  IF NOT FOUND OR current_value IS DISTINCT FROM p_expected_value THEN
    RAISE EXCEPTION 'Catalog identity changed; refresh before disconnecting' USING ERRCODE = 'P1580';
  END IF;

  -- Do not lock claim after artist: revocation locks/deletes claim before artist.
  SELECT c.id, c.user_id INTO current_claim_id, current_claim_user
    FROM public.artist_claims c WHERE c.artist_id = p_artist_id AND c.status = 'approved';
  IF current_claim_id IS DISTINCT FROM p_expected_claim_id THEN
    RAISE EXCEPTION 'Artist ownership changed' USING ERRCODE = 'P1581';
  END IF;
  SELECT u.is_admin, u.is_white_listed INTO actor_admin, actor_whitelisted
    FROM public.users u WHERE u.id = p_actor_user_id;
  IF NOT FOUND OR NOT (
    coalesce(actor_admin, false)
    OR (p_authorization = 'owner' AND current_claim_user = p_actor_user_id)
    OR (p_authorization = 'contributor' AND coalesce(actor_whitelisted, false))
  ) IS TRUE THEN
    RAISE EXCEPTION 'Not authorized for this catalog disconnect' USING ERRCODE = 'P1581';
  END IF;

  SELECT m.* INTO mapping_row FROM public.artist_id_mappings m
    WHERE m.artist_id = p_artist_id AND m.platform = p_platform FOR UPDATE;
  mapping_json := CASE WHEN FOUND THEN to_jsonb(mapping_row) ELSE NULL END;
  IF mapping_json IS DISTINCT FROM p_expected_mapping
     OR (mapping_json IS NOT NULL AND (current_value IS NULL OR mapping_row.platform_id IS DISTINCT FROM current_value)) THEN
    RAISE EXCEPTION 'Catalog mapping changed or differs from displayed identity; review required' USING ERRCODE = 'P1580';
  END IF;
  IF current_value IS NOT NULL THEN

  INSERT INTO musicnerd_private.catalog_link_disconnects
    (artist_id, platform, old_value, mapping_snapshot, actor_user_id, claim_id, authorization_mode)
    VALUES (p_artist_id, p_platform, current_value, mapping_json, p_actor_user_id, current_claim_id, p_authorization);

  IF mapping_json IS NOT NULL THEN
    DELETE FROM public.artist_id_mappings
      WHERE id = mapping_row.id AND artist_id = p_artist_id AND platform = p_platform
        AND platform_id = current_value;
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
      RAISE EXCEPTION 'Catalog mapping changed during disconnect' USING ERRCODE = 'P1580';
    END IF;
  END IF;

  IF p_platform = 'deezer' THEN
    UPDATE public.artists SET deezer = NULL WHERE id = p_artist_id AND deezer = p_expected_value;
  ELSE
    UPDATE public.artists SET spotify = NULL WHERE id = p_artist_id AND spotify = p_expected_value;
  END IF;
  GET DIAGNOSTICS affected = ROW_COUNT;
  IF affected <> 1 THEN
    RAISE EXCEPTION 'Catalog identity changed during disconnect' USING ERRCODE = 'P1580';
  END IF;
  END IF;
  UPDATE public.artist_research_jobs
    SET status = 'done', claimed_at = NULL, updated_at = clock_timestamp(),
      state = state || '{"identityChanged":true,"outcome":"identity_changed"}'::jsonb
    WHERE artist_id = p_artist_id AND kind = 'spotify_match' AND status IN ('pending', 'running');
  RETURN current_value;
END;
$$;


ALTER FUNCTION "musicnerd_private"."disconnect_catalog_link"("p_artist_id" "uuid", "p_platform" "text", "p_expected_value" "text", "p_expected_mapping" "jsonb", "p_actor_user_id" "uuid", "p_expected_claim_id" "uuid", "p_authorization" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."lock_catalog_exclusion_artist"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
 IF TG_OP='DELETE' THEN
  PERFORM id FROM public.artists WHERE id=OLD.artist_id FOR UPDATE;
  RETURN OLD;
 ELSIF TG_OP='UPDATE' THEN
  PERFORM id FROM public.artists WHERE id IN (OLD.artist_id,NEW.artist_id) ORDER BY id FOR UPDATE;
 ELSE
  PERFORM id FROM public.artists WHERE id=NEW.artist_id FOR UPDATE;
 END IF;
 RETURN NEW;
END $$;


ALTER FUNCTION "musicnerd_private"."lock_catalog_exclusion_artist"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."queue_catalog_counterpart"("p_artist_id" "uuid") RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $_$
DECLARE a public.artists%ROWTYPE; anchor jsonb; target text;
BEGIN
 SELECT * INTO a FROM public.artists WHERE id=p_artist_id FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 anchor := jsonb_build_object('name',a.name,'spotify',a.spotify,'deezer',a.deezer);
 UPDATE public.artist_research_jobs SET status='done',claimed_at=NULL,updated_at=clock_timestamp(),state=state || '{"outcome":"identity_changed"}'::jsonb
 WHERE artist_id=a.id AND kind='catalog_match' AND status IN ('pending','running') AND state->'anchor' IS DISTINCT FROM anchor;
 IF nullif(a.spotify,'') IS NOT NULL AND nullif(a.deezer,'') IS NOT NULL THEN RETURN false; END IF;
 IF nullif(btrim(a.name),'') IS NULL OR length(a.name)>500 OR (a.spotify IS NOT NULL AND a.spotify !~ '^[A-Za-z0-9]{22}$') OR (a.deezer IS NOT NULL AND a.deezer !~ '^[1-9][0-9]*$') THEN RETURN false; END IF;
 target := CASE WHEN a.spotify IS NULL THEN 'spotify' ELSE 'deezer' END;
 IF EXISTS(SELECT 1 FROM musicnerd_private.catalog_link_disconnects WHERE artist_id=a.id AND (platform=target OR (a.spotify IS NULL AND a.deezer IS NULL AND platform IN ('spotify','deezer')))) THEN
  UPDATE public.artist_research_jobs SET status='done',claimed_at=NULL,updated_at=clock_timestamp(),state=state || '{"outcome":"user_disconnected"}'::jsonb WHERE artist_id=a.id AND kind='catalog_match' AND status IN ('pending','running');
  RETURN false;
 END IF;
 IF EXISTS(SELECT 1 FROM public.artist_research_jobs WHERE artist_id=a.id AND kind='catalog_match' AND state->'anchor'=anchor AND state->>'outcome' IS DISTINCT FROM 'identity_changed') THEN RETURN false; END IF;
 INSERT INTO public.artist_research_jobs(artist_id,kind,status,state)
 VALUES(a.id,'catalog_match','pending',jsonb_build_object('version',1,'anchor',anchor,'expiresAtMs',floor(extract(epoch FROM (clock_timestamp()+interval '7 days'))*1000)))
 ON CONFLICT (artist_id,kind) WHERE status IN ('pending','running') DO NOTHING;
 RETURN FOUND;
END $_$;


ALTER FUNCTION "musicnerd_private"."queue_catalog_counterpart"("p_artist_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."queue_catalog_counterpart_after_write"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
BEGIN
 PERFORM musicnerd_private.queue_catalog_counterpart(NEW.id);
 RETURN NEW;
END $$;


ALTER FUNCTION "musicnerd_private"."queue_catalog_counterpart_after_write"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "musicnerd_private"."validate_catalog_identity_write"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'pg_catalog'
    AS $_$
BEGIN
 IF TG_OP='INSERT' OR NEW.spotify IS DISTINCT FROM OLD.spotify THEN
  IF NEW.spotify IS NOT NULL AND NEW.spotify !~ '^[A-Za-z0-9]{22}$' THEN RAISE EXCEPTION 'Invalid Spotify artist ID' USING ERRCODE='23514'; END IF;
 END IF;
 IF TG_OP='INSERT' OR NEW.deezer IS DISTINCT FROM OLD.deezer THEN
  IF NEW.deezer IS NOT NULL AND NEW.deezer !~ '^[1-9][0-9]*$' THEN RAISE EXCEPTION 'Invalid Deezer artist ID' USING ERRCODE='23514'; END IF;
 END IF;
 RETURN NEW;
END $_$;


ALTER FUNCTION "musicnerd_private"."validate_catalog_identity_write"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_research_evidence_units"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
  DELETE FROM public.source_units WHERE source_kind = 'evidence' AND source_id = OLD.id;
  RETURN OLD;
END $$;


ALTER FUNCTION "public"."delete_research_evidence_units"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_social_post_units"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
  DELETE FROM public.source_units WHERE source_kind = 'social' AND source_id = OLD.id;
  RETURN OLD;
END $$;


ALTER FUNCTION "public"."delete_social_post_units"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_vault_source_units"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
  DELETE FROM public.source_units WHERE source_kind = 'vault' AND source_id = OLD.id;
  RETURN OLD;
END $$;


ALTER FUNCTION "public"."delete_vault_source_units"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."artist_social_posts" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "platform_post_id" "text" NOT NULL,
    "owner_username" "text" NOT NULL,
    "is_own_post" boolean NOT NULL,
    "caption" "text",
    "url" "text" NOT NULL,
    "posted_at" timestamp with time zone,
    "like_count" integer,
    "comment_count" integer,
    "play_count" integer,
    "hashtags" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "mentions" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "coauthors" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "music_title" "text",
    "music_artist" "text",
    "raw" "jsonb",
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_social_posts" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."knowledge_social_post_snapshot"("r" "public"."artist_social_posts") RETURNS "jsonb"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  SELECT jsonb_build_object(
    'version', 1, 'kind', 'social', 'id', r.id, 'artistId', r.artist_id,
    'platform', r.platform, 'ownerUsername', r.owner_username, 'isOwnPost', r.is_own_post,
    'caption', r.caption, 'url', r.url,
    'postedAt', to_char(r.posted_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'isRepost', r.raw->'isRepost', 'isRetweet', r.raw->'isRetweet',
    'transcript', jsonb_build_object(
      'version', r.raw->'_musicnerdTranscript'->'version',
      'actor', r.raw->'_musicnerdTranscript'->'actor',
      'text', r.raw->'_musicnerdTranscript'->'text',
      'fetchedAt', r.raw->'_musicnerdTranscript'->'fetchedAt'
    )
  );
$$;


ALTER FUNCTION "public"."knowledge_social_post_snapshot"("r" "public"."artist_social_posts") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."knowledge_source_fingerprint"("snapshot" "jsonb") RETURNS "text"
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  SELECT encode(sha256(convert_to(
    ((snapshot - ARRAY['createdAt','updatedAt']) #- '{transcript,fetchedAt}')::text,
    'UTF8'
  )), 'hex');
$$;


ALTER FUNCTION "public"."knowledge_source_fingerprint"("snapshot" "jsonb") OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_vault_sources" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "url" "text" NOT NULL,
    "title" "text",
    "snippet" "text",
    "type" "text",
    "status" "public"."source_status" DEFAULT 'pending'::"public"."source_status" NOT NULL,
    "file_name" "text",
    "file_size" integer,
    "file_path" "text",
    "content_type" "text",
    "extracted_text" "text",
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "og_image" "text",
    "published_at" "date",
    "podcast_episode_key" "text",
    "podcast_show_title" "text",
    "podcast_episode_title" "text",
    "origin" "text" DEFAULT 'unknown'::"text" NOT NULL,
    "activity_id" "uuid",
    "publication" "text" DEFAULT 'inherit'::"text" NOT NULL,
    CONSTRAINT "artist_vault_sources_publication_check" CHECK (("publication" = ANY (ARRAY['inherit'::"text", 'public'::"text", 'private'::"text"])))
);


ALTER TABLE "public"."artist_vault_sources" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."knowledge_vault_source_snapshot"("r" "public"."artist_vault_sources") RETURNS "jsonb"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  SELECT jsonb_build_object(
    'version', 1, 'kind', 'vault', 'id', r.id, 'artistId', r.artist_id,
    'status', r.status, 'origin', r.origin, 'type', r.type, 'filePath', r.file_path,
    'url', r.url, 'title', r.title, 'snippet', r.snippet,
    'extractedText', r.extracted_text, 'publishedAt', r.published_at,
    'createdAt', to_char(r.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'updatedAt', to_char(r.updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  );
$$;


ALTER FUNCTION "public"."knowledge_vault_source_snapshot"("r" "public"."artist_vault_sources") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mn_is_moderator"() RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$select mn_private.is_moderator()$$;


ALTER FUNCTION "public"."mn_is_moderator"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mn_publish_protocol"("publishing_key" "text", "protocol" "jsonb") RETURNS "jsonb"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$select mn_private.publish_protocol(publishing_key,protocol)$$;


ALTER FUNCTION "public"."mn_publish_protocol"("publishing_key" "text", "protocol" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."notify_wrap_guilds_changed"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
  BEGIN
      PERFORM pg_notify('wrap_guilds_changed', row_to_json(NEW)::text);
      RETURN NEW;
  END;
  $$;


ALTER FUNCTION "public"."notify_wrap_guilds_changed"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."retain_social_post_version"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
DECLARE previous_snapshot jsonb;
DECLARE previous_fingerprint text;
BEGIN
  IF OLD.is_own_post AND OLD.raw->'isRepost' IS DISTINCT FROM 'true'::jsonb
      AND OLD.raw->'isRetweet' IS DISTINCT FROM 'true'::jsonb THEN
    previous_snapshot := public.knowledge_social_post_snapshot(OLD);
    previous_fingerprint := public.knowledge_source_fingerprint(previous_snapshot);
    IF previous_fingerprint IS DISTINCT FROM public.knowledge_source_fingerprint(public.knowledge_social_post_snapshot(NEW)) THEN
      INSERT INTO public.artist_social_post_versions (source_id, artist_id, fingerprint, snapshot)
      VALUES (OLD.id, OLD.artist_id, previous_fingerprint, previous_snapshot)
      ON CONFLICT (source_id, fingerprint) DO NOTHING;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."retain_social_post_version"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."retain_vault_source_version"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
DECLARE previous_snapshot jsonb;
DECLARE previous_fingerprint text;
BEGIN
  IF OLD.status = 'approved' THEN
    previous_snapshot := public.knowledge_vault_source_snapshot(OLD);
    previous_fingerprint := public.knowledge_source_fingerprint(previous_snapshot);
    IF previous_fingerprint IS DISTINCT FROM public.knowledge_source_fingerprint(public.knowledge_vault_source_snapshot(NEW)) THEN
      INSERT INTO public.artist_vault_source_versions (source_id, artist_id, fingerprint, snapshot)
      VALUES (OLD.id, OLD.artist_id, previous_fingerprint, previous_snapshot)
      ON CONFLICT (source_id, fingerprint) DO NOTHING;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."retain_vault_source_version"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."transfer_account_activity"("source_user" "uuid", "target_user" "uuid", "expected_privy_id" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    source_privy text;
    target_privy text;
    moved_count integer;
BEGIN
    IF source_user IS NULL OR target_user IS NULL OR source_user = target_user
       OR nullif(btrim(expected_privy_id), '') IS NULL THEN
        RAISE EXCEPTION 'Invalid account attribution transfer';
    END IF;

    -- Match mergeAccounts' lock order; FK inserts must wait for consolidation.
    PERFORM id FROM public.users WHERE id IN (source_user, target_user) ORDER BY id FOR UPDATE;
    SELECT privy_user_id INTO source_privy FROM public.users WHERE id = source_user;
    IF NOT FOUND OR source_privy IS NOT NULL THEN
        RAISE EXCEPTION 'Source account identity has not been released';
    END IF;
    SELECT privy_user_id INTO target_privy FROM public.users WHERE id = target_user;
    IF NOT FOUND OR target_privy IS DISTINCT FROM expected_privy_id THEN
        RAISE EXCEPTION 'Surviving account identity does not match';
    END IF;

    UPDATE public.artist_activity_events SET actor_user_id = target_user
    WHERE actor_user_id = source_user;
    GET DIAGNOSTICS moved_count = ROW_COUNT;

    INSERT INTO public.account_merge_events (source_user_id, target_user_id, activity_count)
    VALUES (source_user, target_user, moved_count);
END;
$$;


ALTER FUNCTION "public"."transfer_account_activity"("source_user" "uuid", "target_user" "uuid", "expected_privy_id" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_updated_at_column"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
  BEGIN
      NEW.updated_at = now() AT TIME ZONE 'utc';
      RETURN NEW;
  END;
  $$;


ALTER FUNCTION "public"."update_updated_at_column"() OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."artist_bio_provenance" (
    "artist_id" "uuid" NOT NULL,
    "provenance" "jsonb" NOT NULL,
    CONSTRAINT "artist_bio_provenance_object" CHECK (("jsonb_typeof"("provenance") = 'object'::"text"))
);


ALTER TABLE "mn_private"."artist_bio_provenance" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."artist_bio_version_provenance" (
    "version_id" "uuid" NOT NULL,
    "provenance" "jsonb" NOT NULL,
    CONSTRAINT "artist_bio_version_provenance_object" CHECK (("jsonb_typeof"("provenance") = 'object'::"text"))
);


ALTER TABLE "mn_private"."artist_bio_version_provenance" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."legacy_bio_publications" (
    "artist_id" "uuid" NOT NULL,
    "claim_id" "uuid" NOT NULL,
    "bio_hash" "text" NOT NULL,
    CONSTRAINT "legacy_bio_publications_hash" CHECK (("bio_hash" ~ '^[a-f0-9]{64}$'::"text"))
);


ALTER TABLE "mn_private"."legacy_bio_publications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."moderators" (
    "user_id" "uuid" NOT NULL
);


ALTER TABLE "mn_private"."moderators" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."public_url_receipts" (
    "url_hash" "bytea" NOT NULL,
    "url" "text" NOT NULL COLLATE "pg_catalog"."C",
    "policy_version" integer NOT NULL,
    CONSTRAINT "public_url_receipts_hash_length" CHECK (("octet_length"("url_hash") = 32)),
    CONSTRAINT "public_url_receipts_policy_positive" CHECK (("policy_version" > 0))
);


ALTER TABLE "mn_private"."public_url_receipts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "mn_private"."publishing_keys" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "creator" "text" NOT NULL,
    "label" "text" NOT NULL,
    "key_hash" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "expires_at" timestamp with time zone DEFAULT ("now"() + '90 days'::interval) NOT NULL,
    "revoked_at" timestamp with time zone,
    "last_used_at" timestamp with time zone,
    CONSTRAINT "publishing_keys_key_hash_check" CHECK (("length"("key_hash") = 64)),
    CONSTRAINT "publishing_keys_label_check" CHECK ((("length"("label") >= 1) AND ("length"("label") <= 100)))
);


ALTER TABLE "mn_private"."publishing_keys" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "musicnerd_private"."catalog_link_disconnects" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "old_value" "text" NOT NULL,
    "mapping_snapshot" "jsonb",
    "actor_user_id" "uuid" NOT NULL,
    "claim_id" "uuid",
    "authorization_mode" "text" NOT NULL,
    "disconnected_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    CONSTRAINT "catalog_disconnect_mapping_snapshot" CHECK ((("mapping_snapshot" IS NULL) OR (("jsonb_typeof"("mapping_snapshot") = 'object'::"text") AND (("mapping_snapshot" ->> 'artist_id'::"text") = ("artist_id")::"text") AND (("mapping_snapshot" ->> 'platform'::"text") = "platform") AND (("mapping_snapshot" ->> 'platform_id'::"text") = "old_value") AND (("mapping_snapshot" ->> 'id'::"text") IS NOT NULL)))),
    CONSTRAINT "catalog_link_disconnects_authorization_mode_check" CHECK (("authorization_mode" = ANY (ARRAY['owner'::"text", 'contributor'::"text"]))),
    CONSTRAINT "catalog_link_disconnects_old_value_check" CHECK (("length"("btrim"("old_value")) > 0)),
    CONSTRAINT "catalog_link_disconnects_platform_check" CHECK (("platform" = ANY (ARRAY['spotify'::"text", 'deezer'::"text"])))
);


ALTER TABLE "musicnerd_private"."catalog_link_disconnects" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."account_merge_events" (
    "source_user_id" "uuid" NOT NULL,
    "target_user_id" "uuid" NOT NULL,
    "activity_count" integer NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "account_merge_distinct_users" CHECK (("source_user_id" <> "target_user_id")),
    CONSTRAINT "account_merge_nonnegative_count" CHECK (("activity_count" >= 0))
);


ALTER TABLE "public"."account_merge_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."aiprompts" (
    "prompt_id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp without time zone,
    "prompt_before_name" "text",
    "is_active" boolean DEFAULT false NOT NULL,
    "prompt_after_name" "text"
);


ALTER TABLE "public"."aiprompts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."api_requests" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "method" "text" NOT NULL,
    "path" "text" NOT NULL,
    "user_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."api_requests" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_activity_events" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "actor_user_id" "uuid",
    "actor_kind" "text" NOT NULL,
    "action" "text" NOT NULL,
    "trigger" "text" NOT NULL,
    "source_id" "uuid",
    "parent_activity_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_activity_actor_kind" CHECK (("actor_kind" = ANY (ARRAY['user'::"text", 'system'::"text", 'unknown'::"text"])))
);


ALTER TABLE "public"."artist_activity_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_bio_corrections" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "reason" "text" NOT NULL,
    "details" "text" NOT NULL,
    "source_url" "text",
    "bio_snapshot" "text" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "reviewed_at" timestamp with time zone,
    "reviewed_by" "uuid",
    CONSTRAINT "artist_bio_corrections_bounds" CHECK ((("length"("details") <= 2000) AND (("length"("bio_snapshot") >= 1) AND ("length"("bio_snapshot") <= 12000)) AND (("source_url" IS NULL) OR ("length"("source_url") <= 2048)))),
    CONSTRAINT "artist_bio_corrections_reason" CHECK (("reason" = ANY (ARRAY['wrong_artist'::"text", 'incorrect'::"text", 'outdated'::"text", 'other'::"text"]))),
    CONSTRAINT "artist_bio_corrections_review" CHECK (((("status" = 'pending'::"text") AND ("reviewed_at" IS NULL) AND ("reviewed_by" IS NULL)) OR (("status" <> 'pending'::"text") AND ("reviewed_at" IS NOT NULL) AND ("reviewed_by" IS NOT NULL)))),
    CONSTRAINT "artist_bio_corrections_status" CHECK (("status" = ANY (ARRAY['pending'::"text", 'resolved'::"text", 'dismissed'::"text"])))
);


ALTER TABLE "public"."artist_bio_corrections" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_bio_versions" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "bio_text" "text" NOT NULL,
    "is_pinned" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_bio_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_claims" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "status" "public"."claim_status" DEFAULT 'pending'::"public"."claim_status" NOT NULL,
    "reference_code" "text",
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_claims" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_directory_preparations" (
    "artist_id" "uuid" NOT NULL,
    "activity_id" "uuid" NOT NULL,
    "job_id" "uuid" NOT NULL,
    "status" "text" NOT NULL,
    "document" "text",
    "about" "text",
    "starting_bio" "text",
    "manifest" "jsonb" NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "public_about" "jsonb",
    CONSTRAINT "artist_directory_preparations_ready" CHECK ((("status" <> 'ready'::"text") OR (("document" IS NOT NULL) AND ("about" IS NOT NULL)))),
    CONSTRAINT "artist_directory_preparations_status" CHECK (("status" = ANY (ARRAY['ready'::"text", 'insufficient'::"text"])))
);


ALTER TABLE "public"."artist_directory_preparations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_doc_corrections" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "claim" "text" NOT NULL,
    "correction" "text",
    "kind" "text" DEFAULT 'wrong'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_doc_corrections" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_docs" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "content" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "sources" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "lore_summary" "jsonb"
);


ALTER TABLE "public"."artist_docs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_id_mappings" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "platform_id" "text" NOT NULL,
    "confidence" "public"."confidence_level" NOT NULL,
    "source" "text" NOT NULL,
    "reasoning" "text",
    "api_key_hash" "text",
    "resolved_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."artist_id_mappings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_interview_answer_versions" (
    "answer_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "revision" "text" NOT NULL,
    "snapshot" "jsonb" NOT NULL,
    "note" "text",
    "actor_user_id" "uuid",
    "captured_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_interview_answer_versions_identity" CHECK (COALESCE(((("snapshot" ->> 'id'::"text") = ("answer_id")::"text") AND (("snapshot" ->> 'artistId'::"text") = ("artist_id")::"text") AND ("jsonb_typeof"(("snapshot" -> 'answer'::"text")) = 'string'::"text")), false)),
    CONSTRAINT "artist_interview_answer_versions_note" CHECK ((("note" IS NULL) OR ("char_length"("note") <= 400))),
    CONSTRAINT "artist_interview_answer_versions_revision" CHECK (("revision" ~ '^[a-f0-9]{64}$'::"text"))
);


ALTER TABLE "public"."artist_interview_answer_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_interview_answers" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "question_key" "text" NOT NULL,
    "question" "text" NOT NULL,
    "answer" "text",
    "source" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "sitting" integer,
    "offered_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_interview_answers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_interview_boundaries" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "request_id" "uuid" NOT NULL,
    "wording" "text" NOT NULL,
    "scope" "text" NOT NULL,
    "sitting" integer NOT NULL,
    "origin_answer_id" "uuid",
    "origin_question_key" "text" NOT NULL,
    "origin_question" "text" NOT NULL,
    "created_by" "uuid",
    "activity_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "retracted_at" timestamp with time zone,
    "retracted_by" "uuid",
    "retraction_activity_id" "uuid",
    CONSTRAINT "artist_interview_boundaries_scope" CHECK ((("scope" = ANY (ARRAY['sitting'::"text", 'until_retracted'::"text"])) AND ("sitting" > 0))),
    CONSTRAINT "artist_interview_boundaries_wording" CHECK ((("char_length"("btrim"("wording")) > 0) AND ("char_length"("wording") <= 4000) AND (("char_length"("origin_question_key") >= 1) AND ("char_length"("origin_question_key") <= 500)) AND (("char_length"("origin_question") >= 1) AND ("char_length"("origin_question") <= 8000))))
);


ALTER TABLE "public"."artist_interview_boundaries" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_interview_question_evidence" (
    "answer_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "session_id" "uuid" NOT NULL,
    "ordinal" integer NOT NULL,
    "memory_snapshot_id" "text" NOT NULL,
    "evidence_references" "jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_interview_evidence_valid" CHECK (((("ordinal" >= 1) AND ("ordinal" <= 3)) AND ("memory_snapshot_id" ~ '^[a-f0-9]{64}$'::"text") AND ("jsonb_typeof"("evidence_references") = 'array'::"text") AND (("jsonb_array_length"("evidence_references") >= 1) AND ("jsonb_array_length"("evidence_references") <= 3)) AND ("char_length"(("evidence_references")::"text") <= 16000)))
);


ALTER TABLE "public"."artist_interview_question_evidence" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_interview_sessions" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "request_id" "uuid" NOT NULL,
    "sitting" integer NOT NULL,
    "state" "text" DEFAULT 'active'::"text" NOT NULL,
    "created_by" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "closed_at" timestamp with time zone,
    CONSTRAINT "artist_interview_sessions_state" CHECK ((("sitting" > 0) AND ((("state" = 'active'::"text") AND ("closed_at" IS NULL)) OR (("state" = 'finished'::"text") AND ("closed_at" IS NOT NULL)))))
);


ALTER TABLE "public"."artist_interview_sessions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_latest_provider_snapshots" (
    "artist_id" "uuid" NOT NULL,
    "provider" "text" NOT NULL,
    "account_id" "text" NOT NULL,
    "items" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "checked_at" timestamp with time zone,
    "last_attempt_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "status" "text" NOT NULL,
    CONSTRAINT "artist_latest_provider_snapshots_account" CHECK ((("length"("account_id") >= 1) AND ("length"("account_id") <= 2048))),
    CONSTRAINT "artist_latest_provider_snapshots_items" CHECK ((("jsonb_typeof"("items") = 'array'::"text") AND ("jsonb_array_length"("items") <= 50) AND ("octet_length"(("items")::"text") <= 400000))),
    CONSTRAINT "artist_latest_provider_snapshots_provider" CHECK (("provider" = ANY (ARRAY['spotify'::"text", 'deezer'::"text", 'inprocess'::"text"]))),
    CONSTRAINT "artist_latest_provider_snapshots_status" CHECK (("status" = ANY (ARRAY['checked'::"text", 'failed'::"text"])))
);


ALTER TABLE "public"."artist_latest_provider_snapshots" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_mapping_exclusions" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "reason" "public"."exclusion_reason" NOT NULL,
    "details" "text",
    "api_key_hash" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."artist_mapping_exclusions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_onboarding_interview_plans" (
    "artist_id" "uuid" NOT NULL,
    "claim_id" "uuid",
    "questions" "jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_onboarding_interview_plans_questions" CHECK ((("jsonb_typeof"("questions") = 'array'::"text") AND (("jsonb_array_length"("questions") >= 1) AND ("jsonb_array_length"("questions") <= 3))))
);


ALTER TABLE "public"."artist_onboarding_interview_plans" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_onboarding_steps" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "step" "text" NOT NULL,
    "confirmed_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_onboarding_steps" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_question_answers" (
    "job_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "question_hash" "text" NOT NULL,
    "status" "text" NOT NULL,
    "claim_token" "uuid" NOT NULL,
    "claim_until" timestamp with time zone NOT NULL,
    "attempts" integer DEFAULT 0 NOT NULL,
    "result" "jsonb",
    "failure_stage" "text",
    "expires_at" timestamp with time zone NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "failure_diagnostics" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    CONSTRAINT "artist_question_answers_attempts" CHECK ((("attempts" >= 0) AND ("attempts" <= 3))),
    CONSTRAINT "artist_question_answers_diagnostics" CHECK (
CASE
    WHEN ("jsonb_typeof"("failure_diagnostics") = 'array'::"text") THEN (("jsonb_array_length"("failure_diagnostics") <= 3) AND ("octet_length"(("failure_diagnostics")::"text") <= 2048))
    ELSE false
END),
    CONSTRAINT "artist_question_answers_hash" CHECK (("question_hash" ~ '^[a-f0-9]{64}$'::"text")),
    CONSTRAINT "artist_question_answers_result" CHECK (((("status" = 'verified'::"text") AND ("jsonb_typeof"("result") = 'object'::"text")) OR (("status" <> 'verified'::"text") AND ("result" IS NULL)))),
    CONSTRAINT "artist_question_answers_status" CHECK (("status" = ANY (ARRAY['waiting'::"text", 'drafting'::"text", 'verified'::"text", 'failed'::"text"])))
);


ALTER TABLE "public"."artist_question_answers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_question_requests" (
    "artist_id" "uuid" NOT NULL,
    "request_hash" "text" NOT NULL,
    "token" "uuid" NOT NULL,
    "lease_until" timestamp with time zone NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "job_id" "uuid",
    "question_hash" "text",
    "reusable" boolean DEFAULT false NOT NULL,
    "answer_intent" "text",
    "routing" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    CONSTRAINT "artist_question_requests_binding" CHECK (((("job_id" IS NULL) AND ("question_hash" IS NULL) AND (NOT "reusable")) OR (("job_id" IS NOT NULL) AND ("question_hash" IS NOT NULL) AND ("question_hash" ~ '^[a-f0-9]{64}$'::"text")))),
    CONSTRAINT "artist_question_requests_hash" CHECK (("request_hash" ~ '^[a-f0-9]{64}$'::"text")),
    CONSTRAINT "artist_question_requests_intent" CHECK ((("answer_intent" IS NULL) OR (("length"("answer_intent") >= 1) AND ("length"("answer_intent") <= 500)))),
    CONSTRAINT "artist_question_requests_routing" CHECK ((("jsonb_typeof"("routing") = 'object'::"text") AND ("octet_length"(("routing")::"text") <= 16000)))
);


ALTER TABLE "public"."artist_question_requests" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_research_candidates" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "url" "text" NOT NULL,
    "destination" "text" NOT NULL,
    "platform" "text",
    "platform_id" "text",
    "reason" "text" NOT NULL,
    "identity" "text" DEFAULT 'unresolved'::"text" NOT NULL,
    "curation" "text" DEFAULT 'pending'::"text" NOT NULL,
    "source_id" "uuid",
    "reviewed_by" "uuid",
    "review_activity_id" "uuid",
    "reviewed_revision" "text",
    "current_revision" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_research_candidates_curation" CHECK (("curation" = ANY (ARRAY['pending'::"text", 'approved'::"text", 'declined'::"text", 'wrong_artist'::"text", 'incorrect'::"text"]))),
    CONSTRAINT "artist_research_candidates_destination" CHECK ((("destination" = 'lore'::"text") OR (("destination" = 'link'::"text") AND ("platform" IS NOT NULL) AND ("platform_id" IS NOT NULL)))),
    CONSTRAINT "artist_research_candidates_identity" CHECK (("identity" = ANY (ARRAY['confirmed'::"text", 'unresolved'::"text", 'wrong_artist'::"text"]))),
    CONSTRAINT "artist_research_candidates_reason" CHECK (("reason" = ANY (ARRAY['reporting'::"text", 'release_date'::"text", 'credits'::"text", 'social_caption'::"text", 'spoken_content'::"text"]))),
    CONSTRAINT "artist_research_candidates_url" CHECK (((("char_length"("url") >= 1) AND ("char_length"("url") <= 2048)) AND ("url" ~ '^https?://'::"text")))
);


ALTER TABLE "public"."artist_research_candidates" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_research_evidence" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "candidate_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "revision" "text" NOT NULL,
    "title" "text",
    "original_text" "text" NOT NULL,
    "provenance" "jsonb" NOT NULL,
    "retrieved_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_research_evidence_provenance" CHECK ((("jsonb_typeof"("provenance") = 'object'::"text") AND ("octet_length"(("provenance")::"text") <= 16384) AND COALESCE((("provenance" ->> 'kind'::"text") = ANY (ARRAY['original_text'::"text", 'caption'::"text", 'provider_transcript'::"text"])), false))),
    CONSTRAINT "artist_research_evidence_revision" CHECK (("revision" ~ '^[a-f0-9]{64}$'::"text")),
    CONSTRAINT "artist_research_evidence_text" CHECK ((("char_length"("btrim"("original_text")) > 0) AND ("char_length"("original_text") <= 50000) AND ("char_length"(COALESCE("title", ''::"text")) <= 500)))
);


ALTER TABLE "public"."artist_research_evidence" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_research_jobs" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "kind" "text" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "cursor" integer DEFAULT 0 NOT NULL,
    "total" integer,
    "claimed_at" timestamp with time zone,
    "attempts" integer DEFAULT 0 NOT NULL,
    "last_error" "text",
    "state" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "activity_id" "uuid",
    CONSTRAINT "artist_research_jobs_kind_check" CHECK (("kind" = ANY (ARRAY['social_ingest'::"text", 'caption_extract'::"text", 'lore_refresh'::"text", 'source_search'::"text", 'latest_refresh'::"text", 'source_extract'::"text", 'question_research'::"text", 'spotify_match'::"text", 'interview_prepare'::"text", 'catalog_match'::"text", 'unit_sync'::"text", 'stories_generate'::"text"]))),
    CONSTRAINT "artist_research_jobs_status_check" CHECK ((("status" = ANY (ARRAY['pending'::"text", 'running'::"text", 'done'::"text", 'failed'::"text"])) OR (("status" = 'queued'::"text") AND ("kind" = 'source_extract'::"text") AND (COALESCE(("state" ->> 'version'::"text"), ''::"text") = '2'::"text") AND (COALESCE(("state" ->> 'autoSourceId'::"text"), ''::"text") <> ''::"text"))))
);


ALTER TABLE "public"."artist_research_jobs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_self_edits" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "site_name" "text" NOT NULL,
    "old_value" "text",
    "new_value" "text" NOT NULL,
    "submitted_url" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    CONSTRAINT "artist_self_edits_changed" CHECK (("old_value" IS DISTINCT FROM "new_value")),
    CONSTRAINT "artist_self_edits_nonempty" CHECK (("length"("new_value") > 0))
);


ALTER TABLE "public"."artist_self_edits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_social_credits" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" DEFAULT 'instagram'::"text" NOT NULL,
    "kind" "text" NOT NULL,
    "subject" "text",
    "is_handle" boolean DEFAULT false NOT NULL,
    "is_self" boolean DEFAULT false NOT NULL,
    "label" "text" NOT NULL,
    "quote" "text" NOT NULL,
    "source_url" "text" NOT NULL,
    "posted_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    CONSTRAINT "artist_social_credits_kind_check" CHECK (("kind" = ANY (ARRAY['credit'::"text", 'statement'::"text"])))
);


ALTER TABLE "public"."artist_social_credits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_social_post_versions" (
    "source_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "fingerprint" "text" NOT NULL,
    "snapshot" "jsonb" NOT NULL,
    "captured_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_social_post_versions_fingerprint" CHECK (("fingerprint" ~ '^[a-f0-9]{64}$'::"text")),
    CONSTRAINT "artist_social_post_versions_identity" CHECK (COALESCE(((("snapshot" ->> 'id'::"text") = ("source_id")::"text") AND (("snapshot" ->> 'artistId'::"text") = ("artist_id")::"text") AND (("snapshot" ->> 'kind'::"text") = 'social'::"text") AND (("snapshot" ->> 'version'::"text") = '1'::"text")), false))
);


ALTER TABLE "public"."artist_social_post_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_social_profiles" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "handle" "text" NOT NULL,
    "followers_count" integer,
    "bio" "text",
    "avatar_url" "text",
    "scraped_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL
);


ALTER TABLE "public"."artist_social_profiles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_social_refreshes" (
    "artist_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "account_handle" "text" NOT NULL,
    "scope" "text" DEFAULT 'profile'::"text" NOT NULL,
    "covered_through" timestamp with time zone,
    "checked_at" timestamp with time zone NOT NULL,
    "scan_started_at" timestamp with time zone NOT NULL,
    "status" "text" NOT NULL,
    "item_count" integer NOT NULL,
    "run_id" "text" NOT NULL,
    "scan_reference" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    CONSTRAINT "artist_social_refreshes_complete" CHECK ((("status" <> 'complete'::"text") OR ("covered_through" IS NOT NULL))),
    CONSTRAINT "artist_social_refreshes_count" CHECK (("item_count" >= 0)),
    CONSTRAINT "artist_social_refreshes_dates" CHECK ((("checked_at" >= "scan_started_at") AND (("covered_through" IS NULL) OR ("covered_through" <= "scan_started_at")))),
    CONSTRAINT "artist_social_refreshes_handle" CHECK (("account_handle" ~ '^[a-z0-9_.]{1,64}$'::"text")),
    CONSTRAINT "artist_social_refreshes_platform" CHECK (("platform" = ANY (ARRAY['instagram'::"text", 'tiktok'::"text", 'x'::"text"]))),
    CONSTRAINT "artist_social_refreshes_reference" CHECK (("jsonb_typeof"("scan_reference") = 'object'::"text")),
    CONSTRAINT "artist_social_refreshes_run" CHECK (("length"("btrim"("run_id")) > 0)),
    CONSTRAINT "artist_social_refreshes_scope" CHECK ((("scope" = ANY (ARRAY['latest'::"text", 'profile'::"text"])) AND (("scope" <> 'latest'::"text") OR ("platform" = 'instagram'::"text")))),
    CONSTRAINT "artist_social_refreshes_status" CHECK (("status" = ANY (ARRAY['complete'::"text", 'limited'::"text"])))
);


ALTER TABLE "public"."artist_social_refreshes" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_source_assessments" (
    "source_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "activity_id" "uuid" NOT NULL,
    "snapshot" "jsonb" NOT NULL,
    "assessed_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."artist_source_assessments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artist_vault_source_versions" (
    "source_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "fingerprint" "text" NOT NULL,
    "snapshot" "jsonb" NOT NULL,
    "captured_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "artist_vault_source_versions_fingerprint" CHECK (("fingerprint" ~ '^[a-f0-9]{64}$'::"text")),
    CONSTRAINT "artist_vault_source_versions_identity" CHECK (COALESCE(((("snapshot" ->> 'id'::"text") = ("source_id")::"text") AND (("snapshot" ->> 'artistId'::"text") = ("artist_id")::"text") AND (("snapshot" ->> 'kind'::"text") = 'vault'::"text") AND (("snapshot" ->> 'version'::"text") = '1'::"text")), false))
);


ALTER TABLE "public"."artist_vault_source_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."artists" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "legacy_id" "text",
    "bandcamp" "text",
    "facebook" "text",
    "x" "text",
    "soundcloud" "text",
    "notes" "text",
    "patreon" "text",
    "name" "text",
    "instagram" "text",
    "youtube" "text",
    "youtubechannel" "text",
    "lcname" "text",
    "soundcloudID" integer,
    "spotify" "text",
    "twitch" "text",
    "imdb" "text",
    "musicbrainz" "text",
    "wikidata" "text",
    "mixcloud" "text",
    "facebookID" "text",
    "discogs" "text",
    "tiktok" "text",
    "tiktokID" "text",
    "jaxsta" "text",
    "famousbirthdays" "text",
    "songexploder" "text",
    "colorsxstudios" "text",
    "bandsintown" "text",
    "linktree" "text",
    "onlyfans" "text",
    "wikipedia" "text",
    "audius" "text",
    "zora" "text",
    "catalog" "text",
    "opensea" "text",
    "foundation" "text",
    "lastfm" "text",
    "linkedin" "text",
    "soundxyz" "text",
    "mirror" "text",
    "glassnode" "text",
    "collectsNFTs" boolean,
    "spotifyusername" "text",
    "bandcampfan" "text",
    "tellie" "text",
    "wallets" "text"[],
    "ens" "text",
    "lens" "text",
    "added_by" "uuid",
    "cameo" "text",
    "farcaster" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "supercollector" "text",
    "bio" "text",
    "webmapdata" "jsonb",
    "node_pfp" "jsonb",
    "custom_image" "text",
    "deezer" "text",
    "subvert" "text",
    "bluesky" "text",
    "inprocess" "text",
    "link_order" "jsonb",
    "header_image_position" "jsonb",
    "kickstarter" "text"
);
ALTER TABLE ONLY "public"."artists" ALTER COLUMN "lcname" SET STATISTICS 1000;


ALTER TABLE "public"."artists" OWNER TO "postgres";


COMMENT ON COLUMN "public"."artists"."bio" IS 'AI-generated artist bio';



COMMENT ON COLUMN "public"."artists"."webmapdata" IS 'data for use by the webmap site';



CREATE TABLE IF NOT EXISTS "public"."bot_prompts" (
    "slow" "jsonb" NOT NULL,
    "moderate" "jsonb",
    "busy" "jsonb",
    "prompts" "text" NOT NULL,
    "fun_fact" "text",
    "shaming" "jsonb",
    "track_fact" "text",
    "emoji" "jsonb"
);


ALTER TABLE "public"."bot_prompts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."featured" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "featured_artist" "uuid",
    "featured_collector" "uuid",
    "created_at" timestamp without time zone DEFAULT "now"(),
    "updated_at" timestamp without time zone
);


ALTER TABLE "public"."featured" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."history" (
    "guild_id" "text" NOT NULL,
    "user_id" "text" NOT NULL,
    "posted_at" timestamp with time zone NOT NULL,
    "top_artist" "text",
    "top_track" "text",
    "track_id" "text"
);


ALTER TABLE "public"."history" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_activity" (
    "user_id" "uuid" NOT NULL,
    "app" "text" NOT NULL,
    "kind" "text" NOT NULL,
    CONSTRAINT "mn_activity_kind_check" CHECK (("kind" = ANY (ARRAY['saved'::"text", 'liked'::"text"])))
);


ALTER TABLE "public"."mn_activity" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_apps" (
    "id" "text" NOT NULL,
    "creator" "text" NOT NULL,
    "owner_id" "uuid",
    "name" "text" NOT NULL,
    "description" "text" NOT NULL,
    "about" "text" NOT NULL,
    "url" "text" DEFAULT ''::"text" NOT NULL,
    "screenshot" "text" NOT NULL,
    "category" "text" NOT NULL,
    "kind" "text" DEFAULT 'external'::"text" NOT NULL,
    "status" "text" DEFAULT 'draft'::"text" NOT NULL,
    "price" "text" DEFAULT 'Unknown'::"text" NOT NULL,
    "account_required" boolean,
    "permissions" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "embed_mode" "text" DEFAULT 'external'::"text" NOT NULL,
    "review_note" "text" DEFAULT ''::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "instructions" "text" DEFAULT ''::"text" NOT NULL,
    "source_url" "text" DEFAULT ''::"text" NOT NULL,
    "tools_used" "text" DEFAULT ''::"text" NOT NULL,
    "github_url" "text" DEFAULT ''::"text" NOT NULL,
    CONSTRAINT "mn_apps_about_check" CHECK ((("length"(TRIM(BOTH FROM "about")) >= 1) AND ("length"(TRIM(BOTH FROM "about")) <= 30000))),
    CONSTRAINT "mn_apps_category_check" CHECK (("category" = ANY (ARRAY['Discover'::"text", 'Artifacts'::"text", 'Make music'::"text", 'Sound toys'::"text", 'Tools'::"text"]))),
    CONSTRAINT "mn_apps_description_check" CHECK ((("length"(TRIM(BOTH FROM "description")) >= 1) AND ("length"(TRIM(BOTH FROM "description")) <= 180))),
    CONSTRAINT "mn_apps_embed_mode_check" CHECK (("embed_mode" = ANY (ARRAY['embedded'::"text", 'external'::"text"]))),
    CONSTRAINT "mn_apps_github_url_check" CHECK ((("length"("github_url") <= 2048) AND (("github_url" = ''::"text") OR ("github_url" ~ '^https://(www\.)?github\.com/'::"text")))),
    CONSTRAINT "mn_apps_instructions_check" CHECK (("length"("instructions") <= 30000)),
    CONSTRAINT "mn_apps_kind_check" CHECK (("kind" = ANY (ARRAY['external'::"text", 'sequencer'::"text", 'chords'::"text", 'tempo'::"text"]))),
    CONSTRAINT "mn_apps_name_check" CHECK ((("length"(TRIM(BOTH FROM "name")) >= 1) AND ("length"(TRIM(BOTH FROM "name")) <= 60))),
    CONSTRAINT "mn_apps_permissions_check" CHECK (("permissions" <@ ARRAY['camera'::"text", 'microphone'::"text"])),
    CONSTRAINT "mn_apps_price_check" CHECK (("price" = ANY (ARRAY['Free'::"text", 'Paid'::"text", 'Freemium'::"text", 'Unknown'::"text"]))),
    CONSTRAINT "mn_apps_review_note_check" CHECK (("length"("review_note") <= 1000)),
    CONSTRAINT "mn_apps_screenshot_check" CHECK ((("screenshot" ~ '^https://'::"text") OR ("screenshot" ~ '^/[^/]'::"text"))),
    CONSTRAINT "mn_apps_source_url_check" CHECK ((("length"("source_url") <= 2048) AND (("source_url" = ''::"text") OR ("source_url" ~ '^https://'::"text")))),
    CONSTRAINT "mn_apps_status_check" CHECK (("status" = ANY (ARRAY['draft'::"text", 'pending'::"text", 'published'::"text", 'changes_requested'::"text", 'archived'::"text"]))),
    CONSTRAINT "mn_apps_tools_used_check" CHECK (("length"("tools_used") <= 2000)),
    CONSTRAINT "mn_apps_url_check" CHECK ((("url" = ''::"text") OR ("url" ~ '^https://'::"text")))
);


ALTER TABLE "public"."mn_apps" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_comments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "app" "text" NOT NULL,
    "parent" "uuid",
    "author" "text" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "text" "text" NOT NULL,
    "status" "text" DEFAULT 'visible'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "mn_comments_status_check" CHECK (("status" = ANY (ARRAY['visible'::"text", 'deleted'::"text", 'hidden'::"text"]))),
    CONSTRAINT "mn_comments_text_check" CHECK ((("length"(TRIM(BOTH FROM "text")) >= 1) AND ("length"(TRIM(BOTH FROM "text")) <= 1000)))
);


ALTER TABLE "public"."mn_comments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_follows" (
    "user_id" "uuid" NOT NULL,
    "creator" "text" NOT NULL
);


ALTER TABLE "public"."mn_follows" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_media" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "content_type" "text" NOT NULL,
    "data" "bytea" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "mn_media_content_type_check" CHECK (("content_type" = ANY (ARRAY['image/png'::"text", 'image/jpeg'::"text", 'image/webp'::"text"]))),
    CONSTRAINT "mn_media_data_check" CHECK ((("octet_length"("data") >= 1) AND ("octet_length"("data") <= 3145728)))
);


ALTER TABLE "public"."mn_media" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_profiles" (
    "id" "text" NOT NULL,
    "user_id" "uuid",
    "name" "text" NOT NULL,
    "bio" "text" DEFAULT ''::"text" NOT NULL,
    "site" "text" DEFAULT ''::"text" NOT NULL,
    "avatar" "text" DEFAULT ''::"text" NOT NULL,
    "banner" "text" DEFAULT ''::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "mn_profiles_avatar_check" CHECK ((("avatar" = ''::"text") OR ("avatar" ~ '^https://'::"text"))),
    CONSTRAINT "mn_profiles_banner_check" CHECK ((("banner" = ''::"text") OR ("banner" ~ '^https://'::"text"))),
    CONSTRAINT "mn_profiles_bio_check" CHECK (("length"("bio") <= 500)),
    CONSTRAINT "mn_profiles_id_check" CHECK ((("id" ~ '^[a-z][a-z0-9-]{2,29}$'::"text") AND ("id" <> ALL (ARRAY['you'::"text", 'creators'::"text", 'following'::"text", 'saved'::"text", 'review'::"text", 'apps'::"text", 'auth'::"text", 'api'::"text"])))),
    CONSTRAINT "mn_profiles_name_check" CHECK ((("length"(TRIM(BOTH FROM "name")) >= 1) AND ("length"(TRIM(BOTH FROM "name")) <= 60))),
    CONSTRAINT "mn_profiles_site_check" CHECK ((("site" = ''::"text") OR ("site" ~ '^https://'::"text")))
);


ALTER TABLE "public"."mn_profiles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mn_reports" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "target_type" "text" NOT NULL,
    "target" "text" NOT NULL,
    "reason" "text" NOT NULL,
    "status" "text" DEFAULT 'open'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "mn_reports_reason_check" CHECK ((("length"(TRIM(BOTH FROM "reason")) >= 1) AND ("length"(TRIM(BOTH FROM "reason")) <= 1000))),
    CONSTRAINT "mn_reports_status_check" CHECK (("status" = ANY (ARRAY['open'::"text", 'resolved'::"text"]))),
    CONSTRAINT "mn_reports_target_type_check" CHECK (("target_type" = ANY (ARRAY['app'::"text", 'comment'::"text"])))
);


ALTER TABLE "public"."mn_reports" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."oauth_clients" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "redirect_uris" "text"[] NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "oauth_clients_name" CHECK ((("char_length"("name") >= 1) AND ("char_length"("name") <= 200)))
);


ALTER TABLE "public"."oauth_clients" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."oauth_grants" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "client_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_used_at" timestamp with time zone
);


ALTER TABLE "public"."oauth_grants" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."oauth_tokens" (
    "hash" "text" NOT NULL,
    "kind" "text" NOT NULL,
    "grant_id" "uuid" NOT NULL,
    "expires_at" timestamp with time zone,
    "used_at" timestamp with time zone,
    "code_challenge" "text",
    "redirect_uri" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "oauth_tokens_code" CHECK ((("kind" = 'code'::"text") = (("code_challenge" IS NOT NULL) AND ("redirect_uri" IS NOT NULL)))),
    CONSTRAINT "oauth_tokens_expiry" CHECK ((("kind" = 'refresh'::"text") = ("expires_at" IS NULL))),
    CONSTRAINT "oauth_tokens_hash" CHECK (("hash" ~ '^[0-9a-f]{64}$'::"text")),
    CONSTRAINT "oauth_tokens_kind" CHECK (("kind" = ANY (ARRAY['code'::"text", 'access'::"text", 'refresh'::"text"])))
);


ALTER TABLE "public"."oauth_tokens" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."provider_request_cooldowns" (
    "provider_key" "text" NOT NULL,
    "blocked_until" timestamp with time zone NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."provider_request_cooldowns" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."question_planning_admissions" (
    "visitor_key" "text" NOT NULL,
    "admitted_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "question_planning_admissions_key" CHECK (("visitor_key" ~ '^[a-f0-9]{64}$'::"text"))
);


ALTER TABLE "public"."question_planning_admissions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."source_units" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "source_kind" "text" NOT NULL,
    "source_id" "uuid" NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "source_revision" "text" NOT NULL,
    "unit_index" integer NOT NULL,
    "locator" "text" NOT NULL,
    "title" "text",
    "url" "text",
    "text" "text" NOT NULL,
    "text_hash" "text" NOT NULL,
    "tokens" integer NOT NULL,
    "ocr" boolean DEFAULT false NOT NULL,
    "ingest_version" integer NOT NULL,
    "search" "tsvector" GENERATED ALWAYS AS ("to_tsvector"('"english"'::"regconfig", ((COALESCE("title", ''::"text") || ' '::"text") || "text"))) STORED NOT NULL,
    "embedding" "public"."vector"(1536),
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    CONSTRAINT "source_units_source_kind" CHECK (("source_kind" = ANY (ARRAY['vault'::"text", 'social'::"text", 'evidence'::"text"])))
);


ALTER TABLE "public"."source_units" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stories" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "artist_id" "uuid" NOT NULL,
    "kind" "text" NOT NULL,
    "headline" "text" NOT NULL,
    "text" "text" NOT NULL,
    "source_url" "text",
    "source_title" "text",
    "image_url" "text",
    "cta_label" "text",
    "cta_url" "text",
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "album_title" "text",
    "album_key" "text",
    "track_title" "text",
    "track_key" "text",
    CONSTRAINT "stories_cta_check" CHECK ((("kind" <> 'support'::"text") OR (("cta_label" IS NOT NULL) AND ("cta_url" IS NOT NULL)))),
    CONSTRAINT "stories_kind_check" CHECK (("kind" = ANY (ARRAY['artist'::"text", 'album'::"text", 'track'::"text", 'discovery'::"text", 'support'::"text"]))),
    CONSTRAINT "stories_level_check" CHECK (((("kind" <> 'track'::"text") OR ("track_key" IS NOT NULL)) AND (("kind" <> 'album'::"text") OR (("album_key" IS NOT NULL) AND ("track_key" IS NULL))))),
    CONSTRAINT "stories_source_check" CHECK ((("kind" = 'support'::"text") OR (("source_url" IS NOT NULL) AND ("source_title" IS NOT NULL))))
);


ALTER TABLE "public"."stories" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."ugcresearch" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "created_at" timestamp without time zone DEFAULT "now"(),
    "updated_at" timestamp without time zone DEFAULT "now"(),
    "artist_uri" "text",
    "accepted" boolean DEFAULT false,
    "ugc_url" "text",
    "site_name" "text",
    "site_username" "text",
    "artist_id" "uuid",
    "date_processed" timestamp without time zone,
    "name" "text",
    "user_id" "uuid",
    "origin" "text" DEFAULT 'unknown'::"text" NOT NULL
);


ALTER TABLE "public"."ugcresearch" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."urlmap" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "site_url" "text" NOT NULL,
    "site_name" "text" NOT NULL,
    "example" "text" NOT NULL,
    "app_string_format" "text" NOT NULL,
    "order" integer,
    "is_iframe_enabled" boolean DEFAULT false NOT NULL,
    "is_embed_enabled" boolean DEFAULT false NOT NULL,
    "card_description" "text",
    "card_platform_name" "text",
    "is_web3_site" boolean NOT NULL,
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text"),
    "site_image" "text",
    "regex" "text" DEFAULT '""'::"text" NOT NULL,
    "regex_matcher" "text",
    "is_monetized" boolean DEFAULT false NOT NULL,
    "regex_options" "text"[],
    "color_hex" "text" DEFAULT '#000000'::"text",
    "platform_type_list" "public"."platform_type"[] DEFAULT ARRAY['social'::"public"."platform_type"]
);


ALTER TABLE "public"."urlmap" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_tracks" (
    "guild_id" "text" NOT NULL,
    "user_id" "text" NOT NULL,
    "username" "text",
    "tracks" "jsonb" DEFAULT '[]'::"jsonb",
    "top_track" "text",
    "top_artist" "text",
    "last_updated" timestamp with time zone,
    "artists" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL
);


ALTER TABLE "public"."user_tracks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."users" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "email" "text",
    "username" "text",
    "wallet" "text",
    "created_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "updated_at" timestamp with time zone DEFAULT ("now"() AT TIME ZONE 'utc'::"text") NOT NULL,
    "legacy_id" "text",
    "is_admin" boolean DEFAULT false NOT NULL,
    "is_white_listed" boolean DEFAULT false NOT NULL,
    "is_super_admin" boolean DEFAULT false NOT NULL,
    "is_hidden" boolean DEFAULT false NOT NULL,
    "accepted_ugc_count" bigint,
    "privy_user_id" "text",
    "legacy_link_dismissed" boolean DEFAULT false NOT NULL,
    "username_needs_confirmation" boolean DEFAULT false NOT NULL,
    "username_prompted_at" timestamp with time zone
);


ALTER TABLE "public"."users" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."wrap_guilds" (
    "guild_id" "text" NOT NULL,
    "started_at" timestamp with time zone DEFAULT "now"(),
    "local_time" "text",
    "posted" boolean,
    "wrap_up" "jsonb",
    "shame" "jsonb",
    "wrap_tracks" "jsonb",
    "wrap_artists" "jsonb",
    "interval" numeric,
    "channel" "text"
);


ALTER TABLE "public"."wrap_guilds" OWNER TO "postgres";


ALTER TABLE ONLY "mn_private"."artist_bio_provenance"
    ADD CONSTRAINT "artist_bio_provenance_pkey" PRIMARY KEY ("artist_id");



ALTER TABLE ONLY "mn_private"."artist_bio_version_provenance"
    ADD CONSTRAINT "artist_bio_version_provenance_pkey" PRIMARY KEY ("version_id");



ALTER TABLE ONLY "mn_private"."legacy_bio_publications"
    ADD CONSTRAINT "legacy_bio_publications_pkey" PRIMARY KEY ("artist_id");



ALTER TABLE ONLY "mn_private"."moderators"
    ADD CONSTRAINT "moderators_pkey" PRIMARY KEY ("user_id");



ALTER TABLE ONLY "mn_private"."public_url_receipts"
    ADD CONSTRAINT "public_url_receipts_pkey" PRIMARY KEY ("url_hash", "policy_version");



ALTER TABLE ONLY "mn_private"."publishing_keys"
    ADD CONSTRAINT "publishing_keys_key_hash_key" UNIQUE ("key_hash");



ALTER TABLE ONLY "mn_private"."publishing_keys"
    ADD CONSTRAINT "publishing_keys_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "musicnerd_private"."catalog_link_disconnects"
    ADD CONSTRAINT "catalog_link_disconnects_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."account_merge_events"
    ADD CONSTRAINT "account_merge_events_pkey" PRIMARY KEY ("source_user_id");



ALTER TABLE ONLY "public"."aiprompts"
    ADD CONSTRAINT "aiprompts_pkey" PRIMARY KEY ("prompt_id");



ALTER TABLE ONLY "public"."aiprompts"
    ADD CONSTRAINT "aiprompts_prompt_id_key" UNIQUE ("prompt_id");



ALTER TABLE ONLY "public"."api_requests"
    ADD CONSTRAINT "api_requests_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_activity_events"
    ADD CONSTRAINT "artist_activity_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_bio_corrections"
    ADD CONSTRAINT "artist_bio_corrections_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_bio_versions"
    ADD CONSTRAINT "artist_bio_versions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_claims"
    ADD CONSTRAINT "artist_claims_artist_id_key" UNIQUE ("artist_id");



ALTER TABLE ONLY "public"."artist_claims"
    ADD CONSTRAINT "artist_claims_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_directory_preparations"
    ADD CONSTRAINT "artist_directory_preparations_pkey" PRIMARY KEY ("artist_id");



ALTER TABLE ONLY "public"."artist_doc_corrections"
    ADD CONSTRAINT "artist_doc_corrections_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_docs"
    ADD CONSTRAINT "artist_docs_artist_id_key" UNIQUE ("artist_id");



ALTER TABLE ONLY "public"."artist_docs"
    ADD CONSTRAINT "artist_docs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_id_mappings"
    ADD CONSTRAINT "artist_id_mappings_artist_platform_uniq" UNIQUE ("artist_id", "platform");



ALTER TABLE ONLY "public"."artist_id_mappings"
    ADD CONSTRAINT "artist_id_mappings_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_id_mappings"
    ADD CONSTRAINT "artist_id_mappings_platform_id_uniq" UNIQUE ("platform", "platform_id");



ALTER TABLE ONLY "public"."artist_interview_answer_versions"
    ADD CONSTRAINT "artist_interview_answer_versions_answer_revision" PRIMARY KEY ("answer_id", "revision");



ALTER TABLE ONLY "public"."artist_interview_answers"
    ADD CONSTRAINT "artist_interview_answers_artist_question_uniq" UNIQUE ("artist_id", "question_key");



ALTER TABLE ONLY "public"."artist_interview_answers"
    ADD CONSTRAINT "artist_interview_answers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_request" UNIQUE ("artist_id", "request_id");



ALTER TABLE ONLY "public"."artist_interview_question_evidence"
    ADD CONSTRAINT "artist_interview_evidence_ordinal" UNIQUE ("session_id", "ordinal");



ALTER TABLE ONLY "public"."artist_interview_question_evidence"
    ADD CONSTRAINT "artist_interview_question_evidence_pkey" PRIMARY KEY ("answer_id");



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_identity" UNIQUE ("id", "artist_id");



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_request" UNIQUE ("artist_id", "request_id");



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_sitting" UNIQUE ("artist_id", "sitting");



ALTER TABLE ONLY "public"."artist_latest_provider_snapshots"
    ADD CONSTRAINT "artist_latest_provider_snapshots_artist_id_provider_pk" PRIMARY KEY ("artist_id", "provider");



ALTER TABLE ONLY "public"."artist_mapping_exclusions"
    ADD CONSTRAINT "artist_mapping_exclusions_artist_platform_uniq" UNIQUE ("artist_id", "platform");



ALTER TABLE ONLY "public"."artist_mapping_exclusions"
    ADD CONSTRAINT "artist_mapping_exclusions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_onboarding_interview_plans"
    ADD CONSTRAINT "artist_onboarding_interview_plans_pkey" PRIMARY KEY ("artist_id");



ALTER TABLE ONLY "public"."artist_onboarding_steps"
    ADD CONSTRAINT "artist_onboarding_steps_artist_step_uniq" UNIQUE ("artist_id", "step");



ALTER TABLE ONLY "public"."artist_onboarding_steps"
    ADD CONSTRAINT "artist_onboarding_steps_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_question_answers"
    ADD CONSTRAINT "artist_question_answers_job_id_question_hash_pk" PRIMARY KEY ("job_id", "question_hash");



ALTER TABLE ONLY "public"."artist_question_requests"
    ADD CONSTRAINT "artist_question_requests_artist_id_request_hash_pk" PRIMARY KEY ("artist_id", "request_hash");



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_artist_id" UNIQUE ("artist_id", "id");



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_artist_url" UNIQUE ("artist_id", "url");



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_research_evidence"
    ADD CONSTRAINT "artist_research_evidence_candidate_revision" UNIQUE ("candidate_id", "revision");



ALTER TABLE ONLY "public"."artist_research_evidence"
    ADD CONSTRAINT "artist_research_evidence_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_research_jobs"
    ADD CONSTRAINT "artist_research_jobs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_self_edits"
    ADD CONSTRAINT "artist_self_edits_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_social_credits"
    ADD CONSTRAINT "artist_social_credits_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_social_post_versions"
    ADD CONSTRAINT "artist_social_post_versions_source_id_fingerprint_pk" PRIMARY KEY ("source_id", "fingerprint");



ALTER TABLE ONLY "public"."artist_social_posts"
    ADD CONSTRAINT "artist_social_posts_artist_platform_post_uniq" UNIQUE ("artist_id", "platform", "platform_post_id");



ALTER TABLE ONLY "public"."artist_social_posts"
    ADD CONSTRAINT "artist_social_posts_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_social_profiles"
    ADD CONSTRAINT "artist_social_profiles_artist_platform_uniq" UNIQUE ("artist_id", "platform");



ALTER TABLE ONLY "public"."artist_social_profiles"
    ADD CONSTRAINT "artist_social_profiles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artist_social_refreshes"
    ADD CONSTRAINT "artist_social_refreshes_artist_id_platform_account_handle_scope" PRIMARY KEY ("artist_id", "platform", "account_handle", "scope");



ALTER TABLE ONLY "public"."artist_source_assessments"
    ADD CONSTRAINT "artist_source_assessments_pkey" PRIMARY KEY ("source_id");



ALTER TABLE ONLY "public"."artist_vault_source_versions"
    ADD CONSTRAINT "artist_vault_source_versions_source_id_fingerprint_pk" PRIMARY KEY ("source_id", "fingerprint");



ALTER TABLE ONLY "public"."artist_vault_sources"
    ADD CONSTRAINT "artist_vault_sources_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."artists"
    ADD CONSTRAINT "artists_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."featured"
    ADD CONSTRAINT "featured_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."history"
    ADD CONSTRAINT "history_pkey" PRIMARY KEY ("guild_id", "user_id", "posted_at");



ALTER TABLE ONLY "public"."mn_activity"
    ADD CONSTRAINT "mn_activity_pkey" PRIMARY KEY ("user_id", "app", "kind");



ALTER TABLE ONLY "public"."mn_apps"
    ADD CONSTRAINT "mn_apps_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."mn_comments"
    ADD CONSTRAINT "mn_comments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."mn_follows"
    ADD CONSTRAINT "mn_follows_pkey" PRIMARY KEY ("user_id", "creator");



ALTER TABLE ONLY "public"."mn_media"
    ADD CONSTRAINT "mn_media_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."mn_profiles"
    ADD CONSTRAINT "mn_profiles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."mn_profiles"
    ADD CONSTRAINT "mn_profiles_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."mn_reports"
    ADD CONSTRAINT "mn_reports_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."oauth_clients"
    ADD CONSTRAINT "oauth_clients_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."oauth_grants"
    ADD CONSTRAINT "oauth_grants_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."oauth_tokens"
    ADD CONSTRAINT "oauth_tokens_pkey" PRIMARY KEY ("hash");



ALTER TABLE ONLY "public"."provider_request_cooldowns"
    ADD CONSTRAINT "provider_request_cooldowns_pkey" PRIMARY KEY ("provider_key");



ALTER TABLE ONLY "public"."source_units"
    ADD CONSTRAINT "source_units_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."source_units"
    ADD CONSTRAINT "source_units_source_unit" UNIQUE ("source_kind", "source_id", "unit_index");



ALTER TABLE ONLY "public"."stories"
    ADD CONSTRAINT "stories_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bot_prompts"
    ADD CONSTRAINT "summary_prompts_pkey" PRIMARY KEY ("prompts");



ALTER TABLE ONLY "public"."ugcresearch"
    ADD CONSTRAINT "ugcresearch_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."urlmap"
    ADD CONSTRAINT "urlmap_appstingformat_key" UNIQUE ("app_string_format");



ALTER TABLE ONLY "public"."urlmap"
    ADD CONSTRAINT "urlmap_example_key" UNIQUE ("example");



ALTER TABLE ONLY "public"."urlmap"
    ADD CONSTRAINT "urlmap_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."urlmap"
    ADD CONSTRAINT "urlmap_siteurl_key" UNIQUE ("site_url");



ALTER TABLE ONLY "public"."user_tracks"
    ADD CONSTRAINT "user_tracks_pkey" PRIMARY KEY ("guild_id", "user_id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_privy_user_id_key" UNIQUE ("privy_user_id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_wallet_key" UNIQUE ("wallet");



ALTER TABLE ONLY "public"."wrap_guilds"
    ADD CONSTRAINT "wrap_guilds_pkey" PRIMARY KEY ("guild_id");



CREATE INDEX "api_requests_created_at" ON "public"."api_requests" USING "btree" ("created_at");



CREATE INDEX "api_requests_user_id" ON "public"."api_requests" USING "btree" ("user_id");



CREATE INDEX "artist_activity_actor_created_at" ON "public"."artist_activity_events" USING "btree" ("actor_user_id", "created_at" DESC NULLS LAST);



CREATE INDEX "artist_activity_artist_created_at" ON "public"."artist_activity_events" USING "btree" ("artist_id", "created_at" DESC NULLS LAST);



CREATE INDEX "artist_activity_created_at" ON "public"."artist_activity_events" USING "btree" ("created_at" DESC NULLS LAST, "id");



CREATE INDEX "artist_bio_corrections_status_created" ON "public"."artist_bio_corrections" USING "btree" ("status", "created_at");



CREATE INDEX "artist_bio_corrections_user_created" ON "public"."artist_bio_corrections" USING "btree" ("user_id", "created_at");



CREATE UNIQUE INDEX "artist_doc_corrections_artist_claim_uniq" ON "public"."artist_doc_corrections" USING "btree" ("artist_id", "claim");



CREATE INDEX "artist_interview_answer_versions_artist" ON "public"."artist_interview_answer_versions" USING "btree" ("artist_id");



CREATE INDEX "artist_interview_boundaries_active" ON "public"."artist_interview_boundaries" USING "btree" ("artist_id", "sitting") WHERE ("retracted_at" IS NULL);



CREATE INDEX "artist_interview_boundaries_activity" ON "public"."artist_interview_boundaries" USING "btree" ("activity_id");



CREATE INDEX "artist_interview_boundaries_creator" ON "public"."artist_interview_boundaries" USING "btree" ("created_by");



CREATE INDEX "artist_interview_boundaries_origin" ON "public"."artist_interview_boundaries" USING "btree" ("origin_answer_id");



CREATE INDEX "artist_interview_boundaries_retraction_activity" ON "public"."artist_interview_boundaries" USING "btree" ("retraction_activity_id");



CREATE INDEX "artist_interview_boundaries_retractor" ON "public"."artist_interview_boundaries" USING "btree" ("retracted_by");



CREATE INDEX "artist_interview_evidence_artist" ON "public"."artist_interview_question_evidence" USING "btree" ("artist_id");



CREATE UNIQUE INDEX "artist_interview_sessions_active" ON "public"."artist_interview_sessions" USING "btree" ("artist_id") WHERE ("state" = 'active'::"text");



CREATE INDEX "artist_interview_sessions_creator" ON "public"."artist_interview_sessions" USING "btree" ("created_by");



CREATE INDEX "artist_question_answers_expiry" ON "public"."artist_question_answers" USING "btree" ("expires_at");



CREATE INDEX "artist_question_requests_expiry" ON "public"."artist_question_requests" USING "btree" ("expires_at");



CREATE INDEX "artist_research_candidates_review" ON "public"."artist_research_candidates" USING "btree" ("artist_id", "curation", "id");



CREATE INDEX "artist_research_evidence_artist" ON "public"."artist_research_evidence" USING "btree" ("artist_id");



CREATE INDEX "artist_research_evidence_latest" ON "public"."artist_research_evidence" USING "btree" ("candidate_id", "retrieved_at", "id");



CREATE UNIQUE INDEX "artist_research_jobs_auto_source_live" ON "public"."artist_research_jobs" USING "btree" ("artist_id", (("state" ->> 'autoSourceId'::"text"))) WHERE (("kind" = 'source_extract'::"text") AND (("state" ->> 'version'::"text") = '2'::"text") AND ("status" = ANY (ARRAY['queued'::"text", 'pending'::"text", 'running'::"text"])));



CREATE INDEX "artist_research_jobs_catalog_anchor" ON "public"."artist_research_jobs" USING "btree" ("artist_id", (("state" -> 'anchor'::"text"))) WHERE ("kind" = 'catalog_match'::"text");



CREATE UNIQUE INDEX "artist_research_jobs_catalog_single_worker" ON "public"."artist_research_jobs" USING "btree" ("kind") WHERE (("kind" = 'catalog_match'::"text") AND ("status" = 'running'::"text"));



CREATE INDEX "artist_research_jobs_claimable" ON "public"."artist_research_jobs" USING "btree" ("status", "claimed_at", "created_at");



CREATE UNIQUE INDEX "artist_research_jobs_one_live" ON "public"."artist_research_jobs" USING "btree" ("artist_id", "kind") WHERE ("status" = ANY (ARRAY['pending'::"text", 'running'::"text"]));



CREATE INDEX "artist_research_jobs_question_created" ON "public"."artist_research_jobs" USING "btree" ("created_at") WHERE ("kind" = 'question_research'::"text");



CREATE INDEX "artist_self_edits_time_idx" ON "public"."artist_self_edits" USING "btree" ("created_at" DESC NULLS LAST);



CREATE INDEX "artist_self_edits_user_time_idx" ON "public"."artist_self_edits" USING "btree" ("user_id", "created_at" DESC NULLS LAST, "id" DESC NULLS LAST);



CREATE UNIQUE INDEX "artist_social_credits_uniq" ON "public"."artist_social_credits" USING "btree" ("artist_id", "kind", "source_url", "md5"("quote"), COALESCE("subject", ''::"text"), "md5"("label"));



CREATE INDEX "artist_social_post_versions_artist" ON "public"."artist_social_post_versions" USING "btree" ("artist_id");



CREATE INDEX "artist_source_assessments_artist" ON "public"."artist_source_assessments" USING "btree" ("artist_id");



CREATE INDEX "artist_vault_source_versions_artist" ON "public"."artist_vault_source_versions" USING "btree" ("artist_id");



CREATE UNIQUE INDEX "artist_vault_sources_artist_url_uniq" ON "public"."artist_vault_sources" USING "btree" ("artist_id", "url");



CREATE INDEX "artists_added_by_created_at_idx" ON "public"."artists" USING "btree" ("added_by", "created_at");



CREATE UNIQUE INDEX "artists_deezer_uniq" ON "public"."artists" USING "btree" ("deezer") WHERE ("deezer" IS NOT NULL);



CREATE INDEX "artists_handle_bandcamp_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("bandcamp", '@'::"text")));



CREATE INDEX "artists_handle_deezer_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("deezer", '@'::"text")));



CREATE INDEX "artists_handle_facebook_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("facebook", '@'::"text")));



CREATE INDEX "artists_handle_instagram_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("instagram", '@'::"text")));



CREATE INDEX "artists_handle_soundcloud_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("soundcloud", '@'::"text")));



CREATE INDEX "artists_handle_spotify_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("spotify", '@'::"text")));



CREATE INDEX "artists_handle_tiktok_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("tiktok", '@'::"text")));



CREATE INDEX "artists_handle_twitch_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("twitch", '@'::"text")));



CREATE INDEX "artists_handle_x_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("x", '@'::"text")));



CREATE INDEX "artists_handle_youtube_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("youtube", '@'::"text")));



CREATE INDEX "artists_handle_youtubechannel_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("youtubechannel", '@'::"text")));



CREATE INDEX "artists_lcname_btree_idx" ON "public"."artists" USING "btree" ("lcname");



CREATE INDEX "artists_lcname_trgm_gin" ON "public"."artists" USING "gin" ("lcname" "public"."gin_trgm_ops");



CREATE INDEX "artists_lcname_trgm_idx" ON "public"."artists" USING "gist" ("lcname" "public"."gist_trgm_ops");



CREATE INDEX "artists_music_audius_owner_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("btrim"("audius"), '@'::"text")));



CREATE INDEX "artists_music_bandcamp_owner_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("btrim"("bandcamp"), '@'::"text")));



CREATE INDEX "artists_music_mixcloud_owner_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("btrim"("mixcloud"), '@'::"text")));



CREATE INDEX "artists_music_soundcloud_owner_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("btrim"("soundcloud"), '@'::"text")));



CREATE INDEX "artists_music_subvert_owner_idx" ON "public"."artists" USING "btree" ("lower"("ltrim"("btrim"("subvert"), '@'::"text")));



CREATE INDEX "artists_music_supercollector_owner_idx" ON "public"."artists" USING "btree" ("regexp_replace"("lower"("ltrim"("btrim"("supercollector"), '@'::"text")), '[.]eth$'::"text", ''::"text"));



CREATE INDEX "artists_name_trgm_idx" ON "public"."artists" USING "gist" ("name" "public"."gist_trgm_ops");



CREATE UNIQUE INDEX "artists_spotify_uniq" ON "public"."artists" USING "btree" ("spotify") WHERE ("spotify" IS NOT NULL);



CREATE INDEX "idx_artist_bio_versions_artist_id" ON "public"."artist_bio_versions" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_claims_artist_id" ON "public"."artist_claims" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_claims_user_id" ON "public"."artist_claims" USING "btree" ("user_id");



CREATE INDEX "idx_artist_doc_corrections_artist_id" ON "public"."artist_doc_corrections" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_id_mappings_confidence" ON "public"."artist_id_mappings" USING "btree" ("confidence");



CREATE INDEX "idx_artist_id_mappings_platform_artist" ON "public"."artist_id_mappings" USING "btree" ("platform", "artist_id");



CREATE INDEX "idx_artist_interview_answers_artist_id" ON "public"."artist_interview_answers" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_mapping_exclusions_platform" ON "public"."artist_mapping_exclusions" USING "btree" ("platform");



CREATE INDEX "idx_artist_onboarding_steps_artist_id" ON "public"."artist_onboarding_steps" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_social_credits_artist" ON "public"."artist_social_credits" USING "btree" ("artist_id", "kind");



CREATE INDEX "idx_artist_social_posts_artist_id" ON "public"."artist_social_posts" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_social_posts_own" ON "public"."artist_social_posts" USING "btree" ("artist_id", "is_own_post");



CREATE INDEX "idx_artist_social_profiles_artist_id" ON "public"."artist_social_profiles" USING "btree" ("artist_id");



CREATE INDEX "idx_artist_vault_sources_artist_id" ON "public"."artist_vault_sources" USING "btree" ("artist_id");



CREATE INDEX "idx_artists_added_by" ON "public"."artists" USING "btree" ("added_by");



CREATE INDEX "idx_artists_created_at" ON "public"."artists" USING "btree" ("created_at" DESC NULLS LAST);



CREATE INDEX "idx_artists_name" ON "public"."artists" USING "btree" ("name");



CREATE INDEX "idx_artists_name_gin" ON "public"."artists" USING "gin" ("to_tsvector"('"english"'::"regconfig", "name"));



CREATE INDEX "idx_ugcresearch_date_processed" ON "public"."ugcresearch" USING "btree" ("date_processed" DESC NULLS LAST);



CREATE INDEX "idx_ugcresearch_user_id" ON "public"."ugcresearch" USING "btree" ("user_id");



CREATE INDEX "idx_user_tracks_guild_id" ON "public"."user_tracks" USING "btree" ("guild_id");



CREATE INDEX "idx_user_tracks_user_id" ON "public"."user_tracks" USING "btree" ("user_id");



CREATE INDEX "mn_apps_creator_status_idx" ON "public"."mn_apps" USING "btree" ("creator", "status");



CREATE INDEX "mn_apps_owner_id_idx" ON "public"."mn_apps" USING "btree" ("owner_id");



CREATE INDEX "mn_comments_app_created_at_idx" ON "public"."mn_comments" USING "btree" ("app", "created_at");



CREATE INDEX "mn_comments_parent_idx" ON "public"."mn_comments" USING "btree" ("parent");



CREATE INDEX "mn_comments_user_id_idx" ON "public"."mn_comments" USING "btree" ("user_id");



CREATE INDEX "mn_follows_creator_idx" ON "public"."mn_follows" USING "btree" ("creator");



CREATE INDEX "mn_media_user_id" ON "public"."mn_media" USING "btree" ("user_id");



CREATE INDEX "mn_reports_status_idx" ON "public"."mn_reports" USING "btree" ("status");



CREATE INDEX "oauth_grants_client" ON "public"."oauth_grants" USING "btree" ("client_id");



CREATE INDEX "oauth_grants_user" ON "public"."oauth_grants" USING "btree" ("user_id", "created_at" DESC NULLS LAST);



CREATE INDEX "oauth_tokens_grant" ON "public"."oauth_tokens" USING "btree" ("grant_id");



CREATE INDEX "question_planning_admissions_time" ON "public"."question_planning_admissions" USING "btree" ("admitted_at");



CREATE INDEX "question_planning_admissions_visitor_time" ON "public"."question_planning_admissions" USING "btree" ("visitor_key", "admitted_at");



CREATE INDEX "source_units_artist" ON "public"."source_units" USING "btree" ("artist_id", "source_kind", "source_id");



CREATE INDEX "source_units_embedding" ON "public"."source_units" USING "hnsw" ("embedding" "public"."vector_cosine_ops");



CREATE INDEX "source_units_search" ON "public"."source_units" USING "gin" ("search");



CREATE INDEX "stories_artist_track_album" ON "public"."stories" USING "btree" ("artist_id", "track_key", "album_key", "created_at");



CREATE INDEX "ugcresearch_user_created_at_idx" ON "public"."ugcresearch" USING "btree" ("user_id", "created_at");



CREATE UNIQUE INDEX "users_public_username_unique" ON "public"."users" USING "btree" ("lower"("btrim"("username"))) WHERE ((NULLIF("btrim"("username"), ''::"text") IS NOT NULL) AND ("username" !~ '[^[:space:]@]+@[^[:space:]@]+'::"text") AND ("lower"("btrim"("username")) IS DISTINCT FROM "lower"("btrim"("wallet"))));



CREATE OR REPLACE TRIGGER "consume_legacy_bio_provenance" AFTER INSERT OR DELETE OR UPDATE ON "mn_private"."artist_bio_provenance" FOR EACH ROW EXECUTE FUNCTION "mn_private"."consume_legacy_bio_publication"();



CREATE OR REPLACE TRIGGER "artists_catalog_counterpart" AFTER INSERT OR UPDATE ON "public"."artists" FOR EACH ROW EXECUTE FUNCTION "musicnerd_private"."queue_catalog_counterpart_after_write"();



CREATE OR REPLACE TRIGGER "artists_validate_catalog_identity" BEFORE INSERT OR UPDATE OF "spotify", "deezer" ON "public"."artists" FOR EACH ROW EXECUTE FUNCTION "musicnerd_private"."validate_catalog_identity_write"();



CREATE OR REPLACE TRIGGER "catalog_exclusion_artist_fence" BEFORE INSERT OR DELETE OR UPDATE ON "public"."artist_mapping_exclusions" FOR EACH ROW EXECUTE FUNCTION "musicnerd_private"."lock_catalog_exclusion_artist"();



CREATE OR REPLACE TRIGGER "consume_legacy_bio_claim" AFTER DELETE OR UPDATE ON "public"."artist_claims" FOR EACH ROW EXECUTE FUNCTION "mn_private"."consume_legacy_bio_publication"();



CREATE OR REPLACE TRIGGER "consume_legacy_bio_source" AFTER DELETE OR UPDATE ON "public"."artist_vault_sources" FOR EACH ROW EXECUTE FUNCTION "mn_private"."consume_legacy_bio_publication"();



CREATE OR REPLACE TRIGGER "consume_legacy_bio_text" AFTER UPDATE OF "bio" ON "public"."artists" FOR EACH ROW EXECUTE FUNCTION "mn_private"."consume_legacy_bio_publication"();



CREATE OR REPLACE TRIGGER "delete_research_evidence_units" AFTER DELETE ON "public"."artist_research_evidence" FOR EACH ROW EXECUTE FUNCTION "public"."delete_research_evidence_units"();



CREATE OR REPLACE TRIGGER "delete_social_post_units" AFTER DELETE ON "public"."artist_social_posts" FOR EACH ROW EXECUTE FUNCTION "public"."delete_social_post_units"();



CREATE OR REPLACE TRIGGER "delete_vault_source_units" AFTER DELETE ON "public"."artist_vault_sources" FOR EACH ROW EXECUTE FUNCTION "public"."delete_vault_source_units"();



CREATE OR REPLACE TRIGGER "mn_guard_app" BEFORE INSERT OR UPDATE ON "public"."mn_apps" FOR EACH ROW EXECUTE FUNCTION "mn_private"."guard_app"();



CREATE OR REPLACE TRIGGER "mn_guard_comment" BEFORE INSERT OR UPDATE ON "public"."mn_comments" FOR EACH ROW EXECUTE FUNCTION "mn_private"."guard_comment"();



CREATE OR REPLACE TRIGGER "mn_guard_profile" BEFORE UPDATE ON "public"."mn_profiles" FOR EACH ROW EXECUTE FUNCTION "mn_private"."guard_profile"();



CREATE OR REPLACE TRIGGER "mn_sync_account_name" AFTER UPDATE OF "username" ON "public"."users" FOR EACH ROW WHEN (("old"."username" IS DISTINCT FROM "new"."username")) EXECUTE FUNCTION "mn_private"."sync_account_name"();



CREATE OR REPLACE TRIGGER "mn_use_account_name" BEFORE INSERT OR UPDATE ON "public"."mn_profiles" FOR EACH ROW EXECUTE FUNCTION "mn_private"."use_account_name"();



CREATE OR REPLACE TRIGGER "require_about_writer_version" BEFORE UPDATE OF "bio" ON "public"."artists" FOR EACH ROW EXECUTE FUNCTION "mn_private"."require_about_writer_version"();



CREATE OR REPLACE TRIGGER "retain_social_post_version" AFTER UPDATE ON "public"."artist_social_posts" FOR EACH ROW EXECUTE FUNCTION "public"."retain_social_post_version"();



CREATE OR REPLACE TRIGGER "retain_vault_source_version" AFTER UPDATE ON "public"."artist_vault_sources" FOR EACH ROW EXECUTE FUNCTION "public"."retain_vault_source_version"();



CREATE OR REPLACE TRIGGER "tr_wrap_guilds_notify" AFTER INSERT OR DELETE ON "public"."wrap_guilds" FOR EACH ROW EXECUTE FUNCTION "public"."notify_wrap_guilds_changed"();



CREATE OR REPLACE TRIGGER "update_updated_at" BEFORE UPDATE ON "public"."artists" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_updated_at" BEFORE UPDATE ON "public"."featured" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_updated_at" BEFORE UPDATE ON "public"."ugcresearch" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_updated_at" BEFORE UPDATE ON "public"."urlmap" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



CREATE OR REPLACE TRIGGER "update_updated_at" BEFORE UPDATE ON "public"."users" FOR EACH ROW EXECUTE FUNCTION "public"."update_updated_at_column"();



ALTER TABLE ONLY "mn_private"."artist_bio_provenance"
    ADD CONSTRAINT "artist_bio_provenance_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "mn_private"."artist_bio_version_provenance"
    ADD CONSTRAINT "artist_bio_version_provenance_version_id_artist_bio_versions_id" FOREIGN KEY ("version_id") REFERENCES "public"."artist_bio_versions"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "mn_private"."legacy_bio_publications"
    ADD CONSTRAINT "legacy_bio_publications_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "mn_private"."legacy_bio_publications"
    ADD CONSTRAINT "legacy_bio_publications_claim_id_artist_claims_id_fk" FOREIGN KEY ("claim_id") REFERENCES "public"."artist_claims"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "mn_private"."moderators"
    ADD CONSTRAINT "moderators_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "mn_private"."publishing_keys"
    ADD CONSTRAINT "publishing_keys_creator_fkey" FOREIGN KEY ("creator") REFERENCES "public"."mn_profiles"("id");



ALTER TABLE ONLY "public"."api_requests"
    ADD CONSTRAINT "api_requests_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_activity_events"
    ADD CONSTRAINT "artist_activity_events_actor_user_id_users_id_fk" FOREIGN KEY ("actor_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_activity_events"
    ADD CONSTRAINT "artist_activity_events_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_bio_corrections"
    ADD CONSTRAINT "artist_bio_corrections_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_bio_corrections"
    ADD CONSTRAINT "artist_bio_corrections_reviewed_by_fkey" FOREIGN KEY ("reviewed_by") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."artist_bio_corrections"
    ADD CONSTRAINT "artist_bio_corrections_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."artist_bio_versions"
    ADD CONSTRAINT "artist_bio_versions_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_claims"
    ADD CONSTRAINT "artist_claims_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."artist_claims"
    ADD CONSTRAINT "artist_claims_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."artist_directory_preparations"
    ADD CONSTRAINT "artist_directory_preparations_activity_id_artist_activity_event" FOREIGN KEY ("activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_directory_preparations"
    ADD CONSTRAINT "artist_directory_preparations_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_directory_preparations"
    ADD CONSTRAINT "artist_directory_preparations_job_id_artist_research_jobs_id_fk" FOREIGN KEY ("job_id") REFERENCES "public"."artist_research_jobs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_doc_corrections"
    ADD CONSTRAINT "artist_doc_corrections_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_docs"
    ADD CONSTRAINT "artist_docs_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_id_mappings"
    ADD CONSTRAINT "artist_id_mappings_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."artist_interview_answer_versions"
    ADD CONSTRAINT "artist_interview_answer_versions_actor_user_id_users_id_fk" FOREIGN KEY ("actor_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_answer_versions"
    ADD CONSTRAINT "artist_interview_answer_versions_answer_id_artist_interview_ans" FOREIGN KEY ("answer_id") REFERENCES "public"."artist_interview_answers"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_answer_versions"
    ADD CONSTRAINT "artist_interview_answer_versions_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_answers"
    ADD CONSTRAINT "artist_interview_answers_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_activity_id_artist_activity_events_" FOREIGN KEY ("activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_created_by_users_id_fk" FOREIGN KEY ("created_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_origin_answer_id_artist_interview_a" FOREIGN KEY ("origin_answer_id") REFERENCES "public"."artist_interview_answers"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_retracted_by_users_id_fk" FOREIGN KEY ("retracted_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_boundaries"
    ADD CONSTRAINT "artist_interview_boundaries_retraction_activity_id_artist_activ" FOREIGN KEY ("retraction_activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_interview_question_evidence"
    ADD CONSTRAINT "artist_interview_question_evidence_answer_id_artist_interview_a" FOREIGN KEY ("answer_id") REFERENCES "public"."artist_interview_answers"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_question_evidence"
    ADD CONSTRAINT "artist_interview_question_evidence_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_interview_sessions"
    ADD CONSTRAINT "artist_interview_sessions_created_by_users_id_fk" FOREIGN KEY ("created_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_latest_provider_snapshots"
    ADD CONSTRAINT "artist_latest_provider_snapshots_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_mapping_exclusions"
    ADD CONSTRAINT "artist_mapping_exclusions_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."artist_onboarding_interview_plans"
    ADD CONSTRAINT "artist_onboarding_interview_plans_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_onboarding_interview_plans"
    ADD CONSTRAINT "artist_onboarding_interview_plans_claim_id_artist_claims_id_fk" FOREIGN KEY ("claim_id") REFERENCES "public"."artist_claims"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_onboarding_steps"
    ADD CONSTRAINT "artist_onboarding_steps_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_question_answers"
    ADD CONSTRAINT "artist_question_answers_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_question_answers"
    ADD CONSTRAINT "artist_question_answers_job_id_artist_research_jobs_id_fk" FOREIGN KEY ("job_id") REFERENCES "public"."artist_research_jobs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_question_requests"
    ADD CONSTRAINT "artist_question_requests_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_question_requests"
    ADD CONSTRAINT "artist_question_requests_job_id_artist_research_jobs_id_fk" FOREIGN KEY ("job_id") REFERENCES "public"."artist_research_jobs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_review_activity_id_artist_activity_e" FOREIGN KEY ("review_activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_reviewed_by_users_id_fk" FOREIGN KEY ("reviewed_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_research_candidates"
    ADD CONSTRAINT "artist_research_candidates_source_id_artist_vault_sources_id_fk" FOREIGN KEY ("source_id") REFERENCES "public"."artist_vault_sources"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_research_evidence"
    ADD CONSTRAINT "artist_research_evidence_candidate_artist" FOREIGN KEY ("artist_id", "candidate_id") REFERENCES "public"."artist_research_candidates"("artist_id", "id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_research_jobs"
    ADD CONSTRAINT "artist_research_jobs_activity_id_artist_activity_events_id_fk" FOREIGN KEY ("activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_research_jobs"
    ADD CONSTRAINT "artist_research_jobs_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_self_edits"
    ADD CONSTRAINT "artist_self_edits_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_self_edits"
    ADD CONSTRAINT "artist_self_edits_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_credits"
    ADD CONSTRAINT "artist_social_credits_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_post_versions"
    ADD CONSTRAINT "artist_social_post_versions_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_post_versions"
    ADD CONSTRAINT "artist_social_post_versions_source_id_artist_social_posts_id_fk" FOREIGN KEY ("source_id") REFERENCES "public"."artist_social_posts"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_posts"
    ADD CONSTRAINT "artist_social_posts_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_profiles"
    ADD CONSTRAINT "artist_social_profiles_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_social_refreshes"
    ADD CONSTRAINT "artist_social_refreshes_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_source_assessments"
    ADD CONSTRAINT "artist_source_assessments_activity_id_artist_activity_events_id" FOREIGN KEY ("activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_source_assessments"
    ADD CONSTRAINT "artist_source_assessments_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_source_assessments"
    ADD CONSTRAINT "artist_source_assessments_source_id_artist_vault_sources_id_fk" FOREIGN KEY ("source_id") REFERENCES "public"."artist_vault_sources"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_vault_source_versions"
    ADD CONSTRAINT "artist_vault_source_versions_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_vault_source_versions"
    ADD CONSTRAINT "artist_vault_source_versions_source_id_artist_vault_sources_id_" FOREIGN KEY ("source_id") REFERENCES "public"."artist_vault_sources"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."artist_vault_sources"
    ADD CONSTRAINT "artist_vault_sources_activity_id_artist_activity_events_id_fk" FOREIGN KEY ("activity_id") REFERENCES "public"."artist_activity_events"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."artist_vault_sources"
    ADD CONSTRAINT "artist_vault_sources_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."artists"
    ADD CONSTRAINT "artists_added_by_fkey" FOREIGN KEY ("added_by") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."featured"
    ADD CONSTRAINT "featured_featured_artist_fkey" FOREIGN KEY ("featured_artist") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."featured"
    ADD CONSTRAINT "featured_featured_collector_fkey" FOREIGN KEY ("featured_collector") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."artist_interview_question_evidence"
    ADD CONSTRAINT "interview_evidence_session_artist" FOREIGN KEY ("session_id", "artist_id") REFERENCES "public"."artist_interview_sessions"("id", "artist_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."mn_activity"
    ADD CONSTRAINT "mn_activity_app_fkey" FOREIGN KEY ("app") REFERENCES "public"."mn_apps"("id");



ALTER TABLE ONLY "public"."mn_activity"
    ADD CONSTRAINT "mn_activity_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_apps"
    ADD CONSTRAINT "mn_apps_creator_fkey" FOREIGN KEY ("creator") REFERENCES "public"."mn_profiles"("id");



ALTER TABLE ONLY "public"."mn_apps"
    ADD CONSTRAINT "mn_apps_owner_id_fkey" FOREIGN KEY ("owner_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_comments"
    ADD CONSTRAINT "mn_comments_app_fkey" FOREIGN KEY ("app") REFERENCES "public"."mn_apps"("id");



ALTER TABLE ONLY "public"."mn_comments"
    ADD CONSTRAINT "mn_comments_author_fkey" FOREIGN KEY ("author") REFERENCES "public"."mn_profiles"("id");



ALTER TABLE ONLY "public"."mn_comments"
    ADD CONSTRAINT "mn_comments_parent_fkey" FOREIGN KEY ("parent") REFERENCES "public"."mn_comments"("id");



ALTER TABLE ONLY "public"."mn_comments"
    ADD CONSTRAINT "mn_comments_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_follows"
    ADD CONSTRAINT "mn_follows_creator_fkey" FOREIGN KEY ("creator") REFERENCES "public"."mn_profiles"("id");



ALTER TABLE ONLY "public"."mn_follows"
    ADD CONSTRAINT "mn_follows_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_media"
    ADD CONSTRAINT "mn_media_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_profiles"
    ADD CONSTRAINT "mn_profiles_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."mn_reports"
    ADD CONSTRAINT "mn_reports_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE ONLY "public"."oauth_grants"
    ADD CONSTRAINT "oauth_grants_client_id_oauth_clients_id_fk" FOREIGN KEY ("client_id") REFERENCES "public"."oauth_clients"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."oauth_grants"
    ADD CONSTRAINT "oauth_grants_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."oauth_tokens"
    ADD CONSTRAINT "oauth_tokens_grant_id_oauth_grants_id_fk" FOREIGN KEY ("grant_id") REFERENCES "public"."oauth_grants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."source_units"
    ADD CONSTRAINT "source_units_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stories"
    ADD CONSTRAINT "stories_artist_id_artists_id_fk" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."ugcresearch"
    ADD CONSTRAINT "ugcresearch_artist_id_fkey" FOREIGN KEY ("artist_id") REFERENCES "public"."artists"("id");



ALTER TABLE ONLY "public"."ugcresearch"
    ADD CONSTRAINT "ugcresearch_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id");



ALTER TABLE "mn_private"."artist_bio_provenance" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "mn_private"."artist_bio_version_provenance" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "mn_private"."legacy_bio_publications" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "mnweb_artist_bio_provenance" ON "mn_private"."artist_bio_provenance" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_artist_bio_version_provenance" ON "mn_private"."artist_bio_version_provenance" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_legacy_bio_publications_select" ON "mn_private"."legacy_bio_publications" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_public_url_receipts_insert" ON "mn_private"."public_url_receipts" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_public_url_receipts_select" ON "mn_private"."public_url_receipts" FOR SELECT TO "mnweb" USING (true);



ALTER TABLE "mn_private"."moderators" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "mn_private"."public_url_receipts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "mn_private"."publishing_keys" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "musicnerd_private"."catalog_link_disconnects" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "Allow webmapdata_editor to see all rows" ON "public"."artists" FOR SELECT TO "webmapdata_editor" USING (true);



CREATE POLICY "Allow webmapdata_editor to update webmapdata column" ON "public"."artists" FOR UPDATE TO "webmapdata_editor" USING (true);



ALTER TABLE "public"."account_merge_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "activity_create" ON "public"."mn_activity" FOR INSERT TO "mnweb" WITH CHECK ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) AND (EXISTS ( SELECT 1
   FROM "public"."mn_apps"
  WHERE (("mn_apps"."id" = "mn_activity"."app") AND ("mn_apps"."status" = 'published'::"text"))))));



CREATE POLICY "activity_delete" ON "public"."mn_activity" FOR DELETE TO "mnweb" USING (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



CREATE POLICY "activity_read" ON "public"."mn_activity" FOR SELECT TO "mnweb" USING (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



ALTER TABLE "public"."aiprompts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."api_requests" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "apps_create" ON "public"."mn_apps" FOR INSERT TO "mnweb" WITH CHECK ((("owner_id" = ( SELECT "auth"."uid"() AS "uid")) AND (EXISTS ( SELECT 1
   FROM "public"."mn_profiles"
  WHERE (("mn_profiles"."id" = "mn_apps"."creator") AND ("mn_profiles"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))) AND ("kind" = 'external'::"text") AND (("status" = ANY (ARRAY['draft'::"text", 'pending'::"text"])) OR (("status" = 'published'::"text") AND ( SELECT "mn_private"."is_publisher"() AS "is_publisher")))));



CREATE POLICY "apps_edit" ON "public"."mn_apps" FOR UPDATE TO "mnweb" USING ((("owner_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator"))) WITH CHECK (((("owner_id" = ( SELECT "auth"."uid"() AS "uid")) AND (EXISTS ( SELECT 1
   FROM "public"."mn_profiles"
  WHERE (("mn_profiles"."id" = "mn_apps"."creator") AND ("mn_profiles"."user_id" = ( SELECT "auth"."uid"() AS "uid")))))) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator")));



CREATE POLICY "apps_read" ON "public"."mn_apps" FOR SELECT TO "anon", "mnweb" USING ((("status" = 'published'::"text") OR ("owner_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator")));



ALTER TABLE "public"."artist_activity_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_bio_corrections" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_bio_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_claims" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_directory_preparations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_doc_corrections" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_docs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_id_mappings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_interview_answer_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_interview_answers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_interview_boundaries" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_interview_question_evidence" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_interview_sessions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_latest_provider_snapshots" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_mapping_exclusions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_onboarding_interview_plans" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_onboarding_steps" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_question_answers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_question_requests" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_research_candidates" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_research_evidence" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_research_jobs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_self_edits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_social_credits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_social_post_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_social_posts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_social_profiles" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_social_refreshes" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_source_assessments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_vault_source_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artist_vault_sources" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."artists" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."bot_prompts" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "comments_create" ON "public"."mn_comments" FOR INSERT TO "mnweb" WITH CHECK ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) AND (EXISTS ( SELECT 1
   FROM "public"."mn_profiles"
  WHERE (("mn_profiles"."id" = "mn_comments"."author") AND ("mn_profiles"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))) AND (EXISTS ( SELECT 1
   FROM "public"."mn_apps"
  WHERE (("mn_apps"."id" = "mn_comments"."app") AND ("mn_apps"."status" = 'published'::"text"))))));



CREATE POLICY "comments_edit" ON "public"."mn_comments" FOR UPDATE TO "mnweb" USING ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator"))) WITH CHECK ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator")));



CREATE POLICY "comments_read" ON "public"."mn_comments" FOR SELECT TO "anon", "mnweb" USING (((("status" = ANY (ARRAY['visible'::"text", 'deleted'::"text"])) AND (EXISTS ( SELECT 1
   FROM "public"."mn_apps"
  WHERE (("mn_apps"."id" = "mn_comments"."app") AND ("mn_apps"."status" = 'published'::"text"))))) OR ("user_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator")));



ALTER TABLE "public"."featured" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "follows_create" ON "public"."mn_follows" FOR INSERT TO "mnweb" WITH CHECK ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) AND (NOT (EXISTS ( SELECT 1
   FROM "public"."mn_profiles"
  WHERE (("mn_profiles"."id" = "mn_follows"."creator") AND ("mn_profiles"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))))));



CREATE POLICY "follows_delete" ON "public"."mn_follows" FOR DELETE TO "mnweb" USING (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



CREATE POLICY "follows_read" ON "public"."mn_follows" FOR SELECT TO "anon", "mnweb" USING (true);



ALTER TABLE "public"."history" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "lab_permanent_account" ON "public"."mn_activity" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "lab_permanent_account" ON "public"."mn_apps" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "lab_permanent_account" ON "public"."mn_comments" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "lab_permanent_account" ON "public"."mn_follows" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "lab_permanent_account" ON "public"."mn_profiles" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "lab_permanent_account" ON "public"."mn_reports" AS RESTRICTIVE TO "mnweb" USING ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text")) WITH CHECK ((( SELECT ("auth"."jwt"() ->> 'is_anonymous'::"text")) IS DISTINCT FROM 'true'::"text"));



CREATE POLICY "media_read" ON "public"."mn_media" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "media_upload" ON "public"."mn_media" FOR INSERT TO "mnweb" WITH CHECK (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



ALTER TABLE "public"."mn_activity" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mn_apps" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "mn_bot_bot_prompts_sel" ON "public"."bot_prompts" FOR SELECT TO "mn_bot" USING (true);



CREATE POLICY "mn_bot_history_ins" ON "public"."history" FOR INSERT TO "mn_bot" WITH CHECK (true);



CREATE POLICY "mn_bot_history_sel" ON "public"."history" FOR SELECT TO "mn_bot" USING (true);



CREATE POLICY "mn_bot_history_upd" ON "public"."history" FOR UPDATE TO "mn_bot" USING (true) WITH CHECK (true);



CREATE POLICY "mn_bot_user_tracks_ins" ON "public"."user_tracks" FOR INSERT TO "mn_bot" WITH CHECK (true);



CREATE POLICY "mn_bot_user_tracks_sel" ON "public"."user_tracks" FOR SELECT TO "mn_bot" USING (true);



CREATE POLICY "mn_bot_user_tracks_upd" ON "public"."user_tracks" FOR UPDATE TO "mn_bot" USING (true) WITH CHECK (true);



CREATE POLICY "mn_bot_wrap_guilds_del" ON "public"."wrap_guilds" FOR DELETE TO "mn_bot" USING (true);



CREATE POLICY "mn_bot_wrap_guilds_ins" ON "public"."wrap_guilds" FOR INSERT TO "mn_bot" WITH CHECK (true);



CREATE POLICY "mn_bot_wrap_guilds_sel" ON "public"."wrap_guilds" FOR SELECT TO "mn_bot" USING (true);



CREATE POLICY "mn_bot_wrap_guilds_upd" ON "public"."wrap_guilds" FOR UPDATE TO "mn_bot" USING (true) WITH CHECK (true);



ALTER TABLE "public"."mn_comments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mn_follows" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mn_media" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mn_profiles" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mn_reports" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "mnweb_bio_corrections" ON "public"."artist_bio_corrections" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_close_interview_sessions" ON "public"."artist_interview_sessions" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_create_interview_evidence" ON "public"."artist_interview_question_evidence" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_create_interview_sessions" ON "public"."artist_interview_sessions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_delete_aiprompts" ON "public"."aiprompts" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_bio_versions" ON "public"."artist_bio_versions" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_claims" ON "public"."artist_claims" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_doc_corrections" ON "public"."artist_doc_corrections" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_docs" ON "public"."artist_docs" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_interview_answers" ON "public"."artist_interview_answers" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_mapping_exclusions" ON "public"."artist_mapping_exclusions" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_onboarding_steps" ON "public"."artist_onboarding_steps" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_question_answers" ON "public"."artist_question_answers" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_question_requests" ON "public"."artist_question_requests" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_research_candidates" ON "public"."artist_research_candidates" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_research_jobs" ON "public"."artist_research_jobs" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_social_credits" ON "public"."artist_social_credits" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_social_posts" ON "public"."artist_social_posts" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_social_profiles" ON "public"."artist_social_profiles" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_social_refreshes" ON "public"."artist_social_refreshes" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artist_vault_sources" ON "public"."artist_vault_sources" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_artists" ON "public"."artists" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_featured" ON "public"."featured" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_oauth_grants" ON "public"."oauth_grants" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_oauth_tokens" ON "public"."oauth_tokens" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_question_planning_admissions" ON "public"."question_planning_admissions" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_source_units" ON "public"."source_units" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_stories" ON "public"."stories" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_ugcresearch" ON "public"."ugcresearch" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_urlmap" ON "public"."urlmap" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_delete_users" ON "public"."users" FOR DELETE TO "mnweb" USING (true);



CREATE POLICY "mnweb_directory_preparations" ON "public"."artist_directory_preparations" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_insert_aiprompts" ON "public"."aiprompts" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_api_requests" ON "public"."api_requests" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_activity" ON "public"."artist_activity_events" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_bio_versions" ON "public"."artist_bio_versions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_claims" ON "public"."artist_claims" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_doc_corrections" ON "public"."artist_doc_corrections" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_docs" ON "public"."artist_docs" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_id_mappings" ON "public"."artist_id_mappings" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_interview_answer_versions" ON "public"."artist_interview_answer_versions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_interview_answers" ON "public"."artist_interview_answers" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_interview_boundaries" ON "public"."artist_interview_boundaries" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_latest_provider_snapshots" ON "public"."artist_latest_provider_snapshots" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_mapping_exclusions" ON "public"."artist_mapping_exclusions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_onboarding_steps" ON "public"."artist_onboarding_steps" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_question_answers" ON "public"."artist_question_answers" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_question_requests" ON "public"."artist_question_requests" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_research_candidates" ON "public"."artist_research_candidates" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_research_evidence" ON "public"."artist_research_evidence" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_research_jobs" ON "public"."artist_research_jobs" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_self_edits" ON "public"."artist_self_edits" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_social_credits" ON "public"."artist_social_credits" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_social_post_versions" ON "public"."artist_social_post_versions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_social_posts" ON "public"."artist_social_posts" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_social_profiles" ON "public"."artist_social_profiles" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_social_refreshes" ON "public"."artist_social_refreshes" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_vault_source_versions" ON "public"."artist_vault_source_versions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artist_vault_sources" ON "public"."artist_vault_sources" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_artists" ON "public"."artists" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_featured" ON "public"."featured" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_oauth_clients" ON "public"."oauth_clients" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_oauth_grants" ON "public"."oauth_grants" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_oauth_tokens" ON "public"."oauth_tokens" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_provider_request_cooldowns" ON "public"."provider_request_cooldowns" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_question_planning_admissions" ON "public"."question_planning_admissions" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_source_units" ON "public"."source_units" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_stories" ON "public"."stories" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_ugcresearch" ON "public"."ugcresearch" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_urlmap" ON "public"."urlmap" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_insert_users" ON "public"."users" FOR INSERT TO "mnweb" WITH CHECK (true);



CREATE POLICY "mnweb_onboarding_interview_plans" ON "public"."artist_onboarding_interview_plans" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_read_interview_evidence" ON "public"."artist_interview_question_evidence" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_read_interview_sessions" ON "public"."artist_interview_sessions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_reassign_artist_self_edits" ON "public"."artist_self_edits" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_retract_artist_interview_boundaries" ON "public"."artist_interview_boundaries" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_select_account_merges" ON "public"."account_merge_events" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_aiprompts" ON "public"."aiprompts" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_api_requests" ON "public"."api_requests" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_activity" ON "public"."artist_activity_events" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_bio_versions" ON "public"."artist_bio_versions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_claims" ON "public"."artist_claims" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_doc_corrections" ON "public"."artist_doc_corrections" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_docs" ON "public"."artist_docs" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_id_mappings" ON "public"."artist_id_mappings" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_interview_answer_versions" ON "public"."artist_interview_answer_versions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_interview_answers" ON "public"."artist_interview_answers" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_interview_boundaries" ON "public"."artist_interview_boundaries" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_latest_provider_snapshots" ON "public"."artist_latest_provider_snapshots" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_mapping_exclusions" ON "public"."artist_mapping_exclusions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_onboarding_steps" ON "public"."artist_onboarding_steps" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_question_answers" ON "public"."artist_question_answers" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_question_requests" ON "public"."artist_question_requests" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_research_candidates" ON "public"."artist_research_candidates" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_research_evidence" ON "public"."artist_research_evidence" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_research_jobs" ON "public"."artist_research_jobs" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_self_edits" ON "public"."artist_self_edits" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_social_credits" ON "public"."artist_social_credits" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_social_post_versions" ON "public"."artist_social_post_versions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_social_posts" ON "public"."artist_social_posts" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_social_profiles" ON "public"."artist_social_profiles" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_social_refreshes" ON "public"."artist_social_refreshes" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_vault_source_versions" ON "public"."artist_vault_source_versions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artist_vault_sources" ON "public"."artist_vault_sources" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_artists" ON "public"."artists" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_featured" ON "public"."featured" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_oauth_clients" ON "public"."oauth_clients" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_oauth_grants" ON "public"."oauth_grants" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_oauth_tokens" ON "public"."oauth_tokens" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_provider_request_cooldowns" ON "public"."provider_request_cooldowns" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_question_planning_admissions" ON "public"."question_planning_admissions" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_source_units" ON "public"."source_units" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_stories" ON "public"."stories" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_ugcresearch" ON "public"."ugcresearch" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_urlmap" ON "public"."urlmap" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_select_users" ON "public"."users" FOR SELECT TO "mnweb" USING (true);



CREATE POLICY "mnweb_source_assessments" ON "public"."artist_source_assessments" TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_aiprompts" ON "public"."aiprompts" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_bio_versions" ON "public"."artist_bio_versions" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_claims" ON "public"."artist_claims" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_doc_corrections" ON "public"."artist_doc_corrections" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_docs" ON "public"."artist_docs" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_id_mappings" ON "public"."artist_id_mappings" FOR UPDATE TO "mnweb" USING (true);



CREATE POLICY "mnweb_update_artist_interview_answers" ON "public"."artist_interview_answers" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_latest_provider_snapshots" ON "public"."artist_latest_provider_snapshots" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_mapping_exclusions" ON "public"."artist_mapping_exclusions" FOR UPDATE TO "mnweb" USING (true);



CREATE POLICY "mnweb_update_artist_question_answers" ON "public"."artist_question_answers" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_question_requests" ON "public"."artist_question_requests" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_research_candidates" ON "public"."artist_research_candidates" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_research_jobs" ON "public"."artist_research_jobs" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_social_credits" ON "public"."artist_social_credits" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_social_posts" ON "public"."artist_social_posts" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_social_profiles" ON "public"."artist_social_profiles" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_social_refreshes" ON "public"."artist_social_refreshes" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artist_vault_sources" ON "public"."artist_vault_sources" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_artists" ON "public"."artists" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_featured" ON "public"."featured" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_oauth_grants" ON "public"."oauth_grants" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_oauth_tokens" ON "public"."oauth_tokens" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_provider_request_cooldowns" ON "public"."provider_request_cooldowns" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_source_units" ON "public"."source_units" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_stories" ON "public"."stories" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_ugcresearch" ON "public"."ugcresearch" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_urlmap" ON "public"."urlmap" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



CREATE POLICY "mnweb_update_users" ON "public"."users" FOR UPDATE TO "mnweb" USING (true) WITH CHECK (true);



ALTER TABLE "public"."oauth_clients" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."oauth_grants" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."oauth_tokens" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "profiles_create" ON "public"."mn_profiles" FOR INSERT TO "mnweb" WITH CHECK (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



CREATE POLICY "profiles_edit" ON "public"."mn_profiles" FOR UPDATE TO "mnweb" USING (("user_id" = ( SELECT "auth"."uid"() AS "uid"))) WITH CHECK (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



CREATE POLICY "profiles_read" ON "public"."mn_profiles" FOR SELECT TO "anon", "mnweb" USING (true);



ALTER TABLE "public"."provider_request_cooldowns" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."question_planning_admissions" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "reports_create" ON "public"."mn_reports" FOR INSERT TO "mnweb" WITH CHECK ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("status" = 'open'::"text") AND ((("target_type" = 'app'::"text") AND (EXISTS ( SELECT 1
   FROM "public"."mn_apps"
  WHERE (("mn_apps"."id" = "mn_reports"."target") AND ("mn_apps"."status" = 'published'::"text"))))) OR (("target_type" = 'comment'::"text") AND (EXISTS ( SELECT 1
   FROM "public"."mn_comments"
  WHERE ((("mn_comments"."id")::"text" = "mn_reports"."target") AND ("mn_comments"."status" = 'visible'::"text"))))))));



CREATE POLICY "reports_edit" ON "public"."mn_reports" FOR UPDATE TO "mnweb" USING (( SELECT "mn_private"."is_moderator"() AS "is_moderator")) WITH CHECK (( SELECT "mn_private"."is_moderator"() AS "is_moderator"));



CREATE POLICY "reports_read" ON "public"."mn_reports" FOR SELECT TO "mnweb" USING ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) OR ( SELECT "mn_private"."is_moderator"() AS "is_moderator")));



ALTER TABLE "public"."source_units" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stories" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."ugcresearch" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."urlmap" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_tracks" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."users" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."wrap_guilds" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";


GRANT USAGE ON SCHEMA "mn_private" TO "authenticated";
GRANT USAGE ON SCHEMA "mn_private" TO "anon";
GRANT USAGE ON SCHEMA "mn_private" TO "mnweb";



GRANT USAGE ON SCHEMA "musicnerd_private" TO "mnweb";






GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";
GRANT USAGE ON SCHEMA "public" TO "webmapdata_editor";
GRANT USAGE ON SCHEMA "public" TO "mnweb";
GRANT USAGE ON SCHEMA "public" TO "mn_bot";



GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "service_role";






















































































































































REVOKE ALL ON FUNCTION "mn_private"."account_display_name"("value" "text") FROM PUBLIC;



REVOKE ALL ON FUNCTION "mn_private"."consume_legacy_bio_publication"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "mn_private"."is_moderator"() FROM PUBLIC;
GRANT ALL ON FUNCTION "mn_private"."is_moderator"() TO "authenticated";
GRANT ALL ON FUNCTION "mn_private"."is_moderator"() TO "anon";
GRANT ALL ON FUNCTION "mn_private"."is_moderator"() TO "mnweb";



REVOKE ALL ON FUNCTION "mn_private"."is_public_creator_avatar"("object_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "mn_private"."is_public_creator_avatar"("object_name" "text") TO "anon";
GRANT ALL ON FUNCTION "mn_private"."is_public_creator_avatar"("object_name" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "mn_private"."is_publisher"() FROM PUBLIC;
GRANT ALL ON FUNCTION "mn_private"."is_publisher"() TO "mnweb";



REVOKE ALL ON FUNCTION "mn_private"."lock_lore_activity_events"("p_artist_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "mn_private"."lock_lore_activity_events"("p_artist_id" "uuid") TO "mnweb";



REVOKE ALL ON FUNCTION "mn_private"."publish_protocol"("publishing_key" "text", "protocol" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "mn_private"."publish_protocol"("publishing_key" "text", "protocol" "jsonb") TO "anon";



REVOKE ALL ON FUNCTION "mn_private"."require_about_writer_version"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "mn_private"."sync_account_name"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "mn_private"."use_account_name"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "musicnerd_private"."catalog_link_was_disconnected"("p_artist_id" "uuid", "p_platform" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "musicnerd_private"."catalog_link_was_disconnected"("p_artist_id" "uuid", "p_platform" "text") TO "mnweb";



REVOKE ALL ON FUNCTION "musicnerd_private"."disconnect_catalog_link"("p_artist_id" "uuid", "p_platform" "text", "p_expected_value" "text", "p_expected_mapping" "jsonb", "p_actor_user_id" "uuid", "p_expected_claim_id" "uuid", "p_authorization" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "musicnerd_private"."disconnect_catalog_link"("p_artist_id" "uuid", "p_platform" "text", "p_expected_value" "text", "p_expected_mapping" "jsonb", "p_actor_user_id" "uuid", "p_expected_claim_id" "uuid", "p_authorization" "text") TO "mnweb";



REVOKE ALL ON FUNCTION "musicnerd_private"."lock_catalog_exclusion_artist"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "musicnerd_private"."queue_catalog_counterpart"("p_artist_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "musicnerd_private"."queue_catalog_counterpart"("p_artist_id" "uuid") TO "mnweb";



REVOKE ALL ON FUNCTION "musicnerd_private"."queue_catalog_counterpart_after_write"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "musicnerd_private"."validate_catalog_identity_write"() FROM PUBLIC;


















GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."daitch_mokotoff"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."daitch_mokotoff"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."daitch_mokotoff"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."daitch_mokotoff"("text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."delete_research_evidence_units"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_research_evidence_units"() TO "service_role";
GRANT ALL ON FUNCTION "public"."delete_research_evidence_units"() TO "mnweb";



REVOKE ALL ON FUNCTION "public"."delete_social_post_units"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_social_post_units"() TO "service_role";
GRANT ALL ON FUNCTION "public"."delete_social_post_units"() TO "mnweb";



REVOKE ALL ON FUNCTION "public"."delete_vault_source_units"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_vault_source_units"() TO "service_role";
GRANT ALL ON FUNCTION "public"."delete_vault_source_units"() TO "mnweb";



GRANT ALL ON FUNCTION "public"."difference"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."difference"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."difference"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."difference"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."dmetaphone"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."dmetaphone"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."dmetaphone"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."dmetaphone"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."dmetaphone_alt"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."dmetaphone_alt"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."dmetaphone_alt"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."dmetaphone_alt"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "postgres";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "anon";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "authenticated";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "postgres";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "anon";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "authenticated";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "service_role";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_posts" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_posts" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_posts" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_social_posts" TO "mnweb";



REVOKE ALL ON FUNCTION "public"."knowledge_social_post_snapshot"("r" "public"."artist_social_posts") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."knowledge_social_post_snapshot"("r" "public"."artist_social_posts") TO "service_role";
GRANT ALL ON FUNCTION "public"."knowledge_social_post_snapshot"("r" "public"."artist_social_posts") TO "mnweb";



REVOKE ALL ON FUNCTION "public"."knowledge_source_fingerprint"("snapshot" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."knowledge_source_fingerprint"("snapshot" "jsonb") TO "service_role";
GRANT ALL ON FUNCTION "public"."knowledge_source_fingerprint"("snapshot" "jsonb") TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_vault_sources" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_vault_sources" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_vault_sources" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_vault_sources" TO "mnweb";



REVOKE ALL ON FUNCTION "public"."knowledge_vault_source_snapshot"("r" "public"."artist_vault_sources") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."knowledge_vault_source_snapshot"("r" "public"."artist_vault_sources") TO "service_role";
GRANT ALL ON FUNCTION "public"."knowledge_vault_source_snapshot"("r" "public"."artist_vault_sources") TO "mnweb";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text", integer, integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text", integer, integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text", integer, integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."levenshtein"("text", "text", integer, integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer, integer, integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer, integer, integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer, integer, integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."levenshtein_less_equal"("text", "text", integer, integer, integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."metaphone"("text", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."metaphone"("text", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."metaphone"("text", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."metaphone"("text", integer) TO "service_role";



REVOKE ALL ON FUNCTION "public"."mn_is_moderator"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."mn_is_moderator"() TO "anon";
GRANT ALL ON FUNCTION "public"."mn_is_moderator"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."mn_is_moderator"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."mn_publish_protocol"("publishing_key" "text", "protocol" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."mn_publish_protocol"("publishing_key" "text", "protocol" "jsonb") TO "service_role";
GRANT ALL ON FUNCTION "public"."mn_publish_protocol"("publishing_key" "text", "protocol" "jsonb") TO "anon";



GRANT ALL ON FUNCTION "public"."notify_wrap_guilds_changed"() TO "anon";
GRANT ALL ON FUNCTION "public"."notify_wrap_guilds_changed"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."notify_wrap_guilds_changed"() TO "service_role";



GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect_all"() TO "postgres";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect_all"() TO "anon";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect_all"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."postgres_fdw_disconnect_all"() TO "service_role";



GRANT ALL ON FUNCTION "public"."postgres_fdw_get_connections"(OUT "server_name" "text", OUT "valid" boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."postgres_fdw_get_connections"(OUT "server_name" "text", OUT "valid" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."postgres_fdw_get_connections"(OUT "server_name" "text", OUT "valid" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."postgres_fdw_get_connections"(OUT "server_name" "text", OUT "valid" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."postgres_fdw_handler"() TO "postgres";
GRANT ALL ON FUNCTION "public"."postgres_fdw_handler"() TO "anon";
GRANT ALL ON FUNCTION "public"."postgres_fdw_handler"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."postgres_fdw_handler"() TO "service_role";



GRANT ALL ON FUNCTION "public"."postgres_fdw_validator"("text"[], "oid") TO "postgres";
GRANT ALL ON FUNCTION "public"."postgres_fdw_validator"("text"[], "oid") TO "anon";
GRANT ALL ON FUNCTION "public"."postgres_fdw_validator"("text"[], "oid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."postgres_fdw_validator"("text"[], "oid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."retain_social_post_version"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."retain_social_post_version"() TO "service_role";
GRANT ALL ON FUNCTION "public"."retain_social_post_version"() TO "mnweb";



REVOKE ALL ON FUNCTION "public"."retain_vault_source_version"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."retain_vault_source_version"() TO "service_role";
GRANT ALL ON FUNCTION "public"."retain_vault_source_version"() TO "mnweb";



GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "postgres";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "anon";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "service_role";



GRANT ALL ON FUNCTION "public"."show_limit"() TO "postgres";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "anon";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "service_role";



GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."soundex"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."soundex"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."soundex"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."soundex"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."text_soundex"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."text_soundex"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."text_soundex"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."text_soundex"("text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."transfer_account_activity"("source_user" "uuid", "target_user" "uuid", "expected_privy_id" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."transfer_account_activity"("source_user" "uuid", "target_user" "uuid", "expected_privy_id" "text") TO "service_role";
GRANT ALL ON FUNCTION "public"."transfer_account_activity"("source_user" "uuid", "target_user" "uuid", "expected_privy_id" "text") TO "mnweb";



GRANT ALL ON FUNCTION "public"."unaccent"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."unaccent"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."unaccent"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."unaccent"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."unaccent"("regdictionary", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."unaccent"("regdictionary", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."unaccent"("regdictionary", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."unaccent"("regdictionary", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."unaccent_init"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."unaccent_init"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."unaccent_init"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."unaccent_init"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."unaccent_lexize"("internal", "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."unaccent_lexize"("internal", "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."unaccent_lexize"("internal", "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."unaccent_lexize"("internal", "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_updated_at_column"() TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "service_role";












GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "service_role";









GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "mn_private"."artist_bio_provenance" TO "mnweb";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "mn_private"."artist_bio_version_provenance" TO "mnweb";



GRANT SELECT ON TABLE "mn_private"."legacy_bio_publications" TO "mnweb";



GRANT SELECT,INSERT ON TABLE "mn_private"."public_url_receipts" TO "mnweb";












GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."account_merge_events" TO "service_role";
GRANT SELECT ON TABLE "public"."account_merge_events" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."aiprompts" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."aiprompts" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."aiprompts" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."aiprompts" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."api_requests" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."api_requests" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_activity_events" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_activity_events" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_bio_corrections" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_bio_corrections" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_bio_versions" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_bio_versions" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_bio_versions" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_bio_versions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_claims" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_claims" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_claims" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_claims" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_directory_preparations" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_directory_preparations" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_doc_corrections" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_doc_corrections" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_doc_corrections" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_doc_corrections" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_docs" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_docs" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_docs" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_docs" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_id_mappings" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_id_mappings" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_id_mappings" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_id_mappings" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_answer_versions" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_interview_answer_versions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_answers" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_answers" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_answers" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_interview_answers" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_boundaries" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_interview_boundaries" TO "mnweb";



GRANT UPDATE("retracted_at") ON TABLE "public"."artist_interview_boundaries" TO "mnweb";



GRANT UPDATE("retracted_by") ON TABLE "public"."artist_interview_boundaries" TO "mnweb";



GRANT UPDATE("retraction_activity_id") ON TABLE "public"."artist_interview_boundaries" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_question_evidence" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_interview_question_evidence" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_interview_sessions" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_interview_sessions" TO "mnweb";



GRANT UPDATE("state") ON TABLE "public"."artist_interview_sessions" TO "mnweb";



GRANT UPDATE("closed_at") ON TABLE "public"."artist_interview_sessions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_latest_provider_snapshots" TO "service_role";
GRANT SELECT,INSERT,UPDATE ON TABLE "public"."artist_latest_provider_snapshots" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_mapping_exclusions" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_mapping_exclusions" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_mapping_exclusions" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_mapping_exclusions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_onboarding_interview_plans" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_onboarding_interview_plans" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_onboarding_steps" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_onboarding_steps" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_onboarding_steps" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_onboarding_steps" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_question_answers" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_question_answers" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_question_requests" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_question_requests" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_research_candidates" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_research_candidates" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_research_evidence" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_research_evidence" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_research_jobs" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_research_jobs" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_research_jobs" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_research_jobs" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_self_edits" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_self_edits" TO "mnweb";



GRANT UPDATE("user_id") ON TABLE "public"."artist_self_edits" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_credits" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_credits" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_credits" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_social_credits" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_post_versions" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_social_post_versions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_profiles" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_profiles" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_profiles" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_social_profiles" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_social_refreshes" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_social_refreshes" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_source_assessments" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artist_source_assessments" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artist_vault_source_versions" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."artist_vault_source_versions" TO "mnweb";



GRANT INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artists" TO "anon";
GRANT INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artists" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."artists" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."artists" TO "mnweb";



GRANT UPDATE("webmapdata") ON TABLE "public"."artists" TO "webmapdata_editor";



GRANT SELECT("header_image_position"),UPDATE("header_image_position") ON TABLE "public"."artists" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."bot_prompts" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."bot_prompts" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."bot_prompts" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."bot_prompts" TO "mnweb";
GRANT SELECT ON TABLE "public"."bot_prompts" TO "mn_bot";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."featured" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."featured" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."featured" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."featured" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."history" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."history" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."history" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."history" TO "mnweb";
GRANT SELECT,INSERT,UPDATE ON TABLE "public"."history" TO "mn_bot";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_activity" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_activity" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_activity" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_apps" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_apps" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_apps" TO "anon";
GRANT SELECT ON TABLE "public"."mn_apps" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_comments" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_comments" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_comments" TO "anon";
GRANT SELECT ON TABLE "public"."mn_comments" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_follows" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_follows" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_follows" TO "anon";
GRANT SELECT ON TABLE "public"."mn_follows" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_media" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_media" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_profiles" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_profiles" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_profiles" TO "anon";
GRANT SELECT ON TABLE "public"."mn_profiles" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."mn_reports" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."mn_reports" TO "mnweb";
GRANT SELECT ON TABLE "public"."mn_reports" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."oauth_clients" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."oauth_clients" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."oauth_grants" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."oauth_grants" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."oauth_tokens" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."oauth_tokens" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."provider_request_cooldowns" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."provider_request_cooldowns" TO "mnweb";



GRANT SELECT,INSERT,DELETE ON TABLE "public"."question_planning_admissions" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."source_units" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."source_units" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."stories" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."stories" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."ugcresearch" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."ugcresearch" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."ugcresearch" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."ugcresearch" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."urlmap" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."urlmap" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."urlmap" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."urlmap" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."user_tracks" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."user_tracks" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."user_tracks" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."user_tracks" TO "mnweb";
GRANT SELECT,INSERT,UPDATE ON TABLE "public"."user_tracks" TO "mn_bot";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."users" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."users" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."users" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."users" TO "mnweb";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."wrap_guilds" TO "anon";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."wrap_guilds" TO "authenticated";
GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLE "public"."wrap_guilds" TO "service_role";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."wrap_guilds" TO "mnweb";
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "public"."wrap_guilds" TO "mn_bot";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "service_role";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT USAGE ON SEQUENCES TO "mnweb";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,UPDATE ON TABLES TO "service_role";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO "mnweb";































