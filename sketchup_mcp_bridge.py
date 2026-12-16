"""Local MCP tools for the AI Sketch Bridge SketchUp extension."""

import json
import os
import re
import time
import uuid
from pathlib import Path

from mcp.server.fastmcp import FastMCP
from pydantic import BaseModel, Field

ROOT = Path.home() / ".ai_sketch_bridge"
SESSION_NAME = re.compile(r"[0-9a-f]{32}")
mcp = FastMCP("AI Sketch Bridge")


class Box(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    origin_mm: tuple[float, float, float] = Field(description="World X/Y/Z of the bottom corner in mm.")
    size_mm: tuple[float, float, float] = Field(description="Positive size along world X/Y/Z in mm.")


def active_session() -> Path:
    sessions = []
    if ROOT.is_dir():
        for candidate in ROOT.iterdir():
            if not SESSION_NAME.fullmatch(candidate.name):
                continue
            try:
                age = time.time() - (candidate / "alive").stat().st_mtime
            except FileNotFoundError:
                continue
            if age < 15:
                sessions.append(candidate)
    if len(sessions) != 1:
        raise RuntimeError("Start the bridge in exactly one SketchUp window and close any open review dialog.")
    return sessions[0]


def exchange(tool: str, timeout: float, **arguments) -> dict:
    session = active_session()
    request_id = uuid.uuid4().hex
    pending = session / f"{request_id}.request"
    temporary = session / f"{request_id}.sending"
    response = session / f"{request_id}.response"
    deadline = time.time() + timeout
    wall_limit = time.monotonic() + timeout
    try:
        temporary.write_text(
            json.dumps({"tool": tool, "deadline": deadline, **arguments}, allow_nan=False),
            encoding="utf-8",
        )
        os.replace(temporary, pending)
        while time.monotonic() < wall_limit:
            try:
                result = json.loads(response.read_text(encoding="utf-8"))
            except FileNotFoundError:
                time.sleep(0.1)
                continue
            if not result["ok"]:
                raise RuntimeError(result["error"])
            return result["result"]
        raise TimeoutError("SketchUp did not respond in time. Inspect the model before retrying.")
    finally:
        for path in (temporary, pending, response):
            path.unlink(missing_ok=True)


@mcp.tool()
def model_info() -> dict:
    """Read the active model and get the model_token required for editing."""
    return exchange("model_info", 8)


@mcp.tool()
def create_boxes(model_token: str, boxes: list[Box]) -> dict:
    """Create 1–12 named solid box groups at world coordinates after local confirmation.
    Use model_info first. Send dimensions in mm. Do not retry blindly after a timeout.
    """
    if not 1 <= len(boxes) <= 12:
        raise ValueError("Send between 1 and 12 boxes.")
    return exchange("create_boxes", 45, model_token=model_token,
                    boxes=[box.model_dump(mode="json") for box in boxes])


if __name__ == "__main__":
    mcp.run(transport="stdio")
