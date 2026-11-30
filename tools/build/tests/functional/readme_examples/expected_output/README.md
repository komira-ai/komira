<!-- GENERATED FILE - DO NOT EDIT. Source File: README.source.md. To change it, edit README.source.md, then run: ./buck2 build 'tests//functional/readme_examples/expected_output:expected_output[tests][readme][fill]' --out tools/build/tests/functional/readme_examples/expected_output/README.md -->
# expected_output

A fixture of the README examples tool: a source-first README whose example
carries `examples/greet.expected_output.txt`, so its welded test holds what
the example prints to that file byte for byte.

<!-- include examples/greet.mojo -->
```mojo
def main():
    print("hello")
    print(2 + 3)
```

It prints:

<!-- include examples/greet.expected_output.txt -->
```text
hello
5
```
