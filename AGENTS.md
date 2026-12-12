# MusicNerdDatabase — Agent Guide

Every migration for the Music Nerd database (Supabase Postgres). Tracking issue: [xdjs/MusicNerdWeb#1756](https://github.com/xdjs/MusicNerdWeb/issues/1756). Issues for every Music Nerd repository live in [xdjs/MusicNerdWeb](https://github.com/xdjs/MusicNerdWeb/issues); link PRs by full ref.

## How a change reaches the database

1. Add a migration in a PR to `main`.
2. Supabase's GitHub integration creates a **preview branch** for the PR: an empty database that replays every file in `supabase/migrations/`, then reports the `Supabase Preview` check. A failing check blocks the merge. Verify the change on the preview branch and say what you checked on the PR.
3. **Merging is the production apply.** Once Deploy to production is on, Supabase runs the new migrations on production in filename order. Approving the merge approves the apply. Until it is on, merges change nothing live.

Production's history (`supabase_migrations.schema_migrations`) starts from one **baseline** migration: the live schema on the day this repository was adopted, marked applied without being run. Earlier history is MusicNerdWeb's `drizzle/` folder in its Git history; it is not replayed.

## Rules for a migration

1. **Add a new file; never edit a merged one.** `supabase migration new <name>` names it `<timestamp>_<name>.sql`. Timestamps don't collide between parallel PRs the way Drizzle's numbers did.
2. **One transaction per file.** `CREATE INDEX CONCURRENTLY` and similar statements fail.
3. **Logins are not created here.** Per-environment login users (`mnweb`, the API's login) are created outside migrations. A migration that grants to one checks it exists first: preview branches don't have them.
4. **Grant explicitly and keep RLS on.** Write the grants and policies a new table needs.
5. **Schema and access only.** No production data, and nothing that only works on one environment.
6. **Update the Drizzle schema in the same change.** MusicNerdWeb (`src/server/db/schema.ts`) and MusicNerdAPI (`lib/db/schema.ts`) query through Drizzle; open their PRs alongside, and merge this one first.

## Layout

| Path | What lives there |
| --- | --- |
| `supabase/migrations/` | Migrations, run in filename order |
| `supabase/config.jsonc` | Supabase CLI and preview-branch configuration |
| `.github/workflows/baseline.yml`, `scripts/*.sh` | One-time: pull the live schema as the baseline migration, strip links to other databases, refuse to push a credential. Removed after the baseline lands |

## Working locally (optional)

Not required: the preview branch is the check. With the [Supabase CLI](https://supabase.com/docs/guides/local-development) and Docker, `supabase start` then `supabase db reset` replays every migration.

## Git

- Branch from `main` (`<contributor>/<slug>`), open a **draft** PR, mark it ready only when its developer says it's good to merge, squash merge. Conventional commits.
- **This repository is public.** No secrets, tokens, email addresses, database refs or connection strings. Env-var and secret names only (`SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF`).
