-- Proof migration for xdjs/MusicNerdWeb#1756: a harmless change that shows a PR's
-- preview replays the baseline plus a new migration. Comments are not part of the
-- Drizzle schema, so MusicNerdWeb and MusicNerdAPI need no change.
comment on table public.artists is 'Music Nerd artists: one row per artist, with their links and profile.';
