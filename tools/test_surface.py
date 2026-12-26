import contextlib
import io
import unittest
from unittest.mock import patch

import surface


class SurfaceTest(unittest.TestCase):
    def test_formatted_glab(self):
        raw = surface.render("1", {("mr", "list"): dict(aliases=["ls"], runs=True, flags=[dict(long="all")])})
        formatted = raw.replace('.{ "ls" }', '.{"ls"}').replace('.{ .{ .long = "all" } }', '.{.{ .long = "all" }}')
        self.assertNotEqual(formatted, raw)
        self.assertEqual(list(surface.differences(formatted, raw)), [])
        self.assertEqual(list(surface.differences(formatted, raw.replace('"all"', '"mine"'))),
                         ["  mr list --all: removed", "  mr list --mine: new flag"])
        self.assertEqual(list(surface.differences(formatted, raw.replace('"ls"', '"ls new"'))),
                         ["  mr list: arguments, aliases, inherited flags or field types changed"])

    def test_extension_help_and_optional_command_arguments(self):
        gh = surface.ROOT / "gh"
        with patch.object(surface, "run", return_value="USAGE\n  gh extension exec <name> [args] [flags]") as run:
            path = ("extension", "exec")
            _, node = surface.cobra(surface.help_of(gh, path), path)
            run.assert_called_once_with(gh, "help", *path)
            self.assertTrue(node["runs"])
            self.assertEqual((node["min"], node["max"]), (1, None))
        _, ssh = surface.cobra("USAGE\n  gh codespace ssh [<flags>...] [<command>]", ("codespace", "ssh"))
        self.assertTrue(ssh["runs"])
        _, alias = surface.cobra("USAGE\n  gh alias delete {<alias> | --all}", ("alias", "delete"))
        self.assertEqual(alias["max"], 1)

    def test_default_check_includes_glab(self):
        def compare(tool, refresh):
            return tool == "glab", tool

        with patch.object(surface, "compare", compare), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(surface.check([]), 1)
            self.assertEqual(surface.check(["gh"]), 0)

    def test_refresh_checks_pinned_commands(self):
        text = surface.TOOLS["glab"][3].read_text()
        version = text.split('"')[1]
        with patch.object(surface, "release", return_value={"tag_name": "v" + version}), \
                patch.object(surface, "surface", return_value=text.replace('.path = "mr list"', '.path = "mr ls"')):
            self.assertFalse(surface.compare("glab")[0])
            self.assertTrue(surface.compare("glab", refresh=True)[0])
