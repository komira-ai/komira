# How do I lowercase, trim and replace text in a column?

Chain the `.str` functions: `col("name").str.strip_chars().str.to_lowercase()` trims both ends and lowercases. Replacing text inside a value is not in the Mojo package yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `str.strip_chars()` takes whitespace off both ends, `str.strip_chars_start()` off the start and `str.strip_chars_end()` off the end; given a String, they take off the characters it holds instead. They leave the spaces inside a value, as the lengths in the second table show.
- `str.to_lowercase()` and `str.to_uppercase()` change Unicode letters too, and `str.len_chars()` counts characters, not bytes.
- A strip function takes a column, not a computed string, so strip first and change the case after, as the example does.
- What is missing is `str.replace` (and polars' `str.replace_all`), which would turn the hyphen of `bo-JONES` into a space: komira-ai/komira#3075. There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- The quotes around a field in the CSV file keep the spaces at its ends.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- How do I filter rows where a text column contains a substring? (rank 41, no Mojo page yet)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
- How do I split a string column into several columns? (rank 44, no Mojo page yet)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17, partial)
