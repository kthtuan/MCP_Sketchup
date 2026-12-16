"""Local MCP tools for the AI Sketch Bridge SketchUp extension."""

import json
import os
import re
import time
import uuid
from pathlib import Path
from typing import Literal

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


def session_meta(session: Path) -> dict | None:
    meta_path = session / "meta.json"
    try:
        if meta_path.is_symlink() or not meta_path.is_file():
            return None
        if meta_path.stat().st_size > 16_384:
            return None
        data = json.loads(meta_path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def unsupported_tool_message(tool: str, running_version: str | None = None) -> str:
    ver = f" (running v{running_version})" if running_version else ""
    return (
        f"SketchUp is running an older AI Sketch Bridge extension in memory{ver} "
        f"that does not support '{tool}'. Install the latest RBZ and select "
        "Extensions > AI Sketch Bridge > Reload bridge (or restart SketchUp)."
    )


def exchange(tool: str, timeout: float, **arguments) -> dict:
    session = active_session()
    meta = session_meta(session)
    if meta is not None and isinstance(meta.get("tools"), list) and tool not in meta["tools"]:
        raise RuntimeError(unsupported_tool_message(tool, meta.get("extension_version")))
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
                error = result["error"]
                if error == "Unknown tool.":
                    raise RuntimeError(unsupported_tool_message(tool))
                raise RuntimeError(error)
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


class ExtrusionProfile(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    origin_mm: tuple[float, float, float]
    plane: Literal["XY", "XZ", "YZ"]
    points_mm: list[tuple[float, float]] = Field(min_length=3, max_length=96)
    depth_mm: float = Field(ge=1, le=1_000_000)
    rgb: tuple[int, int, int] | None = None


@mcp.tool()
def create_extrusions(model_token: str, profiles: list[ExtrusionProfile]) -> dict:
    """Draw closed profiles and extrude them as editable groups after confirmation.

    Coordinates are in mm. XY uses +X/+Y and extrudes along +Z.
    XZ uses +X/+Z and extrudes along +Y. YZ uses +Y/+Z and extrudes along +X.
    Omit the closing vertex. Call model_info first.
    """
    if not 1 <= len(profiles) <= 12:
        raise ValueError("Send between 1 and 12 profiles.")
    return exchange("create_extrusions", 45, model_token=model_token,
                    profiles=[profile.model_dump(mode="json", exclude_none=True) for profile in profiles])


if __name__ == "__main__":
    mcp.run(transport="stdio")
