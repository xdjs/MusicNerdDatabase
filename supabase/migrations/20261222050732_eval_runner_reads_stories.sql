-- Eval runner can read stories (xdjs/MusicNerdWeb#1724): access only, no schema change.
-- MusicNerdAPI's Evals workflow connects to staging as eval_runner. That login was made by hand
-- on staging before the stories tables existed, so it reads artists, sources and research jobs
-- but not stories. The stories-handoff suite replays a song's research, which reads what is
-- already told (stories, story_artists). Read only: it never writes a story.
-- eval_runner exists on staging only. Where the role is missing (production, preview branches)
-- this does nothing.
do $$
begin
  if exists (select from pg_roles where rolname = 'eval_runner') then
    grant select on public.stories, public.story_artists to eval_runner;
  end if;
end
$$;
