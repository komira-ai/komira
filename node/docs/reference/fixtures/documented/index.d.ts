/** A table of rows. */
export declare class Frame {
  /** A frame of `rows`. */
  constructor(rows: readonly number[]);
  /** How many columns. */
  get width(): number;
  /** The first `n` rows; see {@link make}. */
  head(n?: number): Frame;
}
/** What a frame is made with. */
export interface FrameOptions {
  /** The name of the default column. */
  readonly column?: string;
}
/** A frame of `rows`. */
export declare function make(rows: readonly number[], options?: FrameOptions): Frame;
/** How many rows a frame holds at most. */
export declare const LIMIT: number;
