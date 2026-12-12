# MusicNerdDatabase

Every migration for the Music Nerd database: one repository, one order, one history, apart from every service. Tracking issue: [xdjs/MusicNerdWeb#1756](https://github.com/xdjs/MusicNerdWeb/issues/1756).

[MusicNerdWeb](https://github.com/xdjs/MusicNerdWeb) and [MusicNerdAPI](https://github.com/xdjs/MusicNerdAPI) query the database; they don't change its schema. A schema or access change is one PR here.

- **Every PR gets a Supabase preview database** that replays every migration from empty and reports a check on the PR.
- **Merging to `main` applies new migrations to production** (once Deploy to production is turned on; see the tracking issue).
- Nothing is applied by hand.

Rules, layout and how a change ships: [AGENTS.md](AGENTS.md).
