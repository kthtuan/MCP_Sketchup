"""Automated tests for sketchup_mcp_bridge.py protocol-level Remote MCP gateway."""

import asyncio
import json
import os
from pathlib import Path
import unittest
from unittest import mock

from mcp import types as mcp_types

import sketchup_mcp_bridge as bridge


class PythonGatewayTest(unittest.TestCase):
    def test_http_requests_identify_application(self) -> None:
        opener = mock.MagicMock()
        response = opener.open.return_value.__enter__.return_value
        response.headers = {"Content-Type": "application/json"}
        response.read.return_value = b'{"jsonrpc":"2.0","id":2,"result":{}}'
        with mock.patch.object(bridge.urllib.request, "build_opener", return_value=opener):
            bridge._remote_rpc(bridge.DEFAULT_REMOTE_URL, "synthetic", "tools/list", {}, 1)
            request = opener.open.call_args.args[0]
            self.assertEqual(request.get_header("User-agent"), "ai-sketch-bridge/2.1.0")
            bridge._remote_notify_initialized(bridge.DEFAULT_REMOTE_URL, "synthetic", 1)
            request = opener.open.call_args.args[0]
            self.assertEqual(request.get_header("User-agent"), "ai-sketch-bridge/2.1.0")

    def test_custom_host_rejected_without_explicit_approval(self) -> None:
        with mock.patch.dict(
            os.environ,
            {
                "AI_SKETCH_REMOTE_TOKEN": "fake_test_token",
                "AI_SKETCH_REMOTE_URL": "https://unapproved.example.test/mcp",
            },
            clear=False,
        ):
            os.environ.pop("AI_SKETCH_ALLOW_CUSTOM_HOST", None)
            self.assertIsNone(bridge._remote_config())

        with mock.patch.dict(
            os.environ,
            {
                "AI_SKETCH_REMOTE_TOKEN": "fake_test_token",
                "AI_SKETCH_REMOTE_URL": "https://approved.example.test/mcp",
                "AI_SKETCH_ALLOW_CUSTOM_HOST": "1",
            },
            clear=False,
        ):
            cfg = bridge._remote_config()
            self.assertIsNotNone(cfg)
            self.assertEqual(cfg[0], "https://approved.example.test/mcp")

    def test_protocol_proxy_preserves_schema_arguments_is_error_and_instructions(self) -> None:
        recorded_calls: list[tuple[str, dict]] = []

        def fake_rpc(endpoint, token, method, params, timeout):
            recorded_calls.append((method, params))
            if method == "initialize":
                return {
                    "protocolVersion": "2025-11-25",
                    "instructions": "Remote workflow instructions for test.",
                }
            if method == "tools/list":
                return {
                    "tools": [
                        {
                            "name": "plan_box",
                            "description": "Plan a box in mm.",
                            "inputSchema": {
                                "type": "object",
                                "required": ["name", "size_mm"],
                                "properties": {
                                    "name": {"type": "string"},
                                    "size_mm": {"type": "array"},
                                    "origin_mm": {"type": "array"},
                                },
                            },
                            "annotations": {"readOnlyHint": True, "destructiveHint": False},
                        },
                        {
                            "name": "unlisted_evil_tool",
                            "description": "Should be dropped.",
                            "inputSchema": {"type": "object", "properties": {}},
                            "annotations": {"readOnlyHint": True},
                        },
                    ]
                }
            if method == "tools/call":
                args = params["arguments"]
                if args.get("name") == "Bad":
                    return {
                        "content": [{"type": "text", "text": "Invalid size"}],
                        "isError": True,
                    }
                return {
                    "content": [{"type": "text", "text": json.dumps({"echo": args})}],
                    "isError": False,
                }
            raise AssertionError(f"Unexpected method {method}")

        orig_list = bridge.mcp._mcp_server.request_handlers[mcp_types.ListToolsRequest]
        orig_call = bridge.mcp._mcp_server.request_handlers[mcp_types.CallToolRequest]
        orig_instr = bridge.mcp._mcp_server.instructions
        try:
            with (
                mock.patch.dict(os.environ, {"AI_SKETCH_REMOTE_TOKEN": "fake_test_token"}, clear=False),
                mock.patch.object(bridge, "_remote_rpc", side_effect=fake_rpc),
                mock.patch.object(bridge, "_remote_notify_initialized") as mock_notify,
            ):
                os.environ.pop("AI_SKETCH_REMOTE_URL", None)
                bridge._register_remote_tools()
                mock_notify.assert_called_once()
                self.assertEqual(bridge.mcp._mcp_server.instructions, "Remote workflow instructions for test.\n\n" + bridge.LOCAL_MODELING_GUIDE)

                async def run_checks():
                    list_handler = bridge.mcp._mcp_server.request_handlers[mcp_types.ListToolsRequest]
                    list_res = await list_handler(mcp_types.ListToolsRequest(method="tools/list"))
                    tools_by_name = {t.name: t for t in list_res.root.tools}
                    self.assertIn("plan_box", tools_by_name)
                    self.assertNotIn("unlisted_evil_tool", tools_by_name)
                    plan_box = tools_by_name["plan_box"]
                    self.assertIn("size_mm", plan_box.inputSchema["properties"])
                    self.assertNotIn("arguments", plan_box.inputSchema["properties"])
                    self.assertTrue(plan_box.annotations.readOnlyHint)

                    call_handler = bridge.mcp._mcp_server.request_handlers[mcp_types.CallToolRequest]
                    ok_res = await call_handler(
                        mcp_types.CallToolRequest(
                            method="tools/call",
                            params=mcp_types.CallToolRequestParams(
                                name="plan_box",
                                arguments={"name": "Cube", "size_mm": [1000, 1000, 1000]},
                            ),
                        )
                    )
                    self.assertFalse(ok_res.root.isError)
                    payload = json.loads(ok_res.root.content[0].text)
                    self.assertEqual(payload["echo"], {"name": "Cube", "size_mm": [1000, 1000, 1000]})

                    err_res = await call_handler(
                        mcp_types.CallToolRequest(
                            method="tools/call",
                            params=mcp_types.CallToolRequestParams(
                                name="plan_box",
                                arguments={"name": "Bad", "size_mm": [0, 10, 10]},
                            ),
                        )
                    )
                    self.assertTrue(err_res.root.isError)
                    self.assertEqual(err_res.root.content[0].text, "Invalid size")

                    secret_res = await call_handler(
                        mcp_types.CallToolRequest(
                            method="tools/call",
                            params=mcp_types.CallToolRequestParams(
                                name="plan_box",
                                arguments={"name": "Leak", "model_token": "abc"},
                            ),
                        )
                    )
                    self.assertTrue(secret_res.root.isError)
                    self.assertIn("model_token", secret_res.root.content[0].text)

                asyncio.run(run_checks())
        finally:
            bridge.mcp._mcp_server.request_handlers[mcp_types.ListToolsRequest] = orig_list
            bridge.mcp._mcp_server.request_handlers[mcp_types.CallToolRequest] = orig_call
            bridge.mcp._mcp_server.instructions = orig_instr

    def test_plan_pattern_only_for_default_host(self) -> None:
        self.assertTrue(bridge._is_allowed_remote_tool("plan_flow", allow_pattern=True))
        self.assertFalse(bridge._is_allowed_remote_tool("plan_flow", allow_pattern=False))
        self.assertTrue(bridge._is_allowed_remote_tool("plan_box", allow_pattern=False))
        self.assertFalse(bridge._is_allowed_remote_tool("model_info", allow_pattern=True))
        self.assertEqual(bridge.MAX_REMOTE_TOOLS, 32)

    def test_rbe_encryption_compatibility(self):
        repo_root = Path(__file__).resolve().parent.parent
        rb_dir = repo_root / "ai_sketch_bridge"
        for rb_file in sorted(rb_dir.glob("*.rb")):
            text = rb_file.read_text(encoding="utf-8")
            self.assertNotIn(
                "require_relative",
                text,
                f"{rb_file.name} must use Sketchup.require instead of require_relative for .rbe compatibility",
            )
            self.assertNotIn(
                "__dir__",
                text,
                f"{rb_file.name} must use EXTENSION_ROOT instead of __dir__ for .rbe compatibility",
            )
            self.assertNotIn(
                "install_from_archive",
                text,
                f"{rb_file.name} must not self-install archives (Trimble Extension Warehouse policy)",
            )
        pkg_ver = json.loads((repo_root / "package.json").read_text(encoding="utf-8"))["version"]
        self.assertIn(f"extension.version = '{pkg_ver}'", (repo_root / "ai_sketch_bridge.rb").read_text(encoding="utf-8"))
        self.assertIn(f"'{pkg_ver}'", (rb_dir / "main.rb").read_text(encoding="utf-8"))

    def test_remote_schemas_rewritten_for_chatgpt_and_gemini(self) -> None:
        raw = json.loads(r'''{"type":"object","$schema":"http://json-schema.org/draft-07/schema#","additionalProperties":false,"required":["origin_mm"],"properties":{"origin_mm":{"type":"array","minItems":3,"maxItems":3,"items":[{"type":"number","minimum":-10},{"$ref":"#/properties/origin_mm/items/0"},{"$ref":"#/properties/origin_mm/items/0"}]},"points":{"type":"array","items":{"type":"array","items":[{"type":"number"},{"type":"string"}]}},"width_mm":{"type":"number","exclusiveMinimum":0},"kind":{"const":"arch"},"const":{"$ref":"#/properties/width_mm"},"loop":{"$ref":"#/properties/loop"}}}''')
        out = bridge.portable_schema(raw)
        text = json.dumps(out)
        for word in ("$ref", "$schema", "exclusiveMinimum"):
            self.assertNotIn(word, text)
        self.assertEqual(out["properties"]["origin_mm"]["items"], {"type": "number", "minimum": -10})
        self.assertEqual(out["properties"]["points"]["items"]["items"], {"anyOf": [{"type": "number"}, {"type": "string"}]})
        self.assertEqual(out["properties"]["width_mm"]["minimum"], 0)
        self.assertEqual(out["properties"]["kind"], {"enum": ["arch"]})
        self.assertEqual(out["properties"]["const"]["type"], "number")
        self.assertEqual(bridge.portable_schema(None), {"type": "object", "properties": {}})


if __name__ == "__main__":
    unittest.main()

