// The package's declarations hold no SQL entry (node/BUCK, :types_test, checks
// this file with the pinned tsc under strict): each line under a
// `@ts-expect-error` names a SQL call the package no longer has, and must fail
// to type-check.

import * as komira from "@komira-ai/komira";

export async function noSql(s: komira.Session): Promise<void> {
  // @ts-expect-error: the package has no sql().
  await komira.sql("SELECT 1");
  // @ts-expect-error: the package has no registerParquet().
  await komira.registerParquet("t", "t.parquet");
  // @ts-expect-error: a Session takes no SQL text.
  await s.sql("SELECT 1");
  // @ts-expect-error: a Session registers no table for SQL.
  await s.registerParquet("t", "t.parquet");
  // @ts-expect-error: a Session registers no table for SQL.
  await s.registerCsv("t", "t.csv");
  // @ts-expect-error: a Session registers no table for SQL.
  await s.registerNdjson("t", "t.ndjson");
  // @ts-expect-error: a Session binds no source for SQL.
  await s.addSqlBinding("t", komira.files("t.parquet"));
}
