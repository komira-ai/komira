- **Dropping columns.** `df.drop(columns=["a", "b"])` and `df.drop(["a", "b"], axis=1)` on the
  pandas-shaped DataFrame keep every other column in its order; a name the frame does not have raises
  `KeyError`, and `errors="ignore"` skips it. Row labels (`axis=0`, `index=`) and `inplace=True` raise
  `UnsupportedOperation`.
