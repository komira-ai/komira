# What the running program has mapped from files: the last segment of each
# file path in /proc/self/maps, once each. A static program maps only itself;
# an ordinary one also maps the loader, the C library and the Mojo runtime.


def main() raises:
    var text: String
    with open("/proc/self/maps", "r") as f:
        text = f.read()
    var seen = List[String]()
    for line in text.splitlines():
        var cols = line.split()
        if len(cols) < 6 or not cols[5].startswith("/"):
            continue
        var parts = cols[5].split("/")
        var name = String(parts[len(parts) - 1])
        if name not in seen:
            seen.append(name)
            print(name)
