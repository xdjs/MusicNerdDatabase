-- Proof migration for xdjs/MusicNerdWeb#1756: shows that one merge to main applies new
-- migrations to both production and staging through Supabase's GitHub integration.
-- Comments are not part of the Drizzle schema, so MusicNerdWeb and MusicNerdAPI need no change.
comment on table public.urlmap is 'Link platforms Music Nerd recognises: one row per site, with how to match and build its URLs.';
