/** A table of rows. */
export declare class Frame {
  constructor(rows: readonly number[]);
  /** The first `n` rows. */
  head(n?: number): Frame;
  get width(): number;
}
export interface FrameOptions {
  /** The name of the default column. */
  readonly column?: string;
}
/** A frame of `rows`. */
export declare function make(rows: readonly number[], options?: FrameOptions): Frame;
export declare function silent(): void;
