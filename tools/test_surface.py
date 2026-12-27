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

class ForgejoAPI(unittest.TestCase):
    def test_api_change(self):
        old = {"paths": {}, "definitions": {"Board": {"properties": {"id": {"type": "integer"}}}}}
        new = {"paths": {"/projects": {"post": {
            "parameters": [{"name": "board", "in": "body", "required": True, "schema": {"$ref": "#/definitions/Board"}}],
            "responses": {"201": {"$ref": "#/responses/project"}},
        }}}, "definitions": {"Board": {"properties": {"id": {"type": "string"}}}}}
        self.assertEqual(surface.api_diff(surface.api_lines(old), surface.api_lines(new)), [
            "- model Board\tid:integer", "+ POST /projects\tbody.board:Board!\t201:project", "+ model Board\tid:string",
        ])

    def test_shared_parameters(self):
        shared = [{"in": "query", "name": "q", "type": "string", "required": True}]
        local = [dict(shared[0], required=False)]
        doc = {"paths": {"/issues": {"parameters": shared, "get": {}, "post": {"parameters": local}}}, "definitions": {}}
        self.assertEqual(list(surface.api_lines(doc)), [
            "GET /issues\tquery.q:string!\t", "POST /issues\tquery.q:string\t",
        ])

    def test_recorded_release(self):
        with patch.object(surface, "api_version", return_value=surface.API_RECORD.read_text().splitlines()[0]):
            self.assertFalse(surface.compare("forgejo")[0])

    def test_lts_release_on_top(self):
        releases = b'[{"tag_name":"v15.1.1","prerelease":false,"draft":false},{"tag_name":"v17.0.5","prerelease":false,"draft":false}]'
        with patch.object(surface, "fetch", return_value=releases):
            self.assertEqual(surface.api_version(), "17.0.5")

    def test_array_enum_and_status_changes(self):
        path = {"parameters": [{"name": "subject", "in": "query", "items": {"enum": ["issue"], "type": "string"}}],
                "responses": {"304": {}}}
        doc = {"paths": {"/notifications": {"get": path}}, "definitions": {}}
        before = list(surface.api_lines(doc))
        path["parameters"][0]["items"]["enum"].append("release")
        path["responses"] = {"403": {}}
        added = surface.api_diff(before, surface.api_lines(doc))[1]
        self.assertIn('"release"', added)
        self.assertIn("403:", added)

    def test_unknown_release(self):
        with self.assertRaises(ValueError):
            surface.api_surface("17.0.5/../../branch")


if __name__ == "__main__":
    unittest.main()
