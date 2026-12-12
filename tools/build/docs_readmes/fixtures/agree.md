# x

A package whose README both tools read the same way.

```mojo
print("one")
```

```mojo module
def main():
    print("two")
```

```output
two
```

```text
shown, not run
```

```sh
mopm add x
```
