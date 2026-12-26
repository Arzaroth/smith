"""Records the command surface of gh, gt, fj and glab and the Forgejo API.

  surface.py pin <tool> [<version>]   rewrite the tool's recorded surface
  surface.py check [--refresh] [<tool>...]        compare the latest releases with it

`check` exits 1 when a newer release adds, removes or changes anything. Only
names, flags, arity, JSON field names and types are kept. gh, gt and fj
run in bubblewrap without network or a real home. glab's --help omits
flag value types, so the checker reads the reference pages in its source
archive without executing glab. --refresh also compares the recorded
commands when the release version is unchanged. Forgejo records endpoints
and schemas from the release tag.
"""

import concurrent.futures
import hashlib
import json
import lzma
import pathlib
import re
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
GH = "https://api.github.com/repos/cli/cli/releases"
GT = "https://gitea.com/api/v1/repos/gitea/cli/releases"
FJ = "https://codeberg.org/api/v1/repos/forgejo-contrib/forgejo-cli/releases"
GLAB = "https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases"
TOOLS = {
    "gh": (GH, r"linux_amd64\.tar\.gz$", r"checksums\.txt$", ROOT / "tools/gh.zon"),
    "gt": (GT, r"linux-amd64\.xz$", r"linux-amd64\.xz\.sha256$", ROOT / "src/shim/gt.zon"),
    # fj publishes no checksums.
    "fj": (FJ, r"x86_64-linux\.tar\.gz$", None, ROOT / "src/shim/fj.zon"),
    "glab": (GLAB, r"_source\.tar\.gz$", r"checksums\.txt$", ROOT / "src/glab/glab.zon"),
}
# Flags glab still takes but leaves out of its reference.
RETIRED = {
    ("mr", "note"): [("m", "message", "string"), ("", "unique", "")],
    ("mr", "list"): [("", "mine", ""), ("O", "opened", "")],
    ("mr", "merge"): [("", "when-pipeline-succeeds", "")],
    ("issue", "list"): [("M", "mine", ""), ("o", "opened", "")],
}
# How many arguments glab takes where its usage lines say otherwise.
ARITY = {
    ("stack", "create"): (0, 1),
    ("stack", "save"): (0, None),
    ("stack", "amend"): (0, None),
    ("auth", "docker-helper"): (0, 1),
    ("ci", "delete"): (0, 1),
    **{("mr", verb): (0, None) for verb in ("approve", "close", "delete", "reopen", "revoke", "subscribe", "unsubscribe")},
    ("mr", "checkout"): (1, 1),
    **{(kind, verb): (1, 1) for kind in ("issue", "incident") for verb in ("close", "reopen")},
    **{("variable", verb): (1, 2) for verb in ("set", "update")},
}
FLAG = re.compile(r"^\s+(?:-(\w), )?--([\w-]+)(?:[ ]?(\[?\S+(?: \S+)*))?(?:\s{2,}.*|\s*)$")

# gt commands with a flag that takes the place of arguments their usage requires.
FLAG_INSTEAD = {"branch protect"}


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "surface-check"})
    with urllib.request.urlopen(request, timeout=120) as response:
        return response.read()


def release(tool, version=None):
    base = TOOLS[tool][0]
    if tool == "glab":
        return json.loads(fetch(f"{base}/v{version}" if version else f"{base}/permalink/latest"))
    return json.loads(fetch(f"{base}/tags/v{version}" if version else f"{base}/latest"))


def download(tool, info, directory):
    _, wanted, sums, _ = TOOLS[tool]
    if tool == "glab":
        assets = {a["name"]: a["direct_asset_url"] for a in info["assets"]["links"]}
    else:
        assets = {a["name"]: a["browser_download_url"] for a in info["assets"]}
    name = next(n for n in assets if re.search(wanted, n))
    data = fetch(assets[name])
    if sums:
        text = fetch(assets[next(n for n in assets if re.search(sums, n))]).decode()
        listed = next(line.split()[0] for line in text.splitlines() if line.split()[-1].lstrip("*") == name)
        if hashlib.sha256(data).hexdigest() != listed:
            sys.exit(f"{name}: checksum mismatch")
    else:
        print(f"note: {tool} publishes no checksum for {name}", file=sys.stderr)
    program = directory / tool
    if tool == "glab":
        program.write_bytes(data)
        return program
    if name.endswith(".xz"):
        program.write_bytes(lzma.decompress(data))
    else:
        archive = directory / "archive"
        archive.write_bytes(data)
        with tarfile.open(archive) as tar:
            member = next(m for m in tar.getmembers() if m.isfile() and pathlib.PurePath(m.name).name == tool)
            program.write_bytes(tar.extractfile(member).read())
        archive.unlink()
    program.chmod(0o755)
    return program


def run(program, *args):
    sandbox = ["bwrap", "--unshare-all", "--die-with-parent", "--clearenv", "--ro-bind", "/usr", "/usr"]
    sandbox += ["--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--proc", "/proc", "--dev", "/dev"]
    sandbox += ["--tmpfs", "/tmp", "--ro-bind", str(program), "/program", "--setenv", "HOME", "/tmp", "--chdir", "/tmp"]
    sandbox += ["--setenv", "TERM", "dumb", "--setenv", "LANG", "en_US.UTF-8", "--setenv", "PATH", "/usr/bin"]
    result = subprocess.run([*sandbox, "/program", *args], capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RuntimeError(f"{' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def help_of(program, path):
    if program.name == "gh" and path == ("extension", "exec"):
        return run(program, "help", *path)
    return run(program, *path, "--help")


def flag(short, name, value):
    if not value:
        kind = "none"
    elif value.startswith("[") or "[=" in value:
        kind = "optional"
    else:
        kind = "value"
    return {"long": name, "short": short or "", "kind": kind}


def words(usage):
    """Splits a usage line at spaces outside brackets."""
    out, depth = [""], 0
    for char in usage:
        depth += char in "<[{"
        depth -= char in ">]}"
        if char == " " and depth == 0:
            out.append("")
        else:
            out[-1] += char
    return [w for w in out if w]


def arity(parts):
    low = high = 0
    many = skip = False
    for i, part in enumerate(parts):
        if skip:
            skip = False
            continue
        if part.startswith("--"):
            skip = i + 1 < len(parts) and parts[i + 1].startswith("<")
            continue
        if part in ("[flags]", "[OPTIONS]", "<COMMAND>", "[COMMAND]", "<command>") or part.startswith("[--"):
            continue
        many = many or part.rstrip("]").endswith("...")
        flag_instead = "|--" in part or "| --" in part
        low += not part.startswith("[") and not flag_instead
        # `{<base>...<head> | <base> <head>}`
        choices = part.strip("{}").split(" | ") if part.startswith("{") else [part]
        high += max(len(words(c)) for c in choices)
    return low, None if many else high


def cobra(text, path):
    sections, current = {}, ""
    for line in text.splitlines():
        if re.match(r"^[A-Z][A-Z ]+$", line):
            current = line
            sections[current] = []
        else:
            sections.setdefault(current, []).append(line)
    subs = []
    for title, lines in sections.items():
        if "COMMANDS" in title and "ALIAS" not in title and "EXTENSION" not in title:
            subs += [m[1] for m in (re.match(r"^  ([a-z][\w-]*):\s", line) for line in lines) if m]
    if not path and "HELP TOPICS" in sections and any(line.strip().startswith("gt ") for line in sections.get("USAGE", [])):
        subs += [line.split(":")[0].strip() for line in sections.get("HELP TOPICS", []) if ":" in line]
    usage = [line.strip() for line in sections.get("USAGE", []) if line.strip()]
    own = [u for u in usage if "<command>" not in words(u)]
    low, high = arity(words(own[0])[1 + len(path):]) if own else (0, 0)
    if path in (["environment"], ["extensions"], ["exit-codes"], ["formatting"]):
        own, low, high = ["topic"], 0, 0
    if " ".join(path) in FLAG_INSTEAD:
        low = 0
    if tuple(path) == ("extension", "exec") or (tuple(path) == ("alias", "delete") and own and not own[0].startswith("gh ")):
        high = None
    aliases = re.findall(r"\w+ ((?:[\w-]+ ?)+)", ", ".join(x.strip() for x in sections.get("ALIASES", []) if x.strip()))
    flags = [flag(*m.groups()) for m in map(FLAG.match, sections.get("FLAGS", [])) if m]
    inherited = [m[2] for m in map(FLAG.match, sections.get("INHERITED FLAGS", [])) if m]
    fields = re.findall(r"[\w]+", " ".join(sections.get("JSON FIELDS", [])))
    if " ".join(path) == "alias list":
        fields = []
    return subs, {
        "aliases": sorted({a.split()[-1] for a in aliases} - set(path[-1:])),
        "runs": bool(own) and bool(path),
        "min": low,
        "max": high,
        "flags": [f for f in flags if f["long"] not in ("help", "version")],
        "inherits": sorted(set(inherited) - {"help"}),
        "json": sorted(fields),
        "gitflags": bool(own) and "[-- " in own[0],
    }


# Names forgejo-cli answers to without its help saying so.
HIDDEN = {
    "auth add-token": ["add-key"],
    "repo labels": ["label"],
    "repo units": ["unit"],
    "repo units issues": ["issue"],
    "repo units packages": ["package"],
    "repo units projects": ["project"],
    "repo units prs": ["pr"],
    "repo units releases": ["release"],
}


def clap(text, path):
    head, _, options = text.partition("Options:\n")
    subs = []
    if "Commands:\n" in head:
        block = head.split("Commands:\n")[1]
        subs = [m[1] for m in (re.match(r"^  ([a-z][\w-]*)", line) for line in block.splitlines()) if m]
        subs = [s for s in subs if s != "help"]
    usage = re.search(r"Usage: (.*)", text)[1]
    parts = words(usage)[1:]
    if path:
        parts = parts[parts.index(path[-1]) + 1:]
    required = re.findall(r"(?<![|\w<-])--([\w-]+) <", " ".join(p for p in parts if "|" not in p))
    low, high = arity(parts)
    flags = [flag(*m.groups()) for m in map(FLAG.match, options.splitlines()) if m]
    return subs, {
        "aliases": HIDDEN.get(" ".join(path), []),
        "runs": bool(path) and "<COMMAND>" not in parts,
        "min": low,
        "max": high,
        "flags": [f for f in flags if f["long"] not in ("help", "host", "cwd", "style")],
        "required": required,
    }


# What fj takes but its help leaves out or gets wrong.
UNTOLD = {
    "issue create": {"min": 0},
    "pr create": {"flags": [flag(None, "fill", None)]},
    "pr review request": {"max": None},
}

def alternatives(part):
    """The choices inside one bracketed word, split at its own ` | `s."""
    inner = part[1:-1] if part[0] + part[-1] in ("[]", "{}") else part
    out, depth = [""], 0
    for word in re.split(r"( +)", inner):
        if word == "|" and depth == 0:
            out.append("")
            continue
        depth += sum(word.count(c) for c in "<[{") - sum(word.count(c) for c in ">]}")
        out[-1] += word
    return [o.strip() for o in out]


def reference(text, path):
    """One page of glab's generated reference."""
    blocks = {}
    for title, block in re.findall(r"^(?:## ([^\n]*)\n\n)?```plaintext\n(.*?)^```", text, re.M | re.S):
        blocks.setdefault(title, block.splitlines())
    usage = next((b[0] for b in blocks.values() if b[0].startswith("glab ")), "")
    low = high = 0
    many = False
    skip = False
    own = re.sub(r" \[-- .*", "", usage)
    for part in words(own)[1 + len(path):]:
        if skip or part in ("[flags]", "[command]", "<command>") or part.startswith(("--", "[--")):
            skip = not skip and part.startswith("--")
            continue
        choices = [c for c in alternatives(part) if not c.startswith("-")] or [part]
        many = many or "..." in part
        needed = [len([w for w in words(c) if not w.startswith("[")]) for c in choices]
        low += 0 if part.startswith("[") else min(needed)
        high += max(len(words(c)) for c in choices)
    low, high = ARITY.get(tuple(path), (low, None if many else high))
    flags = {}
    for title in ("Options", "Options inherited from parent commands"):
        for m in map(FLAG.match, blocks.get(title, [])):
            if m and m[2] != "help":
                flags.setdefault(m[2], flag(*m.groups()))
    if path == ["repo", "create"] and "readme" in flags:
        flags["readme"]["kind"] = "none"
    for retired in RETIRED.get(tuple(path), []):
        flags.setdefault(retired[1], flag(*retired))
    return {
        "aliases": sorted(set(blocks.get("Aliases", [])) - set(path[-1:])),
        "runs": bool(usage) and "<command>" not in words(usage),
        "min": low,
        "max": high,
        "flags": sorted(flags.values(), key=lambda f: f["long"]),
        "gitflags": "[-- " in usage,
    }


def pages(archive):
    nodes = {}
    with tarfile.open(archive) as tar:
        for member in tar:
            _, found, page = member.name.partition("docs/source/")
            if not found or not page.endswith(".md") or not member.isfile():
                continue
            path = tuple(page.removesuffix(".md").removesuffix("/_index").split("/"))
            text = tar.extractfile(member).read().decode()
            if text.startswith("---\ntitle: '`glab "):
                nodes[path] = reference(text, list(path))
    return nodes


def crawl(tool, program):
    if tool == "glab":
        return pages(program)
    parse = clap if tool == "fj" else cobra
    nodes, level = {}, [()]
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        while level:
            following = []
            for path, text in zip(level, pool.map(lambda p: help_of(program, p), level)):
                subs, node = parse(text, list(path))
                if tool == "gt" and not path:
                    subs += ["help", "man"]
                if tool == "gt" and path == ("auth",):
                    subs.append("git-credential")
                nodes[path] = node
                following += [(*path, sub) for sub in subs]
            level = following
    del nodes[()]
    if tool == "fj":
        for path, more in UNTOLD.items():
            node = nodes[tuple(path.split())]
            node |= more | {"flags": node["flags"] + more.get("flags", [])}
    if tool == "gt":
        nodes["secret", "list"]["flags"].append({"long": "account", "kind": "none"})
        for key in ("secret", "secret-file"):
            nodes["webhook", "edit"]["flags"].append({"long": key, "kind": "value"})
        # Its help describes some field lists in prose.
        for command in json.loads(run(program, "schema"))["commands"]:
            node = nodes[tuple(command["command"].split()[1:])]
            fields = sorted(command.get("fields") or [], key=lambda f: f["name"])
            node["json"] = [f["name"] for f in fields]
            node["types"] = [{k: v for k, v in f.items() if k != "name"} for f in fields]
    for path, node in nodes.items():
        if not node["runs"] and not any(child[:-1] == path for child in nodes):
            raise ValueError(f"{tool} {' '.join(path)} has neither a handler nor subcommands in its help")
    return nodes


def zon(value):
    if isinstance(value, bool):
        return str(value).lower()
    if value is None:
        return "null"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, str):
        return json.dumps(value)
    if isinstance(value, list):
        return ".{ " + ", ".join(map(zon, value)) + " }" if value else ".{}"
    literal = {"kind": lambda v: f".{v}", "short": lambda v: f"'{v}'"}
    fields = [f".{k} = {literal.get(k, zon)(v)}" for k, v in value.items() if v not in ("", [], False)]
    return ".{ " + ", ".join(fields) + " }"


def render(version, nodes):
    lines = [zon({"path": " ".join(p), **n}) for p, n in sorted(nodes.items())]
    return ".{\n    .version = \"%s\",\n    .commands = .{\n%s    },\n}\n" % (version, "".join(f"        {l},\n" for l in lines))


def describe(line):
    path = re.search(r'\.path = "([^"]*)"', line)[1]
    flags = {m[1]: m[0] for m in re.finditer(r'\.\{ \.long = "([^"]*)"[^}]*\}', line)}
    fields = re.search(r"\.json = \.\{([^}]*)\}", line)
    rest = re.sub(r", \.(?:flags|json) = \.\{(?:[^{}]|\{[^{}]*\})*\}", "", line)
    rest = re.findall(r'"(?:\\.|[^"\\])*"|\w+|[^\s]', rest)
    return path, flags, set(re.findall(r'"([^"]*)"', fields[1])) if fields else set(), rest


def commands(text):
    return {d[0]: d[1:] for d in map(describe, (l for l in text.splitlines() if ".path = " in l))}


def differences(before, after):
    old, new = commands(before), commands(after)
    for path in sorted(old.keys() | new.keys()):
        if path not in old:
            yield f"+ {path}: new command"
        elif path not in new:
            yield f"- {path}: removed"
        else:
            (flags, fields, rest), (flags2, fields2, rest2) = old[path], new[path]
            for name in sorted(flags.keys() | flags2.keys()):
                if flags.get(name) != flags2.get(name):
                    what = "new flag" if name not in flags else "removed" if name not in flags2 else "changed"
                    yield f"  {path} --{name}: {what}"
            for name in sorted(fields ^ fields2):
                yield f"  {path} JSON {name}: {'removed' if name in fields else 'new field'}"
            if rest != rest2:
                yield f"  {path}: arguments, aliases, inherited flags or field types changed"


def surface(tool, info):
    with tempfile.TemporaryDirectory() as directory:
        return render(info["tag_name"].lstrip("v"), crawl(tool, download(tool, info, pathlib.Path(directory))))


API_RECORD = ROOT / "tools/forgejo-api.tsv"
FORGEJO = "https://codeberg.org/forgejo/forgejo"


def api_version():
    releases = json.loads(fetch("https://codeberg.org/api/v1/repos/forgejo/forgejo/releases?limit=50"))
    versions = [r["tag_name"][1:] for r in releases if not r["prerelease"] and not r["draft"]
                and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", r["tag_name"])]
    return max(versions, key=lambda version: tuple(map(int, version.split("."))))


def api_shape(schema):
    if "enum" in schema:
        values = sorted(json.dumps(v, ensure_ascii=False) for v in schema["enum"])
        return api_shape({k: v for k, v in schema.items() if k != "enum"}) + "{" + ",".join(values) + "}"
    if "$ref" in schema:
        return schema["$ref"].split("/")[-1]
    if "schema" in schema:
        return api_shape(schema["schema"])
    if "items" in schema:
        return "[]" + api_shape(schema["items"])
    if "additionalProperties" in schema and isinstance(schema["additionalProperties"], dict):
        return "map:" + api_shape(schema["additionalProperties"])
    return schema.get("type", "any") + (":" + schema["format"] if schema.get("format") else "")


def api_lines(doc):
    for path, methods in sorted(doc["paths"].items()):
        for verb, spec in sorted(methods.items()):
            if verb not in {"get", "put", "post", "patch", "delete", "head", "options"}:
                continue
            params = {(p["in"], p["name"]): p for scope in (methods, spec)
                      for p in scope.get("parameters", [])}
            args = sorted(f"{p['in']}.{p['name']}:{api_shape(p)}" + ("!" if p.get("required") else "")
                          for p in params.values())
            results = sorted(f"{code}:{api_shape(response)}" for code, response in spec.get("responses", {}).items())
            yield f"{verb.upper()} {path}\t{' '.join(args)}\t{' '.join(results)}"
    for name, spec in sorted(doc["definitions"].items()):
        fields = [f"{key}:{api_shape(value)}" + ("!" if key in spec.get("required", []) else "")
                  for key, value in sorted(spec.get("properties", {}).items())]
        yield f"model {name}\t{' '.join(fields) or api_shape(spec)}"
    for name, spec in sorted(doc.get("responses", {}).items()):
        yield f"response {name}\t{api_shape(spec)}"


def api_surface(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?", version):
        raise ValueError(f"invalid Forgejo version {version!r}")
    doc = json.loads(fetch(f"{FORGEJO}/raw/tag/v{version}/templates/swagger/v1_json.tmpl"))
    if not doc["paths"] or not doc["definitions"]:
        raise ValueError("empty Forgejo API description")
    return list(api_lines(doc))


def api_diff(old, new):
    before, after = set(old), set(new)
    return [f"- {line}" for line in sorted(before - after)] + [f"+ {line}" for line in sorted(after - before)]


def compare_api(refresh=False):
    pinned, *recorded = API_RECORD.read_text().splitlines()
    latest = api_version()
    changes = [] if latest == pinned and not refresh else api_diff(recorded, api_surface(latest))
    label = pinned if latest == pinned else f"{pinned} -> {latest}"
    return bool(changes), "\n  ".join([f"forgejo {label}: {len(changes)} API differences", *changes])


def pin(tool, version=None):
    if tool == "forgejo":
        version = version or api_version()
        rows = api_surface(version)
        API_RECORD.write_text("\n".join([version, *rows, ""]))
        print(f"forgejo {version}: {len(rows)} API entries recorded in {API_RECORD.relative_to(ROOT)}")
        return
    text = surface(tool, release(tool, version))
    TOOLS[tool][3].write_text(text)
    subprocess.run(["zig", "fmt", str(TOOLS[tool][3])], check=True, stdout=subprocess.DEVNULL)
    print(f"{tool}: {text.count('.path = ')} commands recorded in {TOOLS[tool][3].relative_to(ROOT)}")


def compare(tool, refresh=False):
    if tool == "forgejo":
        return compare_api(refresh)
    recorded = TOOLS[tool][3].read_text()
    pinned = re.search(r'\.version = "([^"]*)"', recorded)[1]
    info = release(tool)
    latest = info["tag_name"].lstrip("v")
    if latest == pinned and not refresh:
        return False, f"{tool} {pinned}: up to date"
    latest_text = subprocess.run(["zig", "fmt", "--stdin"], input=surface(tool, info), text=True, capture_output=True, check=True).stdout
    found = list(differences(recorded, latest_text))
    return bool(found), "\n  ".join([f"{tool} {pinned} -> {latest}: {len(found)} differences", *found])


def check(tools, refresh=False):
    with concurrent.futures.ThreadPoolExecutor() as pool:
        results = list(pool.map(lambda tool: compare(tool, refresh), tools or [*TOOLS, "forgejo"]))
    print("\n".join(text for _, text in results))
    return int(any(changed for changed, _ in results))


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["pin", tool, *version] if (tool == "forgejo" or tool in TOOLS) and len(version) < 2:
            pin(tool, *version)
        case ["check", "--refresh", *tools] if all(t == "forgejo" or t in TOOLS for t in tools):
            sys.exit(check(tools, refresh=True))
        case ["check", *tools] if all(t == "forgejo" or t in TOOLS for t in tools):
            sys.exit(check(tools))
        case _:
            sys.exit(__doc__)
