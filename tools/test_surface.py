import unittest
from unittest.mock import patch

import surface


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

    def test_recorded_release(self):
        with patch.object(surface, "api_version", return_value=surface.API_RECORD.read_text().splitlines()[0]):
            self.assertFalse(surface.compare("forgejo")[0])

    def test_unknown_release(self):
        with self.assertRaises(ValueError):
            surface.api_surface("17.0.5/../../branch")


if __name__ == "__main__":
    unittest.main()
