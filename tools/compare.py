"""Runs the same commands through real gt or fj and through smith, each on its
own throwaway Forgejo with the same contents, and reports where they differ.

  compare.py [--port N] [--smith PATH] [--jobs N] [-v] [SEQUENCE...]

Needs podman, bubblewrap and network. A sequence (tools/compare/*.txt) gets a
fresh pair of servers and runs line by line:

  gt issue close 1      runs on both; output and exit code must agree. gt gets
                        --json with every field unless the line has an output flag
  ~gt pr diff 2         only the exit codes must agree
  @bob fj whoami        as bob instead of alice
  gt issue create -t x --body-file - << text\\n     with standard input
  GET /repos/alice/proj the API's answer must agree: what a write left behind
  $ git -C clone log    a shell command on both sides, compared too
  $SERVER in any line is that side's address
  cd clone              for the lines that follow, which then lose GITEA_CLI_REPO

Times, commit IDs, tokens and the port are made alike before comparing.
"""

import argparse
import concurrent.futures
import json
import pathlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import surface  # noqa: E402

IMAGE = "codeberg.org/forgejo/forgejo:17-rootless"
CACHE = surface.ROOT / ".zig-cache/compare"
OUTPUT_FLAGS = ("--json", "--csv", "--jq", "-q", "--template", "--dry-run")


def tool(name):
    version = re.search(r'\.version = "([^"]*)"', surface.TOOLS[name][3].read_text())[1]
    path = CACHE / f"{name}-{version}"
    if not path.exists():
        CACHE.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory() as directory:
            shutil.copy(surface.download(name, surface.release(name, version), pathlib.Path(directory)), path)
        path.chmod(0o755)
    return path


def fields(gt):
    schema = json.loads(subprocess.run(["bwrap", "--ro-bind", "/", "/", "--tmpfs", "/home", "--tmpfs", "/tmp", "--ro-bind", gt, "/tmp/gt", "--unshare-all", "/tmp/gt", "schema"], capture_output=True, text=True, check=True).stdout)
    return {c["command"].removeprefix("gt "): [f["name"] for f in c.get("fields") or []] for c in schema["commands"]}


def spoken(value):
    """A rehearsed request without the empty fields gt's client library adds."""
    if isinstance(value, dict):
        return {k: spoken(v) for k, v in value.items() if v is not None and v != ""}
    return [spoken(v) for v in value] if isinstance(value, list) else value


def rehearsal(text):
    try:
        report = json.loads(text)
    except ValueError:
        return text
    return json.dumps(spoken(report), sort_keys=True) if isinstance(report, dict) and "dry_run" in report else text


class Server:
    def __init__(self, port, directory):
        self.port, self.name, self.dir = port, f"smith-compare-{port}", directory
        self.url, self.tokens = f"http://127.0.0.1:{port}", {}
        subprocess.run(["podman", "rm", "-f", self.name], capture_output=True)
        settings = {"security__INSTALL_LOCK": "true", "server__ROOT_URL": self.url + "/", "server__OFFLINE_MODE": "true", "database__DB_TYPE": "sqlite3", "webhook__ALLOWED_HOST_LIST": "*"}
        env = [x for k, v in settings.items() for x in ("-e", f"FORGEJO__{k}={v}")]
        subprocess.run(["podman", "run", "-d", "--rm", "--name", self.name, "-p", f"127.0.0.1:{port}:3000", *env, IMAGE], check=True, capture_output=True)
        for _ in range(120):
            try:
                urllib.request.urlopen(self.url + "/api/v1/version").read()
                break
            except OSError:
                time.sleep(0.25)
        for user in ("alice", "bob"):
            admin = ["--admin"] if user == "alice" else []
            self.forgejo("user", "create", *admin, "--username", user, "--password", "oracle-Pass1", "--email", f"{user}@example.com", "--must-change-password=false")
            self.tokens[user] = self.forgejo("user", "generate-access-token", "--username", user, "--scopes", "all", "--raw").strip()
        self.seed()
        self.home()

    def forgejo(self, *args):
        return subprocess.run(["podman", "exec", self.name, "forgejo", "admin", *args], check=True, capture_output=True, text=True).stdout

    def api(self, method, path, body=None, user="alice", raw=False):
        data = body if isinstance(body, bytes) else json.dumps(body).encode() if body is not None else None
        headers = {"Authorization": f"token {self.tokens[user]}", "Content-Type": "multipart/form-data; boundary=x" if isinstance(body, bytes) else "application/json"}
        request = urllib.request.Request(self.url + "/api/v1" + path, data, headers, method=method)
        try:
            with urllib.request.urlopen(request) as answer:
                return answer.status, answer.read().decode()
        except urllib.error.HTTPError as error:
            if raw:
                return error.code, ""
            raise SystemExit(f"seed: {method} {path}: {error.code} {error.read().decode()}") from error

    def seed(self):
        for method, path, body, *user in SEED:
            self.api(method, path, body, *user)
            if path.endswith(("/issues", "/issues/4", "/pulls", "/reviews", "/comments", "/dependencies", "/merge")):
                time.sleep(2.1 if path.endswith("/issues") else 1.05)  # lists sort by the second of a change, and some changes land late
        for _ in range(40):
            if all(json.loads(self.api("GET", f"{P}/pulls/{n}")[1])["mergeable"] for n in (2, 5)):
                return
            time.sleep(0.25)

    def home(self):
        home = self.dir / "home"
        (home / ".local/share/forgejo-cli").mkdir(parents=True)
        (home / ".config/smith").mkdir(parents=True)
        login = {"hosts": {f"127.0.0.1:{self.port}": {"type": "Application", "token": self.tokens["alice"]}}}
        (home / ".local/share/forgejo-cli/keys.json").write_text(json.dumps(login))
        hosts = f'.{{ .hosts = .{{ .{{ .name = "127.0.0.1:{self.port}", .scheme = "http", .user = "alice", .token = "{self.tokens["alice"]}" }} }} }}\n'
        (home / ".config/smith/hosts.zon").write_text(hosts)
        (home / ".gitconfig").write_text("[user]\n\tname = alice\n\temail = alice@example.com\n[init]\n\tdefaultBranch = main\n[credential]\n\thelper = store\n[advice]\n\tdetachedHead = false\n")
        (home / ".git-credentials").write_text(f"http://alice:{self.tokens['alice']}@127.0.0.1%3a{self.port}\n")

    def run(self, argv, cwd, user, stdin, binaries):
        env = {
            "HOME": "/w/home", "PATH": "/usr/bin", "TERM": "dumb", "TZ": "UTC", "LANG": "C.UTF-8", "SMITH_KEYRING": "none", "SMITH_BROWSER": "/usr/bin/true", "BROWSER": "/usr/bin/true",
            "GITEA_CLI_NO_UPDATE_NOTIFIER": "1", "GIT_TERMINAL_PROMPT": "0", "SERVER": self.url,
        }
        if argv[0] != "/usr/bin/sh":
            env |= {"FJ_FALLBACK_HOST": self.url, "GITEA_TOKEN": self.tokens[user], "GITEA_INSTANCE_URL": self.url}
            if cwd == "/w":
                env["GITEA_CLI_REPO"] = "alice/proj"
        box = ["bwrap", "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--symlink", "usr/bin", "/bin", "--ro-bind", "/etc", "/etc", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--bind", str(self.dir), "/w"]
        for name, path in binaries.items():
            box += ["--ro-bind", str(path), f"/opt/{name}"]
        box += ["--chdir", cwd, "--unshare-all", "--share-net", "--clearenv", *[x for k, v in env.items() for x in ("--setenv", k, v)]]
        return subprocess.run([*box, *argv], capture_output=True, input=stdin.encode(), timeout=60)

    def alike(self, data):
        text = data.decode(errors="replace") if isinstance(data, bytes) else data
        text = text.replace(f"127.0.0.1:{self.port}", "SERVER").replace(f"127.0.0.1%3a{self.port}", "SERVER").replace(f"127.0.0.1%3A{self.port}", "SERVER")
        for token in self.tokens.values():
            text = text.replace(token, "TOKEN").replace(token[-8:], "TOKEN")
        text = re.sub(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", "UUID", text)
        text = re.sub(r"#issuecomment-\d+", "#issuecomment-ID", text)  # the server numbers some comments late
        text = re.sub(r"\b[0-9a-f]{40}\b|\b[0-9a-f]{64}\b", "SHA", text)
        text = re.sub(r"\b[0-9a-f]{40}|\b[0-9a-f]{64}", "SHA", text)
        return re.sub(r"\b20\d\d-\d\d-\d\d[T ]\d\d:\d\d(:\d\d(\.\d+)?)?( ?UTC|Z| ?[+-]\d\d:?\d\d)?", "TIME", text)

    def stop(self):
        subprocess.run(["podman", "rm", "-f", "-t", "0", self.name], capture_output=True)


def content(text):
    import base64
    return base64.b64encode(text.encode()).decode()


P = "/repos/alice/proj"
WORKFLOW = "on: [push, workflow_dispatch]\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: 'true'\n"
SEED = [
    ("POST", "/user/repos", {"name": "proj", "auto_init": True, "default_branch": "main", "description": "d"}),
    ("PATCH", P, {"has_actions": True, "has_packages": True}),
    ("POST", "/orgs", {"username": "acme", "full_name": "Acme Inc"}),
    ("POST", "/orgs/acme/repos", {"name": "tools", "auto_init": True}),
    ("POST", "/orgs/acme/teams", {"name": "devs", "permission": "write", "units": ["repo.code", "repo.issues", "repo.pulls"]}),
    ("PUT", "/teams/2/members/bob", None),
    ("POST", "/orgs/acme/labels", {"name": "org", "color": "#123456"}),
    ("PUT", P + "/collaborators/bob", {"permission": "write"}),
    ("POST", P + "/labels", {"name": "bug", "color": "#ff0000"}),
    ("POST", P + "/labels", {"name": "kind/ui", "color": "#00ff00", "exclusive": True, "description": "look"}),
    ("POST", P + "/milestones", {"title": "v1"}),
    ("POST", P + "/milestones", {"title": "v2", "due_on": "2027-03-01T00:00:00Z", "description": "second"}),
    ("POST", P + "/issues", {"title": "First", "body": "hello", "labels": [2], "milestone": 1, "assignees": ["alice"]}),
    ("POST", P + "/issues/1/comments", {"body": "a comment"}),
    ("POST", P + "/contents/a.txt", {"content": content("hi\n"), "message": "add a", "new_branch": "feat"}),
    ("POST", P + "/pulls", {"title": "PR one", "head": "feat", "base": "main", "body": "b"}),
    ("POST", P + "/releases", {"tag_name": "v0.1", "name": "R1", "body": "n"}),
    ("POST", P + "/contents/.forgejo/workflows/ci.yml", {"content": content(WORKFLOW), "message": "ci"}),
    ("POST", P + "/wiki/new", {"title": "Home", "content_base64": content("welcome\n")}),
    ("POST", P + "/issues", {"title": "Bug 1", "body": "see @alice", "labels": [2]}, "bob"),
    ("POST", P + "/issues", {"title": "Bug 2", "body": "again"}, "bob"),
    ("PATCH", P + "/issues/4", {"state": "closed"}),
    ("POST", P + "/contents/b.txt", {"content": content("b\n"), "message": "add b", "new_branch": "wip"}),
    ("POST", P + "/pulls", {"title": "WIP: PR two", "head": "wip", "base": "main", "labels": [2], "assignees": ["bob"]}, "bob"),
    ("POST", P + "/contents/c.txt", {"content": content("c\n"), "message": "add c", "new_branch": "done"}),
    ("POST", P + "/pulls", {"title": "PR three", "head": "done", "base": "main", "milestone": 2}),
    ("POST", P + "/pulls/6/merge", {"Do": "merge", "delete_branch_after_merge": True}),
    ("POST", P + "/pulls/2/reviews", {"event": "APPROVED", "body": "fine"}, "bob"),
    ("POST", P + "/pulls/5/reviews", {"event": "REQUEST_CHANGES", "body": "no"}),
    ("POST", P + "/issues/3/dependencies", {"index": 1, "owner": "alice", "repo": "proj"}),
    ("POST", P + "/releases", {"tag_name": "v0.2-rc", "name": "R2", "prerelease": True}),
    ("POST", P + "/releases", {"tag_name": "v0.3", "name": "R3", "draft": True}),
    ("POST", P + "/releases/1/assets", b'--x\r\nContent-Disposition: form-data; name="attachment"; filename="asset.txt"\r\n\r\nhello\r\n--x--\r\n'),
    ("POST", P + "/issues/1/assets", b'--x\r\nContent-Disposition: form-data; name="attachment"; filename="shot.txt"\r\n\r\nhello\r\n--x--\r\n'),
    ("PUT", P + "/topics", {"topics": ["cli", "zig"]}),
    ("PUT", P + "/actions/secrets/KEY", {"data": "x"}),
    ("POST", P + "/actions/variables/LEVEL", {"value": "9"}),
    ("POST", "/user/actions/variables/MINE", {"value": "8"}),
    ("POST", P + "/forks", {}, "bob"),
    ("POST", P + "/branch_protections", {"rule_name": "main", "required_approvals": 1, "enable_push": True}),
    ("POST", P + "/hooks", {"type": "forgejo", "active": True, "events": ["push"], "config": {"url": "http://127.0.0.1:9/x", "content_type": "json"}}),
    ("PUT", "/user/starred/alice/proj", None),
]


def difference(a, b, path=""):
    """The first places where two JSON answers disagree, or None."""
    try:
        a, b = (json.loads(x) if isinstance(x, str) and not path else x for x in (a, b))
    except ValueError:
        return []
    if isinstance(a, dict) and isinstance(b, dict):
        return [d for k in sorted(a.keys() | b.keys()) if a.get(k, "(absent)") != b.get(k, "(absent)") for d in difference(a.get(k, "(absent)"), b.get(k, "(absent)"), f"{path}.{k}")]
    if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        return [d for i, (x, y) in enumerate(zip(a, b)) if x != y for d in difference(x, y, f"{path}[{i}]")]
    return [f"{path or '.'}: real {json.dumps(a)[:300]}, smith {json.dumps(b)[:300]}"]


def words(line):
    line, _, text = line.partition(" << ")
    return shlex.split(line), text.encode().decode("unicode_escape")


def run(sequence, port, smith, tools, schema, verbose):
    out, wrong, total = [], 0, 0
    with tempfile.TemporaryDirectory(prefix="smith-compare-") as directory:
        sides = []
        try:
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                for i in (0, 1):
                    (pathlib.Path(directory) / str(i)).mkdir()
                sides = list(pool.map(lambda i: Server(port + i, pathlib.Path(directory) / str(i)), (0, 1)))
                cwd = "/w"
                for line in sequence.read_text().splitlines():
                    if not line.strip() or line.startswith("#"):
                        continue
                    if line.startswith("cd "):
                        cwd = str(pathlib.PurePosixPath("/w") / line[3:].strip())
                        continue
                    total += 1
                    loose, rest = line.startswith("~"), line.lstrip("~")
                    user = "alice"
                    if rest.startswith("@"):
                        user, rest = rest[1:].split(" ", 1)
                    if rest.startswith("GET "):
                        pair = [s.api("GET", rest[4:], user=user, raw=True) for s in sides]
                        got = [(s, json.dumps(json.loads(b), sort_keys=True) if b[:1] in ("{", "[") else b, "") for s, b in pair]
                    else:
                        if rest.startswith("$ "):
                            argv, stdin = [["/usr/bin/sh", "-c", rest[2:]]] * 2, ""
                        else:
                            args, stdin = words(rest)
                            name = args.pop(0)
                            if name == "gt" and not loose and not any(a.split("=")[0] in OUTPUT_FLAGS for a in args):
                                known = next((schema[" ".join(args[:n])] for n in range(len(args), 0, -1) if schema.get(" ".join(args[:n]))), None)
                                if known:
                                    args = [*args, "--json", ",".join(known)]
                            argv = [[f"/opt/{name}", *args], ["/opt/smith", "shim", "run", name, "--", *args]]
                        ran = list(pool.map(lambda i: sides[i].run([a.replace("$SERVER", sides[i].url) for a in argv[i]], cwd, user, stdin, {**tools, "smith": smith}), (0, 1)))
                        got = [(r.returncode, r.stdout, r.stderr) for r in ran]
                    text = [(code, rehearsal(s.alike(o)), s.alike(e)) for s, (code, o, e) in zip(sides, got)]
                    same = text[0][0] == text[1][0] and (loose or text[0][1] == text[1][1])
                    if same and not verbose:
                        continue
                    wrong += not same
                    out.append(f"{'same' if same else 'DIFF'}  {line}")
                    where = difference(text[0][1], text[1][1]) if not same and text[0][0] == text[1][0] else []
                    if where:
                        out += [f"  {w}" for w in where[:12]]
                        continue
                    for who, (code, o, e) in zip(("real ", "smith"), text):
                        out.append(f"  {who} exit {code}  {o.strip()[:1500]}" + (f"\n        stderr: {e.strip()[:400]}" if e.strip() and (not same or verbose) else ""))
        finally:
            for side in sides:
                side.stop()
            if len(sides) < 2:
                for p in (port, port + 1):
                    subprocess.run(["podman", "rm", "-f", "-t", "0", f"smith-compare-{p}"], capture_output=True)
    return wrong, "\n".join([*out, f"{sequence.stem}: {total - wrong} of {total} alike"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=3410)
    parser.add_argument("--smith", type=pathlib.Path, default=surface.ROOT / "zig-out/bin/smith")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("-v", "--verbose", action="store_true", help="print the lines that agree too")
    parser.add_argument("sequences", nargs="*", type=pathlib.Path)
    options = parser.parse_args()
    sequences = options.sequences or sorted((surface.ROOT / "tools/compare").glob("*.txt"))
    tools = {name: tool(name) for name in ("gt", "fj")}
    schema = fields(tools["gt"])
    with concurrent.futures.ThreadPoolExecutor(options.jobs) as pool:
        jobs = [pool.submit(run, s, options.port + 2 * i, options.smith.resolve(), tools, schema, options.verbose) for i, s in enumerate(sequences)]
        wrong = 0
        for job in jobs:
            n, text = job.result()
            wrong += n
            print(text, flush=True)
    sys.exit(bool(wrong))


if __name__ == "__main__":
    main()
