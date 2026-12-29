// komira: lazy frames in the shape of nodejs-polars and SQL over local files and object stores,
// with libkomira, the komira query engine, in process (docs/design/typescript_package.md).
//
// This is the package's one entry. Its public names are exactly the ones
// exported here; every other module is private. Importing it loads nothing:
// the first Session, registerParquet, sql or abiVersion loads libkomira from
// the platform package npm installed beside it.

import { call, load } from "./native.ts";

export { coalesce, concatString, date, when } from "./conditional.ts";
export type { BranchValue, ConcatStringOptions, Then, When } from "./conditional.ts";
export {
  AMBIENT,
  ANONYMOUS,
  AwsKeys,
  AwsProfile,
  AzureKey,
  AzureSas,
  GcpServiceAccount,
  GcpToken,
} from "./credentials.ts";
export type {
  AwsKeysOptions,
  AwsProfileOptions,
  AzureKeyOptions,
  AzureSasOptions,
  Credential,
  GcpServiceAccountOptions,
  GcpTokenOptions,
} from "./credentials.ts";
export { DataType } from "./datatypes.ts";
export type { ExprDateTimeNameSpace } from "./dates.ts";
export { KomiraError, LibraryLoadError, UnsupportedCpuError, UnsupportedOperation } from "./errors.ts";
export type { KomiraErrorFields, Step } from "./errors.ts";
export { Expr, col, len, lit } from "./expr.ts";
export type { LiteralValue, OverOptions, RankMethod, RollingOptions } from "./expr.ts";
export { files } from "./files.ts";
export type { FileSource, FilesOptions } from "./files.ts";
export type { RoundMode } from "./functions.ts";
export { LazyDataFrame, LazyGroupBy, concat, scanCsv, scanNdjson, scanParquet } from "./frame.ts";
export type {
  CollectOptions,
  SortBy,
  SortOptions,
} from "./frame.ts";
export type { JoinOptions } from "./join.ts";
export type { ColumnSelection, ConcatOptions, UniqueKeep, UniqueOptions, UnpivotOptions } from "./reshape.ts";
export { Result } from "./result.ts";
export type { CloudOptions, ScanCsvOptions, ScanNdjsonOptions, ScanParquetOptions, ScanPath } from "./scan.ts";
export { Session, registerParquet, sql } from "./session.ts";
export type { CsvOptions, FilePath, SessionOptions } from "./session.ts";
export type { SinkCsvOptions, SinkNdJsonOptions, SinkParquetOptions } from "./sink.ts";
export type { ExprStringNameSpace, ParseOptions, ToDatetimeOptions } from "./text.ts";
export { version } from "./version.ts";

/**
 * The C ABI version of the loaded libkomira, `major * 1000 + minor` (1008 is
 * 1.8). Loads the library if no call has yet; throws LibraryLoadError when it
 * cannot.
 */
export function abiVersion(): number {
  const native = load();
  return call(() => native.addon.abiVersion());
}
