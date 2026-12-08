-- Each answer cases.sql wrote must equal the committed one in expected/,
-- byte for byte; else the action fails naming the case and the first line
-- where they differ (answer_difference, compare.sql). A case is added here, in
-- cases.sql and in the BUCK list `_WINDOW_ANSWER_CASES` together.
CREATE TABLE answers (name VARCHAR, got VARCHAR, want VARCHAR);
INSERT INTO answers SELECT 'cumsum_by_user', (SELECT content FROM read_text('cumsum_by_user.tsv')), (SELECT content FROM read_text('expected/cumsum_by_user.tsv'));
INSERT INTO answers SELECT 'diff_ts', (SELECT content FROM read_text('diff_ts.tsv')), (SELECT content FROM read_text('expected/diff_ts.tsv'));
INSERT INTO answers SELECT 'diff_ts_by_user', (SELECT content FROM read_text('diff_ts_by_user.tsv')), (SELECT content FROM read_text('expected/diff_ts_by_user.tsv'));
INSERT INTO answers SELECT 'empty_events', (SELECT content FROM read_text('empty_events.tsv')), (SELECT content FROM read_text('expected/empty_events.tsv'));
INSERT INTO answers SELECT 'next_kept_start', (SELECT content FROM read_text('next_kept_start.tsv')), (SELECT content FROM read_text('expected/next_kept_start.tsv'));
INSERT INTO answers SELECT 'rank_bottom', (SELECT content FROM read_text('rank_bottom.tsv')), (SELECT content FROM read_text('expected/rank_bottom.tsv'));
INSERT INTO answers SELECT 'rank_by_group', (SELECT content FROM read_text('rank_by_group.tsv')), (SELECT content FROM read_text('expected/rank_by_group.tsv'));
INSERT INTO answers SELECT 'rank_by_group_desc_bottom', (SELECT content FROM read_text('rank_by_group_desc_bottom.tsv')), (SELECT content FROM read_text('expected/rank_by_group_desc_bottom.tsv'));
INSERT INTO answers SELECT 'rank_desc', (SELECT content FROM read_text('rank_desc.tsv')), (SELECT content FROM read_text('expected/rank_desc.tsv'));
INSERT INTO answers SELECT 'rank_empty', (SELECT content FROM read_text('rank_empty.tsv')), (SELECT content FROM read_text('expected/rank_empty.tsv'));
INSERT INTO answers SELECT 'rank_keep', (SELECT content FROM read_text('rank_keep.tsv')), (SELECT content FROM read_text('expected/rank_keep.tsv'));
INSERT INTO answers SELECT 'rank_top', (SELECT content FROM read_text('rank_top.tsv')), (SELECT content FROM read_text('expected/rank_top.tsv'));
INSERT INTO answers SELECT 'sessions', (SELECT content FROM read_text('sessions.tsv')), (SELECT content FROM read_text('expected/sessions.tsv'));
INSERT INTO answers SELECT 'shift_int_by_user', (SELECT content FROM read_text('shift_int_by_user.tsv')), (SELECT content FROM read_text('expected/shift_int_by_user.tsv'));
INSERT INTO answers SELECT 'shift_ts', (SELECT content FROM read_text('shift_ts.tsv')), (SELECT content FROM read_text('expected/shift_ts.tsv'));
INSERT INTO answers SELECT 'shift_ts_by_user', (SELECT content FROM read_text('shift_ts_by_user.tsv')), (SELECT content FROM read_text('expected/shift_ts_by_user.tsv'));
SELECT error(name || ': the answer differs from expected/' || name || '.tsv at line ' || d)
FROM (SELECT name, answer_difference(got, want) AS d FROM answers) WHERE d IS NOT NULL;
