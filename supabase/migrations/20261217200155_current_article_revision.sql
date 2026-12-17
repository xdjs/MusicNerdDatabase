-- The latest verified edition can also be a return to an earlier article.
-- Order by fetch date alone cannot select the right edition in that case.
set local lock_timeout = '5s';
alter table mn_private.article_queue
  add column current_digest text,
  add constraint article_queue_current_edition
    foreign key (id,current_digest) references mn_private.article_editions(queue_id,digest)
    on delete set null (current_digest);
