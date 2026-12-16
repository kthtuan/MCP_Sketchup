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


class MaterialSpec(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=64)
    rgb: tuple[int, int, int] | None = None
    texture: str | None = Field(default=None, min_length=1, max_length=128)
    size_mm: tuple[float, float] | None = None
    alpha: float | None = Field(default=None, ge=0.0, le=1.0)


class Box(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    origin_mm: tuple[float, float, float] = Field(description="World X/Y/Z of the bottom corner in mm.")
    size_mm: tuple[float, float, float] = Field(description="Positive size along world X/Y/Z in mm.")
    rotation_z_deg: float | None = Field(default=None, ge=-360, le=360)
    rotate_deg: tuple[float, float, float] | None = None
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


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
def list_materials() -> dict:
    """List materials in the active SketchUp model and texture images in ~/.ai_sketch_bridge/materials/."""
    return exchange("list_materials", 8)


@mcp.tool()
def list_entities(
    limit: int = 100,
    name_contains: str | None = None,
    only_selected: bool = False,
) -> dict:
    """List top-level Groups/ComponentInstances (or only_selected) with bounds_mm and grouped summary."""
    payload: dict = {"limit": limit, "only_selected": only_selected}
    if name_contains is not None:
        payload["name_contains"] = name_contains
    return exchange("list_entities", 8, **payload)


@mcp.tool()
def inspect_entities(target_ids: list[str] | None = None) -> dict:
    """Deep-inspect selected Groups/ComponentInstances (or up to 12 target_ids): bounds, rotation,
    nested materials, direct children, horizontal Z levels, and major vertical/chamfered faces.
    """
    payload: dict = {}
    if target_ids is not None:
        payload["target_ids"] = target_ids
    return exchange("inspect_entities", 15, **payload)


@mcp.tool()
def capture_view(
    filename: str | None = None,
    width: int = 1280,
    height: int = 720,
    zoom_to_ids: list[str] | None = None,
) -> dict:
    """Export the SketchUp viewport to ~/.ai_sketch_bridge/captures/ for visual verification."""
    payload: dict = {"width": width, "height": height}
    if filename is not None:
        payload["filename"] = filename
    if zoom_to_ids is not None:
        payload["zoom_to_ids"] = zoom_to_ids
    return exchange("capture_view", 15, **payload)


@mcp.tool()
def create_boxes(
    model_token: str,
    boxes: list[Box],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Create 1–12 named solid box groups at world coordinates after local confirmation."""
    if not 1 <= len(boxes) <= 12:
        raise ValueError("Send between 1 and 12 boxes.")
    payload: dict = {
        "model_token": model_token,
        "boxes": [box.model_dump(mode="json", exclude_none=True) for box in boxes],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("create_boxes", 45, **payload)


class ExtrusionProfile(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    origin_mm: tuple[float, float, float]
    plane: Literal["XY", "XZ", "YZ"]
    points_mm: list[tuple[float, float]] = Field(min_length=3, max_length=96)
    depth_mm: float = Field(ge=1, le=1_000_000)
    rotation_z_deg: float | None = Field(default=None, ge=-360, le=360)
    rotate_deg: tuple[float, float, float] | None = None
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def create_extrusions(
    model_token: str,
    profiles: list[ExtrusionProfile],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Draw closed profiles and extrude them as editable groups after confirmation."""
    if not 1 <= len(profiles) <= 12:
        raise ValueError("Send between 1 and 12 profiles.")
    payload: dict = {
        "model_token": model_token,
        "profiles": [profile.model_dump(mode="json", exclude_none=True) for profile in profiles],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("create_extrusions", 45, **payload)


class MeshSpec(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    vertices_mm: list[tuple[float, float, float]] = Field(min_length=3, max_length=512)
    faces: list[list[int]] = Field(min_length=1, max_length=512)
    smooth_angle_deg: float | None = Field(default=None, ge=0, le=180)
    require_solid: bool = False
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def create_mesh(
    model_token: str,
    meshes: list[MeshSpec],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Create 1–8 true 3D polygon meshes/solids (sloped roofs, gables, chamfers, polyhedra)."""
    if not 1 <= len(meshes) <= 8:
        raise ValueError("Send between 1 and 8 meshes.")
    payload: dict = {
        "model_token": model_token,
        "meshes": [m.model_dump(mode="json", exclude_none=True) for m in meshes],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("create_mesh", 45, **payload)


class FollowMeSweep(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    path_3d_mm: list[tuple[float, float, float]] = Field(min_length=2, max_length=128)
    closed: bool = False
    profile_2d_mm: list[tuple[float, float]] = Field(min_length=3, max_length=96)
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def follow_me(
    model_token: str,
    sweeps: list[FollowMeSweep],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Sweep 1–8 2D cross-section profiles along 3D paths using SketchUp Follow Me."""
    if not 1 <= len(sweeps) <= 8:
        raise ValueError("Send between 1 and 8 sweeps.")
    payload: dict = {
        "model_token": model_token,
        "sweeps": [s.model_dump(mode="json", exclude_none=True) for s in sweeps],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("follow_me", 45, **payload)


class BooleanOp(BaseModel):
    operation: Literal["subtract", "trim", "union", "intersect"]
    target_id: str | None = Field(default=None, min_length=1, max_length=64)
    target_name: str | None = Field(default=None, min_length=1, max_length=64)
    tool_id: str | None = Field(default=None, min_length=1, max_length=64)
    tool_name: str | None = Field(default=None, min_length=1, max_length=64)
    result_name: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def boolean_solid(model_token: str, operations: list[BooleanOp]) -> dict:
    """Run 1–16 SketchUp Pro Solid Tools boolean ops (subtract, trim, union, intersect)."""
    if not 1 <= len(operations) <= 16:
        raise ValueError("Send between 1 and 16 boolean operations.")
    return exchange(
        "boolean_solid",
        45,
        model_token=model_token,
        operations=[op.model_dump(mode="json", exclude_none=True) for op in operations],
    )


class MaterialAssignment(BaseModel):
    target_id: str | None = Field(default=None, min_length=1, max_length=64)
    target_name: str | None = Field(default=None, min_length=1, max_length=64)
    material: MaterialSpec
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def apply_materials(model_token: str, assignments: list[MaterialAssignment]) -> dict:
    """Apply named materials, texture maps (from ~/.ai_sketch_bridge/materials/), and optional tags
    to 1–64 existing groups matched by target_id or target_name.
    """
    if not 1 <= len(assignments) <= 64:
        raise ValueError("Send between 1 and 64 assignments.")
    return exchange(
        "apply_materials",
        45,
        model_token=model_token,
        assignments=[item.model_dump(mode="json", exclude_none=True) for item in assignments],
    )


@mcp.tool()
def group_entities(
    model_token: str,
    group_name: str,
    target_ids: list[str] | None = None,
    target_names: list[str] | None = None,
    tag: str | None = None,
    as_component: bool = False,
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Wrap existing entities into a single named Group or reusable Component after confirmation."""
    if not target_ids and not target_names:
        raise ValueError("Provide target_ids or target_names.")
    payload: dict = {"model_token": model_token, "group_name": group_name, "as_component": as_component}
    if target_ids:
        payload["target_ids"] = target_ids
    if target_names:
        payload["target_names"] = target_names
    if tag is not None:
        payload["tag"] = tag
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("group_entities", 45, **payload)


class TransformOp(BaseModel):
    target_id: str | None = Field(default=None, min_length=1, max_length=64)
    target_name: str | None = Field(default=None, min_length=1, max_length=64)
    translate_mm: tuple[float, float, float] | None = None
    rotate_z_deg: float | None = Field(default=None, ge=-360, le=360)
    rotate_deg: tuple[float, float, float] | None = None
    mirror: Literal["X", "Y", "Z"] | None = None
    scale: tuple[float, float, float] | None = None
    pivot_mm: tuple[float, float, float] | None = None


@mcp.tool()
def transform_entities(model_token: str, operations: list[TransformOp]) -> dict:
    """Move, 3D-rotate, mirror, and/or scale 1–32 Groups/ComponentInstances after confirmation."""
    if not 1 <= len(operations) <= 32:
        raise ValueError("Send between 1 and 32 transform operations.")
    return exchange(
        "transform_entities",
        45,
        model_token=model_token,
        operations=[op.model_dump(mode="json", exclude_none=True) for op in operations],
    )


class LinearArray(BaseModel):
    count: int = Field(ge=2, le=64)
    step_mm: tuple[float, float, float]
    step_rotate_z_deg: float | None = Field(default=None, ge=-360, le=360)


class CloneItem(BaseModel):
    source_id: str | None = Field(default=None, min_length=1, max_length=64)
    source_name: str | None = Field(default=None, min_length=1, max_length=64)
    name: str | None = Field(default=None, min_length=1, max_length=64)
    translate_mm: tuple[float, float, float] | None = None
    place_min_mm: tuple[float, float, float] | None = None
    rotate_z_deg: float | None = Field(default=None, ge=-360, le=360)
    rotate_deg: tuple[float, float, float] | None = None
    mirror: Literal["X", "Y", "Z"] | None = None
    scale: tuple[float, float, float] | None = None
    linear_array: LinearArray | None = None
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def clone_entities(
    model_token: str,
    clones: list[CloneItem],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Clone 1–32 existing Groups/Components with 3D rotation, mirror, scale, and linear_array."""
    if not 1 <= len(clones) <= 32:
        raise ValueError("Send between 1 and 32 clone items.")
    payload: dict = {
        "model_token": model_token,
        "clones": [c.model_dump(mode="json", exclude_none=True) for c in clones],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("clone_entities", 45, **payload)


@mcp.tool()
def delete_entities(
    model_token: str,
    target_ids: list[str] | None = None,
    target_names: list[str] | None = None,
) -> dict:
    """Delete 1–128 Groups/ComponentInstances matched by target_ids or target_names (undoable)."""
    if not target_ids and not target_names:
        raise ValueError("Provide target_ids or target_names.")
    payload: dict = {"model_token": model_token}
    if target_ids:
        payload["target_ids"] = target_ids
    if target_names:
        payload["target_names"] = target_names
    return exchange("delete_entities", 45, **payload)


class ComponentPlacement(BaseModel):
    file: str = Field(min_length=1, max_length=128)
    origin_mm: tuple[float, float, float]
    name: str | None = Field(default=None, min_length=1, max_length=64)
    rotate_z_deg: float | None = Field(default=None, ge=-360, le=360)
    rotate_deg: tuple[float, float, float] | None = None
    mirror: Literal["X", "Y", "Z"] | None = None
    scale: tuple[float, float, float] | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def place_component(
    model_token: str,
    placements: list[ComponentPlacement],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
) -> dict:
    """Load and place 1–16 local .skp components from ~/.ai_sketch_bridge/components/."""
    if not 1 <= len(placements) <= 16:
        raise ValueError("Send between 1 and 16 placements.")
    payload: dict = {
        "model_token": model_token,
        "placements": [p.model_dump(mode="json", exclude_none=True) for p in placements],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("place_component", 45, **payload)


if __name__ == "__main__":
    mcp.run(transport="stdio")
