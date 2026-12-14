# MusicNerdDatabase — Agent Guide

Every migration for the Music Nerd database (Supabase Postgres). Tracking issue: [xdjs/MusicNerdWeb#1756](https://github.com/xdjs/MusicNerdWeb/issues/1756). Issues for every Music Nerd repository live in [xdjs/MusicNerdWeb](https://github.com/xdjs/MusicNerdWeb/issues); link PRs by full ref.

## How a change reaches the database

1. Add a migration in a PR to `main`.
2. Supabase's GitHub integration creates a **preview branch** for the PR: an empty database that replays every file in `supabase/migrations/`, then reports the `Supabase Preview` check. A failing check blocks the merge. Verify the change on the preview branch and say what you checked on the PR.
3. **Merging applies it to production and staging.** Both Supabase projects (production, and staging, which Vercel previews and `staging.musicnerd.net` use) are connected to this repository with Deploy to production on `main`. On each push to `main`, Supabase runs every migration a database's history doesn't have yet, in filename order. Approving the merge approves the apply. Only production creates PR preview branches; staging posts a `skipped` `Supabase Preview` run on PRs, which is expected.
4. **`main` requires the `Supabase Preview` check** (repository ruleset): changes arrive through a PR, and a failing preview blocks the merge.

Both databases' histories (`supabase_migrations.schema_migrations`) start from one **baseline** migration: the production schema on 2026-12-12, marked applied without being run. Earlier history is MusicNerdWeb's `drizzle/` folder in its Git history; it is not replayed. Each database's pre-baseline rows are kept in `supabase_migrations.schema_migrations_pre_baseline`.

## Rules for a migration

1. **Add a new file; never edit a merged one.** `supabase migration new <name>` names it `<timestamp>_<name>.sql`. Timestamps don't collide between parallel PRs the way Drizzle's numbers did.
2. **One transaction per file.** `CREATE INDEX CONCURRENTLY` and similar statements fail.
3. **Logins are not created here.** Per-environment login users (`mnweb`, the API's login) are created outside migrations. The baseline creates each role the schema names as a `nologin` guard when it's missing, so grants and policies to them also work on preview branches.
4. **Grant explicitly and keep RLS on.** Write the grants and policies a new table needs.
5. **Schema and access only.** No production data, and nothing that only works on one environment. If an object already exists on one database (made by hand before this repository), write the migration so it skips what exists (`if not exists`, guarded constraints, policies dropped and recreated) and say so in the file.
6. **Update the Drizzle schema alongside.** MusicNerdWeb (`src/server/db/schema.ts`) and MusicNerdAPI (`lib/db/schema.ts`) query through Drizzle (drizzle-orm only; Drizzle no longer makes migrations). Until those files are generated from this repository, open their PRs alongside and merge this one first.

## Layout

| Path | What lives there |
| --- | --- |
| `supabase/migrations/` | Migrations, run in filename order |
| `supabase/config.jsonc` | Supabase CLI and preview-branch configuration |

## Working locally (optional)

Not required: the preview branch is the check. With the [Supabase CLI](https://supabase.com/docs/guides/local-development) and Docker, `supabase start` then `supabase db reset` replays every migration.

## Git

- Branch from `main` (`<contributor>/<slug>`), open a **draft** PR, mark it ready only when its developer says it's good to merge, squash merge. Conventional commits.
- **This repository is public.** No secrets, tokens, email addresses, database refs or connection strings. Env-var and secret names only.
