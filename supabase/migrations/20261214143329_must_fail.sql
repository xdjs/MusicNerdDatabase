-- TEST ONLY, never merge: must fail its preview to prove the required check blocks the merge (xdjs/MusicNerdWeb#1756).
alter table public.this_table_does_not_exist add column x int;
