"""Check the glab compatibility inventory against the built smith binary."""

import argparse
import difflib
import os
import pathlib
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import surface


def inventory(binary, grammar):
    rows = ["command\tclass\tflags or reason"]
    with tempfile.TemporaryDirectory() as home:
        env = {"HOME": home, "SMITH_CONFIG_DIR": home, "SMITH_KEYRING": "none", "PATH": os.defpath}
        for path, (flags, _, rest) in surface.commands(grammar).items():
            if "runs" not in rest:
                continue
            result = subprocess.run([binary, "--mode", "glab", *path.split(), "--help"], cwd=home, env=env,
                                    capture_output=True, text=True, timeout=10, check=True)
            help_text = result.stdout.strip()
            if help_text.startswith("USAGE\n"):
                names = re.findall(r"^\s+(?:-., )?--([\w-]+)", help_text, re.M)
                exposed = [name for name in names if name != "help"]
                unexpected = set(exposed) - flags.keys()
                if unexpected:
                    raise ValueError(f"{path} exposes unknown flags {unexpected}")
                detail = " ".join("--" + name for name in exposed) or "-"
                rows.append(f"{path}\ttranslate\t{detail}")
            elif help_text and "\n" not in help_text:
                rows.append(f"{path}\tunavailable\t{help_text}")
            else:
                raise ValueError(f"unexpected help for {path}: {help_text!r}")
    return "\n".join(rows) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="regenerate the inventory")
    args = parser.parse_args()
    grammar = surface.TOOLS["glab"][3].read_text()
    version = re.search(r'\.version = "([^"]+)"', grammar)[1]
    path = surface.ROOT / "docs" / f"glab-{version}.tsv"
    actual = inventory(surface.ROOT / "zig-out/bin/smith", grammar)
    if args.write:
        path.write_text(actual)
    recorded = path.read_text()
    if actual != recorded:
        sys.stdout.writelines(difflib.unified_diff(recorded.splitlines(True), actual.splitlines(True),
                                                   fromfile=path.name, tofile="smith --mode glab"))
        sys.exit("Run mise run glab-inventory --write after reviewing the changes.")
    translated = actual.count("\ttranslate\t")
    unavailable = actual.count("\tunavailable\t")
    print(f"glab {version}: {translated} translated, {unavailable} unavailable, {translated + unavailable} checked")


if __name__ == "__main__":
    main()
