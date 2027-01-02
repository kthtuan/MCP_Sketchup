"""Local MCP tools and optional stateless Remote MCP gateway for AI Sketch Bridge.

Offline with zero network calls when AI_SKETCH_REMOTE_TOKEN is not set.
When configured, only allowlisted read-only remote tools are forwarded over HTTPS (TLS 1.2+),
and local model_token / session data is never sent remotely.
"""

import json
import math
import os
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Annotated, Any, Literal

from mcp import types as mcp_types
from mcp.server.fastmcp import FastMCP
from pydantic import BaseModel, ConfigDict, Field

ROOT = Path.home() / ".ai_sketch_bridge"
SESSION_NAME = re.compile(r"[0-9a-f]{32}")
DEFAULT_REMOTE_URL = "https://mcp.ktsdata.com/mcp"
LOCAL_TOOLS = frozenset({
    "model_info", "list_materials", "list_entities", "inspect_entities", "capture_view",
    "create_boxes", "create_extrusions", "create_walls", "create_finishes", "hide_seams", "edit_openings", "fit_to_part", "place_doors", "create_mesh", "follow_me", "boolean_solid",
    "apply_materials", "group_entities", "transform_entities", "clone_entities",
    "delete_entities", "place_component", "read_drawing", "check_clashes",
    "check_model", "create_section", "update_section", "create_scene_set", "create_build_scenes", "create_key_board",
    "place_entourage", "run_ruby", "extrude_svg", "save_project", "read_project", "crop_image",
    "cover_doors", "read_plan2d", "edit_plan2d", "find_objects", "place_objects", "annotate_plans",
})
ALLOWED_REMOTE_TOOLS = frozenset({
    "remote_status", "plan_box", "plan_hip_roof", "plan_opening", "plan_molding",
    "plan_stair", "plan_lathe", "plan_loft", "check_assembly",
})
REMOTE_PLAN_TOOL_PATTERN = re.compile(r"^plan_[a-z][a-z0-9_]{1,58}$")
MAX_REMOTE_TOOLS = 32


def portable_schema(schema: object) -> dict:
    """Rewrite a remote tool schema into the plain subset every MCP client accepts.

    Remote planners use draft-07 tuple ``items`` arrays and ``$ref`` pointers; ChatGPT and
    Gemini-based apps silently drop tools whose schema contains them.
    """
    if not isinstance(schema, dict):
        return {"type": "object", "properties": {}}
    root = schema

    def lookup(ref: object):
        if not isinstance(ref, str) or not ref.startswith("#"):
            return None
        node: object = root
        for raw in [p for p in ref[1:].split("/") if p]:
            key = raw.replace("~1", "/").replace("~0", "~")
            if isinstance(node, list) and key.isdigit() and int(key) < len(node):
                node = node[int(key)]
            elif isinstance(node, dict) and key in node:
                node = node[key]
            else:
                return None
        return node if isinstance(node, dict) else None

    def walk(node: object, depth: int, refs: tuple, props: bool = False) -> object:
        if isinstance(node, list):
            return [walk(v, depth + 1, refs) for v in node]
        if not isinstance(node, dict):
            return node
        if depth > 64:
            return {}
        if props:  # a map of property names: every value is a schema, no keyword here
            return {k: walk(v, depth + 1, refs) for k, v in node.items()}
        if isinstance(node.get("$ref"), str):
            ref = node["$ref"]
            target = None if ref in refs else lookup(ref)
            rest = {k: v for k, v in node.items() if k != "$ref"}
            return walk({**(target or {}), **rest}, depth + 1, refs + (ref,))
        out = {
            k: walk(v, depth + 1, refs, k in ("properties", "patternProperties"))
            for k, v in node.items()
            if k not in ("$schema", "definitions", "$defs")
        }
        if isinstance(out.get("items"), list):
            parts = out["items"]
            n = len(parts)
            same = all(json.dumps(p, sort_keys=True) == json.dumps(parts[0], sort_keys=True) for p in parts)
            out["items"] = {} if n == 0 else (parts[0] if same else {"anyOf": parts})
            out.setdefault("minItems", n)
            if "maxItems" not in out and out.get("additionalItems") is False:
                out["maxItems"] = n
            out.pop("additionalItems", None)
        for ex, plain in (("exclusiveMinimum", "minimum"), ("exclusiveMaximum", "maximum")):
            if isinstance(out.get(ex), (int, float)) and not isinstance(out.get(ex), bool):
                out.setdefault(plain, out[ex])
                out.pop(ex)
        if "const" in out:
            out["enum"] = [out.pop("const")]
        return out

    result = walk(root, 0, ())
    if isinstance(result, dict):
        result.setdefault("type", "object")
        return result
    return {"type": "object", "properties": {}}


def _is_allowed_remote_tool(name: object, allow_pattern: bool = True) -> bool:
    """plan_* names beyond the static allowlist are accepted only from the default host."""
    return (
        isinstance(name, str)
        and name not in LOCAL_TOOLS
        and (name in ALLOWED_REMOTE_TOOLS or (allow_pattern and bool(REMOTE_PLAN_TOOL_PATTERN.match(name))))
    )
FORBIDDEN_REMOTE_KEYS = frozenset({
    "model_token", "session", "session_id", "session_dir", "local_session",
})
LOCAL_TOKEN_PATTERN = re.compile(r"\b[0-9a-f]{32}:[0-9]+\b")
_REMOTE_PROTOCOL_VERSION: str | None = None
_REMOTE_REQ_ID = 1
_STATIC_REMOTE_INSTRUCTIONS = (
    "AI Sketch Bridge provides 21 local SketchUp tools and optional read-only remote planning tools. "
    "Always start with model_info to inspect installed_extensions and tags_summary automatically; "
    "tag every created Group/Component, reusing existing tags or calling setup_tags with preset \"ifc_bim\" first if none exist. "
    "Nest geometry for section hatching: innermost group per material tagged with a tags_summary.material_tags name (m_* convention, e.g. m_brick#1, m_concrete#1), inside an element group (A-WALL, S-SLAB), inside a storey group (LVL-01); intermediate groups stay Untagged. "
    "Remote tools return data recipes only; apply geometry locally with model_token after SketchUp confirmation."
)
LOCAL_MODELING_GUIDE = (
    "Modeling guide (local): pick the tool by shape, not by habit. Plain rectangular block: create_boxes. Folded, angled, L/U-shaped or chamfered part, frame with openings, arch: create_extrusions with its plan or elevation profile, or extrude_svg with a traced SVG path. Sloped roof or face: plan_hip_roof or create_mesh. Ledge, cornice, handrail: follow_me or plan_molding. Cut-out: boolean_solid. End of a bar, beam, truss member or wall that meets a curved or sloped part: build it a little long, then fit_to_part. Many repeated slats, fins or panels: run_ruby when the user allows it. Doors and windows: place_doors fills the openings of walls with a type from plan_doors; plan_door_window or plan_arch_opening for one read from a detail. Trees and plants: place_entourage. Building from a photo or render: 1) trace the facade, and the plan of every folded or projecting part, as SVG at real scale; 2) list every part with its plan shape (box, folded, angled, sloped, curved), projection or depth and material; 3) show both to the user and wait for approval; 4) build; 5) capture_view from the photo's angle and list what still differs, then fix it; 6) check_model. Keep floors as LVL-xx groups and every part a named, tagged group with an m_* material tag on its innermost group."
)
mcp = FastMCP("AI Sketch Bridge", instructions=LOCAL_MODELING_GUIDE)


class SurfacePattern(BaseModel):
    model_config = ConfigDict(extra="forbid")
    kind: Literal["tile", "brick", "stone", "wood", "roof"]
    style: Literal["flat", "wave", "glazed", "interlocking", "barrel", "fish_scale", "pointed", "slate", "shingle", "sheet", "seam"] | None = None
    mix_rgb: list[tuple[int, int, int]] | None = Field(default=None, min_length=1, max_length=5)
    size_mm: tuple[float, float] | None = None
    joint_mm: float | None = Field(default=None, ge=0, le=50)
    joint_rgb: tuple[int, int, int] | None = None
    bond: Literal["grid", "half", "third"] | None = None
    turn: bool | None = None


class MaterialSpec(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=64)
    rgb: tuple[int, int, int] | None = None
    texture: str | None = Field(default=None, min_length=1, max_length=128)
    size_mm: tuple[float, float] | None = None
    alpha: float | None = Field(default=None, ge=0.0, le=1.0)
    pattern: SurfacePattern | None = Field(default=None, description="A picture of real pieces drawn for this size, starting at the lower left corner of the part: tile, brick, stone, wood boards or roof tiles. size_mm is the piece, along its row and across it (usual: tile 600x600, brick 220x60, stone 600x300, wood 1200x120, roof 300x340); for a roof the style gives the covering: flat or wave concrete tiles, glazed, interlocking clay tiles (22 to the square metre), barrel (half-round covers and pans), fish_scale, pointed, slate, shingle (bitumen), sheet (ribbed metal), seam (standing seam), each with its usual visible size; mix_rgb adds up to 5 more colours spread over the pieces; bond grid, half or third shifts the rows; turn runs them the other way. rgb of the material is the colour of the pieces, joint_rgb that of the joints. Ask the user for the size of the pieces or say which usual one you took. For a photo of a real product use texture with size_mm.")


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


REQUEST_ID_PATTERN = re.compile(r"[0-9a-f]{32}")
REQUEST_ID_HELP = (
    "Optional. Only to send again a request that timed out: pass the request id named in the error. "
    "SketchUp then returns the old receipt instead of building it a second time."
)


def edit_timeout_message(request_id: str, seconds: float) -> str:
    return (
        f"SketchUp did not answer within {int(seconds)} s. Request id: {request_id}. Usually this is not a failure: a Yes/No box is open in SketchUp and still works, so ask the user to answer it. Do not send this command again. "
        f'Call model_info with receipt_id "{request_id}": committed means it was built (continue from created_ids), '
        "rolled_back means nothing was built, started means it is still running (wait and look again), waiting_for_user means a Yes/No box is open in SketchUp (ask the user to answer it; it does not expire), "
        f'not_found means it never reached SketchUp. To resend anyway, pass request_id "{request_id}" so it cannot be built twice.'
    )


def exchange(tool: str, timeout: float, request_id: str | None = None, **arguments) -> dict:
    session = active_session()
    meta = session_meta(session)
    if meta is not None and isinstance(meta.get("tools"), list) and tool not in meta["tools"]:
        raise RuntimeError(unsupported_tool_message(tool, meta.get("extension_version")))
    edit = "model_token" in arguments
    if request_id is not None and (not edit or not isinstance(request_id, str) or not REQUEST_ID_PATTERN.fullmatch(request_id)):
        raise ValueError("request_id must be 32 lowercase hex characters, as named in the timeout error.")
    file_id = uuid.uuid4().hex
    if edit:
        arguments["request_id"] = request_id or file_id
    pending = session / f"{file_id}.request"
    temporary = session / f"{file_id}.sending"
    response = session / f"{file_id}.response"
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
        if edit:
            raise TimeoutError(edit_timeout_message(arguments["request_id"], timeout))
        raise TimeoutError("SketchUp did not respond in time. Inspect the model before retrying.")
    finally:
        for path in (temporary, pending, response):
            path.unlink(missing_ok=True)


@mcp.tool()
def model_info(receipt_id: str | None = None) -> dict:
    """Read the active model and get the model_token required for editing. receipt_id: the request id named in a timeout error; the answer's receipt says whether that edit was committed (with created_ids), rolled_back, still started, waiting_for_user (a Yes/No box is open in SketchUp), or not_found (it never reached SketchUp and built nothing)."""
    if receipt_id is None:
        return exchange("model_info", 8)
    if not isinstance(receipt_id, str) or not REQUEST_ID_PATTERN.fullmatch(receipt_id):
        raise ValueError("receipt_id must be 32 lowercase hex characters.")
    return exchange("model_info", 8, receipt_id=receipt_id)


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
def check_clashes(
    target_ids: list[str] | None = None,
    tolerance_mm: float = Field(default=1.0, ge=0.1, le=100),
    limit: int = Field(default=50, ge=1, le=200),
) -> dict:
    """Find solids that run into each other (a stair tread through a wall, a window on a solid wall, overlapping walls). Read-only. Measures each overlap with SketchUp Pro solid intersection on temporary copies and returns volume_mm3, overlap box and both parts with id, path and tag. Touching faces thinner than tolerance_mm are ignored. target_ids limits the check to the parts inside those placed instances (other copies of the same component elsewhere are not targets) against the whole model. The temporary copies live in an operation that is always undone: the file is not marked modified and nothing enters Undo, but other extensions watching the model may see a scratch group added and removed."""
    payload: dict = {"tolerance_mm": tolerance_mm, "limit": limit}
    if target_ids is not None:
        payload["target_ids"] = target_ids[:64]
    return exchange("check_clashes", 40, **payload)


@mcp.tool()
def check_model(limit: int = Field(default=50, ge=1, le=200)) -> dict:
    """Check the model before making sections or handing it over. Read-only. Lists parts that are not solid, closed parts whose faces point inwards, parts with no tag on them or any group above, faces loose beside nested groups, and edges that only split a flat face, each with id, path and tag. It also checks doors and windows (A-DOOR/A-WINDOW tags, Frame/Mullion/Transom/Glass names): bars or glass outside the depth of their frame, bars running past their frame and bars with no frame; then rebuild that opening with plan_arch_opening or plan_opening. It lists mouldings grouped inside a wall, door or window (keep each one a group of its own) and top-level groups with no name. It also checks joints on the real faces (5 mm tolerance, each row with the measured distance_mm): railing balusters whose top misses the handrail or whose foot misses the tread or slab, neighbouring parts 5-50 mm apart, parts hanging with nothing under or beside them within 300 mm, soil or water not touching its container on every side, and railings with no floor under them. plan_check compares every wall, column and opening built with create_walls with the plan it was built from: what moved, changed size, is missing or was added. standard tells how the model is organised, apart from faults: parts with no m_* material tag, no name, outside a storey group, and colours on walls, beams, columns or slabs that belong on a finish."""
    return exchange("check_model", 40, limit=limit)


@mcp.tool()
def inspect_entities(target_ids: list[str] | None = None) -> dict:
    """Deep-inspect selected Groups/ComponentInstances (or up to 12 target_ids): bounds, rotation,
    nested materials, direct children, horizontal Z levels, and major vertical/chamfered faces.
    """
    payload: dict = {}
    if target_ids is not None:
        payload["target_ids"] = target_ids
    return exchange("inspect_entities", 15, **payload)


class CaptureView(BaseModel):
    model_config = ConfigDict(extra="forbid")
    name: str | None = Field(default=None, pattern=r"^[A-Za-z0-9_-]{1,32}$")
    preset: Literal["front", "back", "left", "right", "top", "front_left", "front_right", "back_left", "back_right"] | None = None
    eye_mm: tuple[float, float, float] | None = None
    target_mm: tuple[float, float, float] | None = None
    perspective: bool | None = None
    fov_deg: float | None = Field(default=None, ge=10, le=100)
    hide_tags: list[str] | None = Field(default=None, max_length=64)
    zoom_to_ids: list[str] | None = Field(default=None, min_length=1, max_length=64)


class HousePart(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)
    id: str = Field(min_length=1, max_length=64)
    type: str = Field(min_length=1, max_length=32)
    storey: int | None = Field(default=None, ge=1, le=60)
    x_from: float | None = None
    x_to: float | None = None
    y_from: float | None = None
    y_to: float | None = None
    in_: str | None = Field(default=None, alias="in", min_length=1, max_length=64)
    base_mm: float | None = None
    height_mm: float | None = None
    top_points_mm: list[tuple[float, float]] | None = Field(default=None, min_length=2, max_length=40)
    arch_rise_mm: float | None = Field(default=None, ge=0)
    round: bool | None = None
    top_mm: float | None = None
    points_mm: list[tuple[float, float]] | None = Field(default=None, min_length=3, max_length=200)
    holes_mm: list[list[tuple[float, float]]] | None = Field(default=None, max_length=20)
    from_: str | None = Field(default=None, alias="from", max_length=64)
    note: str | None = Field(default=None, max_length=400)


class StoreyHeights(BaseModel):
    model_config = ConfigDict(extra="forbid")
    storey: int = Field(ge=1, le=60)
    name: str | None = Field(default=None, min_length=1, max_length=64)
    base_mm: float
    top_mm: float


class BlindingLayer(BaseModel):
    model_config = ConfigDict(extra="forbid")
    thick_mm: float = Field(ge=20, le=500)
    edge_mm: float = Field(ge=0, le=1000)
    plot_mm: tuple[float, float, float, float] | None = None


class LintelSize(BaseModel):
    model_config = ConfigDict(extra="forbid")
    height_mm: float = Field(ge=50, le=1000)
    bearing_mm: float = Field(ge=0, le=1000)


class OpeningDefaults(BaseModel):
    model_config = ConfigDict(extra="forbid")
    door_height_mm: float | None = None
    window_base_mm: float | None = None
    window_height_mm: float | None = None


@mcp.tool()
def create_walls(
    model_token: str,
    parts: list[HousePart] = Field(min_length=1, max_length=400),
    storeys: list[StoreyHeights] = Field(min_length=1, max_length=60),
    defaults: OpeningDefaults | None = None,
    origin_mm: tuple[float, float] | None = None,
    parent_path: list[str] | None = Field(default=None, min_length=1, max_length=6),
    wall_tag: str | None = Field(default=None, min_length=1, max_length=64),
    column_tag: str | None = Field(default=None, min_length=1, max_length=64),
    wall_material: MaterialSpec | None = None,
    column_material: MaterialSpec | None = None,
    beam_tag: str | None = Field(default=None, min_length=1, max_length=64),
    slab_tag: str | None = Field(default=None, min_length=1, max_length=64),
    beam_material: MaterialSpec | None = None,
    slab_material: MaterialSpec | None = None,
    fit: bool | None = None,
    slab_joint: Literal["between_beams", "over_beams"] | None = None,
    blinding: BlindingLayer | None = None,
    lintels: LintelSize | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Build all walls, columns, beams and slabs of a house in one call, openings cut in, storeys stacked, straight from the parts that read_drawing mode recognize returns or that plan_project keeps (up to 400 parts, one question to the user, one Undo). Pass the parts as they are: walls and columns with x_from, x_to, y_from, y_to in mm; doors, windows and openings with in = the id of their wall. storeys gives for each storey base_mm (where its walls start, the finished floor) and top_mm (underside of the slab or beam above). An opening takes its own base_mm and height_mm, counted from the floor of its storey, else defaults; arch_rise_mm gives it an arched head (half its width = half round, height_mm is to the crown) and round: true makes a circle. A wall may have its own base_mm, height_mm, or top_points_mm [[distance from its left or front end, height], ...] for a stepped or sloped top. Beams and slabs go in the same list and hang from the floor they carry: a slab of storey 2 has its top at base_mm of storey 2 (top_mm shifts it, e.g. -50 under a screed), height_mm is its thickness, points_mm and holes_mm give an outline that is not a rectangle and stair holes; a beam has its box in plan and height_mm = its depth from the top of the slab, as written 200x400 on drawings. A roof slab needs a storey of its own. With a beam or slab in the list the parts are made to meet (fit): columns run through, beams stop at columns and deeper beams, every slab is divided into the fields between the beams and lies level with them, walls are cut at columns and end under the beam or slab above, unless they have height_mm or top_points_mm. slab_joint over_beams keeps a slab whole on top of its beams. The foundation has types of its own: footing and ground_beam (top_mm and height_mm), plinth (bricks on a ground beam: base_mm and height_mm); put them in a storey of their own, such as name MONG with the base_mm of the ground floor, levels counted from there, negative below. blinding lays lean concrete under all of them: thick_mm, edge_mm past the edges, plot_mm [x_from, y_from, x_to, y_to] where it must stop. lintels lays a concrete lintel over every straight opening, as a part of its own set into the wall: height_mm, bearing_mm on each side; edit_openings moves it with the opening. Sizes of the foundation and of lintels come from the structural drawing or the user, never from you. fit: true does the same for walls and columns alone. Give all parts of a house in one call, or parts drawn before are not taken into account. Heights are not in a floor plan: get them from the user or a section before calling. Everything is checked first; if a part does not fit, nothing is drawn and every problem is listed. Returns the measured box of each part (built) for plan_project, and keeps the plan in the model so check_model and read_project can compare the walls with it later. Other types are listed in not_built. Storeys, kinds and materials are grouped and tagged by themselves (LVL-xx, A-WALL, A-PLINTH or S-*, m_brick or m_concrete); leave the frame without colours, they come with create_finishes."""
    dump = lambda m: m.model_dump(mode="json", exclude_none=True, by_alias=True)
    payload: dict = {"model_token": model_token, "parts": [dump(p) for p in parts], "storeys": [dump(s) for s in storeys]}
    for key, value in {"defaults": defaults, "wall_material": wall_material, "column_material": column_material,
                       "beam_material": beam_material, "slab_material": slab_material, "blinding": blinding, "lintels": lintels}.items():
        if value is not None:
            payload[key] = dump(value)
    for key, value in {"origin_mm": origin_mm, "parent_path": parent_path, "wall_tag": wall_tag, "column_tag": column_tag,
                       "beam_tag": beam_tag, "slab_tag": slab_tag, "fit": fit, "slab_joint": slab_joint}.items():
        if value is not None:
            payload[key] = list(value) if isinstance(value, tuple) else value
    return exchange("create_walls", 45, request_id=request_id, **payload)


FinishKind = Literal["tile", "stone", "wood", "gypsum", "paint", "board", "metal"]


class FloorFinish(BaseModel):
    model_config = ConfigDict(extra="forbid")
    thick_mm: float = Field(ge=1, le=300)
    kind: FinishKind
    material: MaterialSpec | None = None
    threshold: bool | None = None


class WallFinish(BaseModel):
    model_config = ConfigDict(extra="forbid")
    thick_mm: float = Field(ge=1, le=300)
    kind: FinishKind
    material: MaterialSpec | None = None
    height_mm: float | None = None


class CeilingFinish(BaseModel):
    model_config = ConfigDict(extra="forbid")
    thick_mm: float = Field(ge=1, le=300)
    kind: FinishKind
    material: MaterialSpec | None = None
    height_mm: float


class FinishRoom(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(min_length=1, max_length=64)
    storey: str | None = Field(default=None, min_length=1, max_length=64)
    at_mm: tuple[float, float] | None = None
    points_mm: list[tuple[float, float]] | None = Field(default=None, min_length=4, max_length=200)
    floor: FloorFinish | None = None
    walls: WallFinish | None = None
    ceiling: CeilingFinish | None = None


class FinishFace(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(min_length=1, max_length=64)
    storey: str | None = Field(default=None, min_length=1, max_length=64)
    wall: str = Field(min_length=1, max_length=64)
    side: Literal["front", "back", "left", "right"]
    from_mm: float | None = None
    to_mm: float | None = None
    base_mm: float | None = None
    height_mm: float | None = None
    whole: bool | None = None
    thick_mm: float = Field(ge=1, le=300)
    kind: FinishKind
    material: MaterialSpec | None = None


@mcp.tool()
def create_finishes(
    model_token: str,
    house: str | None = Field(default=None, min_length=1, max_length=64),
    rooms: list[FinishRoom] | None = Field(default=None, min_length=1, max_length=60),
    faces: list[FinishFace] | None = Field(default=None, min_length=1, max_length=100),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Draw floor finishes, wall tiles, ceilings and cladding in one call (one question to the user, one Undo) on walls, columns, beams and slabs built with create_walls or the 2D plan. Sizes and points are the same mm as the parts of that plan. rooms: give at_mm, a point inside the room, and the plugin finds the outline between the walls by itself; for an open room give points_mm, its outline. Per room: floor (thick_mm, kind), which lies on the slab, leaves stair holes open and runs through the doors unless threshold is false; walls (thick_mm, kind, height_mm above the floor, else up to the beam, slab or ceiling), one panel per stretch of wall with doors and windows cut out; ceiling (thick_mm, kind, height_mm above the floor). faces: cladding on one side of one wall or column, such as stone outside: wall, side (front has the smaller y, back the larger, left the smaller x, right the larger), from_mm and to_mm along it, base_mm above the start of the storey, height_mm; from_mm may be negative and to_mm longer than the wall, to go round a corner. whole true makes one sheet over everything of that storey that lies in one plane with the wall and is joined to it: walls, columns, beams and slab edges, with the openings cut out; give all sides of the house in one call and the corners are closed. Make such a sheet 15 mm thick, paint too: through a thinner one the edges behind it show as dots from afar. base_mm below 0 takes it down over the edge of the floor slab. kind gives the tag a section is hatched by: tile, stone, wood, gypsum, paint, board, metal. material is what the picture shows; give a texture its real tile size in size_mm, and it starts in the corner of each room. Colours belong here, not on the walls and slabs behind. Do this after the walls and before the doors, which stand on the finished floor. Do not guess thicknesses, heights or which rooms are tiled: read them from the drawing or ask. No wall plaster unless the user wants it. Everything is checked first; if something does not fit, nothing is drawn and every problem is listed. Returns the measured square metres per room."""
    if not rooms and not faces:
        raise ValueError("Provide model_token and rooms or faces.")
    payload: dict = {"model_token": model_token}
    if house is not None:
        payload["house"] = house
    for key, value in {"rooms": rooms, "faces": faces}.items():
        if value:
            payload[key] = [v.model_dump(mode="json", exclude_none=True) for v in value]
    return exchange("create_finishes", 45, request_id=request_id, **payload)


@mcp.tool()
def hide_seams(
    model_token: str,
    show: bool = False,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Hide the lines between walls, columns, beams, slabs and finishes that lie in one plane and have the same colour, so a perspective shows one surface instead of the frame behind it. The parts stay separate solids for sections and quantities: only their shared edges go on the tag A-SEAM, which is turned off. A line that is a seam for part of its length is cut there first; lines at a corner, a step or a change of colour stay. Call it after the walls, structure and finishes are done, and again after they were changed. show true turns the lines back on. One Undo."""
    return exchange("hide_seams", 45, request_id=request_id, model_token=model_token, show=show)


class OpeningChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str | None = Field(default=None, pattern=r"^o[0-9]{1,3}$")
    remove: bool | None = None
    from_mm: float | None = None
    to_mm: float | None = None
    sill_mm: float | None = None
    head_mm: float | None = None
    arch_rise_mm: float | None = Field(default=None, ge=0)
    round: bool | None = None


@mcp.tool()
def edit_openings(
    model_token: str,
    wall_id: str = Field(min_length=1, max_length=64),
    changes: list[OpeningChange] = Field(min_length=1, max_length=24),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Move, resize, add or remove doors and windows in a wall that is already built, without rebuilding the wall: it keeps its id, name, tag and material. Call inspect_entities on the wall first: its wall.openings lists each opening with an id and sizes in mm, from_mm/to_mm measured along the wall from start_mm, sill_mm/head_mm measured up from the bottom of the wall (sill 0 = door); arch_rise_mm is there for an arched head and round: true for a circle. In changes, give the id with only the sizes that change, or the id with remove: true, or no id to add an opening (from_mm, to_mm, head_mm, and sill_mm for a window). arch_rise_mm makes the head one arc: its height from where the arc starts to its crown at head_mm, at most half the width (= half round); 0 makes it straight again. round: true makes the opening a circle as wide as from_mm to to_mm. A half round stays half round at another width. Works on any straight upright wall part. Door and window parts standing in the opening are not moved."""
    return exchange(
        "edit_openings", 45, request_id=request_id, model_token=model_token, wall_id=wall_id,
        changes=[c.model_dump(mode="json", exclude_none=True) for c in changes],
    )


class PartFit(BaseModel):
    model_config = ConfigDict(extra="forbid")
    part_id: str = Field(min_length=1, max_length=64)
    to_ids: list[str] = Field(min_length=1, max_length=16)
    direction: tuple[float, float, float] | None = None
    gap_mm: float | None = Field(default=None, ge=0, le=100)


@mcp.tool()
def fit_to_part(
    model_token: str,
    fits: list[PartFit] = Field(min_length=1, max_length=64),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Cut or lengthen the end of parts so that they lie exactly on the surface of the part they meet, curved, sloped, creased or stepped: a transom or mullion under an arch, a rail between posts, a beam on a round column, truss and space-frame members on a chord, tube or node, a wall under a stair flight or sloped roof. Use it for every bar_end_open and wall_top_open row of check_model, instead of leaving a square end or guessing an angle. part_id is the part itself (not the group around it); to_ids are the parts it meets, a group counts with everything in it. A bar is fitted along its length: each end that is near the other part, or only the end that direction [x, y, z] points out of. Any other part, such as a wall, is fitted upwards unless direction says otherwise, and keeps its height where nothing is above it. gap_mm leaves a joint open on purpose. Id, name, tag and materials stay; the part it meets is not changed. Up to 64 fits, one question to the user, one Undo."""
    return exchange(
        "fit_to_part", 45, request_id=request_id, model_token=model_token,
        fits=[f.model_dump(mode="json", exclude_none=True) for f in fits],
    )


DoorType = Annotated[str, Field(pattern=r"^[a-z][a-z0-9_]{1,40}$")]
OpeningShape = Literal["arched", "half_round", "low_arch", "rectangular", "round"]


class DoorOpening(BaseModel):
    model_config = ConfigDict(extra="forbid")
    wall_id: str = Field(min_length=1, max_length=64)
    opening_id: str | None = Field(default=None, pattern=r"^o[0-9]{1,3}$")
    from_mm: float | None = None
    type: DoorType | None = None
    hinge: Literal["left", "right", "both"] | None = None
    swing: Literal["in", "out"] | None = None
    open_deg: float | None = Field(default=None, ge=0, le=90)
    flip: bool | None = None
    opening_shape: OpeningShape | None = None
    width_mm: float | None = Field(default=None, ge=50)
    height_mm: float | None = Field(default=None, ge=50)
    sill_mm: float | None = Field(default=None, ge=0)
    options: dict | None = None


@mcp.tool()
def place_doors(
    model_token: str,
    wall_ids: list[str] | None = Field(default=None, min_length=1, max_length=200),
    door_ids: list[str] | None = Field(default=None, min_length=1, max_length=200),
    openings: list[DoorOpening] | None = Field(default=None, min_length=1, max_length=200),
    selection: bool | None = None,
    all: bool | None = None,
    door_type: DoorType | None = None,
    window_type: DoorType | None = None,
    type: DoorType | None = None,
    hinge: Literal["left", "right", "both"] | None = None,
    swing: Literal["in", "out"] | None = None,
    open_deg: float | None = Field(default=None, ge=0, le=90),
    flip: bool | None = None,
    opening_shape: OpeningShape | None = None,
    width_mm: float | None = Field(default=None, ge=50),
    height_mm: float | None = Field(default=None, ge=50),
    sill_mm: float | None = Field(default=None, ge=0),
    options: dict | None = None,
    tag_map: dict[str, str] | None = None,
    dry_run: bool | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Put doors and windows of the type library into the openings of walls, and change them in place later: another type, size, hinge side or options is a rebuild, never a stretch. plan_doors without openings lists the types with their size limits (needs the planning server, like every type). Choose the openings with wall_ids (every opening of these walls), openings (single ones: wall_id and opening_id as inspect_entities lists them; or, to cut a new opening into solid wall, wall_id with from_mm = its left jamb measured from the start of the wall, width_mm, height_mm and sill_mm), door_ids (units placed before), selection: true (what the user selected in SketchUp) or all: true. Give door_type and window_type for all of them, or type for one kind or one opening. The size comes from the opening itself, so openings of different sizes go in one call; width_mm, height_mm and sill_mm change the opening and its unit together (width about its middle); equal ones share a component and a code (D1, W1). options takes the fields of plan_door_window: profile, materials, casing, leaves, handle, leaf_design... flip: true swaps outside and inside. A unit already in the opening is replaced where it stands; anything else in it is reported and left alone. Arched and round openings are read from the wall and get frame, leaves and glass on the same arc (types with opening arched or round need such an opening). opening_shape first gives the opening another shape in its own width and height: arched (keeps an arch that is there, else half_round), half_round, low_arch, rectangular, or round (a circle about its middle). After moving or resizing an opening call it again with door_ids and no type. tag_map puts parts on the tags of the company template, such as {"A-DOOR": "Doors"}; the file remembers it. dry_run: true lists the openings, their sizes and what stands in them without building. One question to the user, one Undo."""
    if not (wall_ids or door_ids or openings or selection or all):
        raise ValueError("Say which openings: wall_ids, openings, door_ids, selection: true or all: true.")
    given = {
        "wall_ids": wall_ids, "door_ids": door_ids, "selection": selection, "all": all, "door_type": door_type, "window_type": window_type,
        "type": type, "hinge": hinge, "swing": swing, "open_deg": open_deg, "flip": flip, "opening_shape": opening_shape, "width_mm": width_mm, "height_mm": height_mm, "sill_mm": sill_mm, "options": options, "tag_map": tag_map, "dry_run": dry_run,
        "openings": [o.model_dump(mode="json", exclude_none=True) for o in openings] if openings else None,
    }
    return exchange("place_doors", 90, request_id=request_id, model_token=model_token, **{k: v for k, v in given.items() if v is not None})


@mcp.tool()
def capture_view(
    filename: str | None = None,
    width: int = 1280,
    height: int = 720,
    zoom_to_ids: list[str] | None = None,
    views: list[CaptureView] | None = Field(default=None, min_length=1, max_length=8),
) -> dict:
    """Save the SketchUp view as an image in ~/.ai_sketch_bridge/captures/. Without views: the current view (zoom_to_ids frames parts first). With views: up to 8 pictures in one call, each with a preset (front, back, left, right, top, front_left, front_right, back_left, back_right; front looks from -Y) or eye_mm and target_mm, and optional hide_tags (for example hide walls to see a stair) and zoom_to_ids. The user's camera and tags are put back. After building, capture front_left, back_right and the straight views and look at them before saying it is done."""
    payload: dict = {"width": width, "height": height}
    if views is not None:
        payload["views"] = [v.model_dump(mode="json", exclude_none=True) for v in views]
    if filename is not None:
        payload["filename"] = filename
    if zoom_to_ids is not None:
        payload["zoom_to_ids"] = zoom_to_ids
    return exchange("capture_view", 60 if views is not None else 15, **payload)


@mcp.tool()
def list_extensions() -> dict:
    """List installed SketchUp extensions (name, version, creator, loaded status)."""
    return exchange("list_extensions", 8)


@mcp.tool()
def select_entities(
    target_ids: list[str] | None = None,
    target_names: list[str] | None = None,
    clear: bool = True,
) -> dict:
    """Select Groups/ComponentInstances in SketchUp by ID or name."""
    payload: dict = {"clear": clear}
    if target_ids is not None:
        payload["target_ids"] = target_ids
    if target_names is not None:
        payload["target_names"] = target_names
    return exchange("select_entities", 8, **payload)


@mcp.tool()
def read_drawing(
    path: str,
    mode: Literal["summary", "extract", "recognize"] = "summary",
    region: dict | None = None,
    origin_mm: list[float] | None = None,
    layers: list[str] | None = None,
    types: list[Literal["line", "polyline", "circle", "arc", "text", "dimension", "insert", "hatch"]] | None = None,
    expand_blocks: list[str] | None = None,
    limit: int | None = None,
    layer_roles: dict[str, list[str]] | None = None,
    storey: int | None = None,
) -> dict:
    """Read a DXF (ASCII) or DWG drawing on this computer (read-only; a DWG keeps its texts and dimensions only when AutoCAD is installed there, which the plugin then uses by itself; otherwise prefer a DXF).

    mode "recognize" is the first step for a floor plan: it finds walls, doors, windows, columns and
    room names by itself and returns them as a draft in mm, with a list of everything to check with the
    user (layer_roles {"wall": [layer, ...], "door", "window", "column", "ignore"} names the layers when
    they are unclear, a file with the plans of several floors is answered with that list first: each plan with its title, the storeys it seems to be, its region and the origin_mm that lays it over the others; region picks one plan of a sheet, storey numbers the floor, origin_mm is the point of this plan that lies above the origin of storey 1, so that the storeys line up).
    mode "summary" lists units, extents, layers with entity counts, blocks with sizes and
    title/attribute texts with positions. mode "extract" returns lines, polylines, circles, arcs,
    texts, dimensions (measured value_mm), block inserts (bbox_mm, attributes) and hatches inside
    region {"min_mm": [x, y], "max_mm": [x, y]}, filtered by layers and types, in mm relative to
    origin_mm; expand_blocks returns the geometry inside named blocks such as grid blocks.
    Build a dimension table from it and have the user approve it before modeling. Ask the user
    when layer names are unclear.
    """
    if not isinstance(path, str) or not path.strip() or len(path) > 1024:
        raise ValueError("Provide path: the full path of a .dxf or .dwg file.")
    if not path.strip().lower().endswith((".dxf", ".dwg")):
        raise ValueError("Only .dxf and .dwg files can be read.")
    payload: dict = {"path": path, "mode": mode}
    for key, value in (("region", region), ("origin_mm", origin_mm), ("layers", layers),
                       ("types", types), ("expand_blocks", expand_blocks), ("limit", limit),
                       ("layer_roles", layer_roles), ("storey", storey)):
        if value is not None:
            payload[key] = value
    return exchange("read_drawing", 120, **payload)


CROP_IMAGE_PATTERN = re.compile(r"\.(png|jpe?g|bmp|tiff?|webp)$", re.IGNORECASE)


@mcp.tool()
def crop_image(path: str, region: list[float] | None = None) -> dict:
    """Cut a region out of an image file on this computer (png, jpg, jpeg, bmp, tif, webp) at its original resolution, to read small dimension text, levels and labels on a drawing or photo that you only see scaled down. region is [left, top, right, bottom] as shares 0 to 1 of the width and height, from the top left (default: the whole image). The longest side of the result is at most 2000 px; a larger region is scaled down, so crop smaller pieces to read fine text. Read-only: writes a PNG to ~/.ai_sketch_bridge/captures/ and returns its path, the source size and the crop in pixels."""
    if not isinstance(path, str) or not path.strip() or len(path) > 1024 or re.search(r"[\x00-\x1f]", path):
        raise ValueError("Provide path: the full path of an image file.")
    if not CROP_IMAGE_PATTERN.search(path.strip()):
        raise ValueError("Only png, jpg, jpeg, bmp, tif and webp images can be cropped.")
    payload: dict = {"path": path}
    if region is not None:
        ok = len(region) == 4 and all(isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v <= 1 for v in region)
        if not ok or not (region[2] > region[0] and region[3] > region[1]):
            raise ValueError("region must be [left, top, right, bottom], each a share from 0 to 1, right > left and bottom > top.")
        payload["region"] = region
    return exchange("crop_image", 60, **payload)


COVER_KEYS = {"id", "how", "name", "kind", "width_mm", "height_mm", "opening_shape", "type", "options"}


@mcp.tool()
def cover_doors(covers: list[dict] | None = None) -> dict:
    """Turn the doors a company has as .skp drawings into finished samples of the door library. The user puts doors aside for you in SketchUp (Doors and Windows, tab Cửa công ty, button Nhờ AI). Without covers: lists the doors that wait, each with its id, the size, leaves and type the plugin read, and picture (seen from the front) and picture_3d: look at the pictures. With covers: decides about each. how standard rebuilds it with a type of plan_doors (call plan_doors without openings for the list), so every setting stays editable: give type and options (leaves, materials, profile, ...) as in place_doors. how keep saves the drawing itself, cut out and cleaned: for lattices, carvings and whatever no type matches. Set name, kind, width_mm, height_mm or opening_shape where the plugin read them wrong; width and height are the wall opening. Writes only to the sample folder; the original files and the model are not changed. The user places the samples from the library window."""
    if covers is None:
        return exchange("cover_doors", 60)
    if not isinstance(covers, list) or not 1 <= len(covers) <= 60:
        raise ValueError("covers must list 1 to 60 doors.")
    for cover in covers:
        if not isinstance(cover, dict) or not isinstance(cover.get("id"), str) or cover.get("how") not in ("standard", "keep"):
            raise ValueError('Every cover needs id and how: "standard" or "keep".')
        unknown = set(cover) - COVER_KEYS
        if unknown:
            raise ValueError(f"Unknown field of a cover: {sorted(unknown)[0]}")
    return exchange("cover_doors", 60, covers=covers)


MAX_PROJECT_RECORD_BYTES = 65536
PROJECT_IMAGE_PATTERN = re.compile(r"\.(png|jpe?g|webp|pdf)$", re.IGNORECASE)
MAX_LOCKED_SIZES = 64
LOCKED_SIZE_KEYS = {"target", "axis", "value_mm", "tolerance_mm", "source"}


def locked_sizes_error(items) -> str | None:
    """Shape of locked_sizes, the same rules as the other bridges. Returns an error message or None."""
    if not isinstance(items, list) or len(items) > MAX_LOCKED_SIZES:
        return f"locked_sizes must be a list of at most {MAX_LOCKED_SIZES} sizes."
    seen = set()
    for t in items:
        if not isinstance(t, dict):
            return "Each locked size must be an object."
        for k in t:
            if k not in LOCKED_SIZE_KEYS:
                return f"Unknown locked size field: {k}"
        target = t.get("target")
        if not isinstance(target, str) or not target.strip() or len(target) > 128 or re.search(r"[\x00-\x1f]", target):
            return "target must be a part name or persistent id of up to 128 characters."
        if t.get("axis") not in ("x", "y", "z"):
            return "axis must be x, y or z."
        value = t.get("value_mm")
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value <= 0 or value > 1_000_000:
            return "value_mm must be a size above 0 and up to 1000000 mm."
        tol = t.get("tolerance_mm")
        if isinstance(tol, bool) or not isinstance(tol, (int, float)) or not math.isfinite(tol) or tol < 0 or tol > 1000:
            return "tolerance_mm must be from 0 to 1000 mm."
        source = t.get("source")
        if not isinstance(source, str) or not source.strip() or len(source) > 300:
            return "source must say where the size came from (up to 300 characters)."
        key = f"{target.strip()}:{t['axis']}"
        if key in seen:
            return f"{key} is listed twice."
        seen.add(key)
    return None


class PlanPart(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)
    id: str = Field(min_length=1, max_length=64)
    storey: int | None = Field(default=None, ge=1, le=60)
    x_from: float | None = None
    x_to: float | None = None
    y_from: float | None = None
    y_to: float | None = None
    in_: str | None = Field(default=None, alias="in", min_length=1, max_length=64)
    base_mm: float | None = None
    height_mm: float | None = None
    top_mm: float | None = None
    points_mm: list[tuple[float, float]] | None = Field(default=None, min_length=3, max_length=200)
    holes_mm: list[list[tuple[float, float]]] | None = Field(default=None, max_length=20)


class NewPlanPart(PlanPart):
    type: Literal["wall", "column", "beam", "slab", "door", "window"]


class PlanGrid(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(min_length=1, max_length=64)
    axis: Literal["x", "y"]
    at: float


class PlanRegion(BaseModel):
    model_config = ConfigDict(extra="forbid")
    min_mm: tuple[float, float]
    max_mm: tuple[float, float]


class PlanLayerRoles(BaseModel):
    model_config = ConfigDict(extra="forbid")
    wall: list[str] | None = Field(default=None, max_length=64)
    door: list[str] | None = Field(default=None, max_length=64)
    window: list[str] | None = Field(default=None, max_length=64)
    column: list[str] | None = Field(default=None, max_length=64)
    ignore: list[str] | None = Field(default=None, max_length=64)


class PlanRead(BaseModel):
    model_config = ConfigDict(extra="forbid")
    door_height_mm: float = Field(gt=0)
    window_height_mm: float = Field(gt=0)
    window_sill_mm: float = Field(ge=0)
    layer_roles: PlanLayerRoles | None = None


class PlanUnderlay(BaseModel):
    model_config = ConfigDict(extra="forbid")
    storey: int = Field(ge=1, le=60)
    path: str = Field(min_length=1, max_length=1024)
    page: int | None = Field(default=None, ge=1, le=2000)
    print_scale: float | None = Field(default=None, gt=0)
    origin_mm: tuple[float, float] | None = None
    region_mm: PlanRegion | None = None
    scaled_by: float | None = Field(default=None, gt=0)
    read: PlanRead | None = None


@mcp.tool()
def read_plan2d(storey: int | None = Field(default=None, ge=1, le=60)) -> dict:
    """Read the drawing of the 2D plan panel (Extensions > AI Sketch Bridge > 2D Plan) as the user sees it now: plan holds storeys (base_mm, top_mm), grids (grid lines), types (element types with their sizes) and parts (walls, columns, beams, slabs, doors and windows in plan, in mm); null when nothing is drawn yet. changed_in_3d names parts the user changed by hand in the model since they were built. underlays are the drawings the user put under a storey: give read_drawing a .dxf path with its origin_mm and the result lies in the same place as the plan. proposal tells whether the user accepted or declined the last edit_plan2d.A drawing of more than 400 parts comes as parts_per_storey; call again with storey for the parts of one storey. Read-only."""
    return exchange("read_plan2d", 30, **({} if storey is None else {"storey": storey}))


@mcp.tool()
def edit_plan2d(
    model_token: str,
    storeys: list[StoreyHeights] | None = Field(default=None, min_length=1, max_length=60),
    grids: list[PlanGrid] | None = Field(default=None, min_length=1, max_length=200),
    underlays: list[PlanUnderlay] | None = Field(default=None, min_length=1, max_length=60),
    add: list[NewPlanPart] | None = Field(default=None, min_length=1, max_length=400),
    change: list[PlanPart] | None = Field(default=None, min_length=1, max_length=400),
    remove: list[str] | None = Field(default=None, min_length=1, max_length=400),
    note: str | None = Field(default=None, max_length=400),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Change the drawing of the 2D plan panel, which the user draws in as well, so both of you work on one plan and SketchUp follows it. The changes show dashed in the panel until the user takes them; with auto-approve on they are drawn at once. Use this instead of create_walls when read_plan2d returns a plan. add takes new parts with the same fields as create_walls (types wall, column, beam, slab, door, window), change takes an id with only the fields that change, remove takes ids of parts or grid lines; a wall takes its doors with it. storeys and grids add new ones or replace those with the same number or id. underlays puts a drawing file under a storey for the user to see and draw over: path, page of a PDF with its print_scale (100 for 1:100), or for a DXF or DWG the origin_mm, region_mm and scaled_by of that plan from read_drawing recognize. With read, for a DXF or DWG, the plugin reads the walls, columns, doors and windows of that plan by itself and adds them all, so do not copy them into add: give door_height_mm, window_height_mm and window_sill_mm as the user says, layer_roles when a layer name is unclear (as in read_drawing). The answer has their number per storey, left_out and check to go through with the user. A tower floor of a thousand parts takes up to a minute, so send one storey per call. Floors that are all alike: read one, build it, and after the user has checked it copy its storey group upwards with clone_entities. A door or window needs in, its ends along the wall and height_mm, a window base_mm too. Walls that meet should touch, not cross: end one at the face of the other. Beams and slabs of a storey carry its floor. note tells the user in one or two sentences what changes. Do not guess sizes the user has not given."""
    payload: dict = {"model_token": model_token}
    for key, items in {"storeys": storeys, "grids": grids, "underlays": underlays, "add": add, "change": change}.items():
        if items is not None:
            payload[key] = [m.model_dump(mode="json", exclude_none=True, by_alias=True) for m in items]
    if remove is not None:
        payload["remove"] = remove
    if len(payload) == 1:
        raise ValueError("Give at least one of storeys, grids, underlays, add, change, remove.")
    if note is not None:
        payload["note"] = note
    return exchange("edit_plan2d", 120, request_id=request_id, **payload)


@mcp.tool()
def read_project() -> dict:
    """Read the project record kept in this .skp by save_project: record (the JSON object as saved, or null when there is none), revision, saved_at, the reference images with exists and hash_matches (false when the file was moved or changed), and locked_sizes with size_checks: each approved size measured again on the model as pass, fail or unverified. plan_check: the walls, columns and openings built with create_walls, compared with the plan they were built from. Read-only. Call it at the start of every new chat about a model, before building, so work goes on from the saved record instead of starting over."""
    return exchange("read_project", 30)


@mcp.tool()
def save_project(
    model_token: str,
    record: dict,
    base_revision: int | None = Field(default=None, ge=0),
    image_paths: list[str] | None = None,
    locked_sizes: list[dict] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Keep a project record inside the .skp so any later chat, with any AI client, can go on from it: record is a JSON object of your own (dimensions read from drawings, levels, checklist, assumptions, answers, build progress), at most 64 KB, stored as is without being checked. Send base_revision = the revision read_project returned (0 or none for a model without a record); a stale revision is refused so two chats do not overwrite each other. image_paths: up to 8 reference images on this computer the user chose (png, jpg, jpeg, webp, pdf); in a saved model they are copied to a folder next to the .skp named <model>_AI_Sketch_Bridge, never overwriting another file, and each is kept with its name, path and sha256. One undo step; asks the user like other edits. Nothing is sent to the remote planner. locked_sizes: sizes the user approved (up to 64): target (a part name or persistent id), axis x, y or z along the part's own axes, value_mm, tolerance_mm and source (where the size came from: drawing, dimension text, user). Leave locked_sizes out to keep the saved list, send [] to clear it. read_project and check_model measure them again and answer pass, fail or unverified for each."""
    if not isinstance(record, dict):
        raise ValueError("record must be a JSON object.")
    size = len(json.dumps(record, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8"))
    if size > MAX_PROJECT_RECORD_BYTES:
        raise ValueError(f"record is {size} bytes; the limit is {MAX_PROJECT_RECORD_BYTES} bytes.")
    payload: dict = {"model_token": model_token, "record": record}
    if base_revision is not None:
        payload["base_revision"] = base_revision
    if image_paths is not None:
        if not 1 <= len(image_paths) <= 8:
            raise ValueError("image_paths must list 1 to 8 files.")
        for item in image_paths:
            if not isinstance(item, str) or not item.strip() or len(item) > 1024 or re.search(r"[\x00-\x1f]", item):
                raise ValueError("Each image path must be a file path of up to 1024 characters.")
            if not PROJECT_IMAGE_PATTERN.search(item.strip()):
                raise ValueError(f"Only png, jpg, jpeg, webp and pdf files can be kept: {Path(item).name}")
        payload["image_paths"] = image_paths
    if locked_sizes is not None:
        problem = locked_sizes_error(locked_sizes)
        if problem:
            raise ValueError(problem)
        payload["locked_sizes"] = locked_sizes
    return exchange("save_project", 90, request_id=request_id, **payload)


@mcp.tool()
def create_boxes(
    model_token: str,
    boxes: list[Box],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Create 1–64 named solid box groups at world coordinates after local confirmation. Only for plain rectangular blocks: for folded, angled, L/U-shaped, chamfered or curved parts use create_extrusions or extrude_svg."""
    if not 1 <= len(boxes) <= 64:
        raise ValueError("Send between 1 and 64 boxes.")
    payload: dict = {
        "model_token": model_token,
        "boxes": [box.model_dump(mode="json", exclude_none=True) for box in boxes],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("create_boxes", 45, request_id=request_id, **payload)


# [x, y] or [x, y, bulge]: the bulge bends the segment that starts at the point.
CurvePoint = tuple[float, float] | tuple[float, float, float]


class ExtrusionProfile(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    origin_mm: tuple[float, float, float]
    plane: Literal["XY", "XZ", "YZ"]
    points_mm: list[CurvePoint] = Field(min_length=2, max_length=96)
    holes_mm: list[Annotated[list[CurvePoint], Field(min_length=2, max_length=96)]] | None = Field(default=None, max_length=24)
    curve_tolerance_mm: float | None = Field(default=None, ge=0.05, le=20)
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
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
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
    return exchange("create_extrusions", 45, request_id=request_id, **payload)


class MeshSpec(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    vertices_mm: list[tuple[float, float, float]] = Field(min_length=3, max_length=512)
    faces: list[list[int]] = Field(min_length=1, max_length=512)
    smooth_angle_deg: float | None = Field(default=None, ge=0, le=180)
    smooth_edges: list[tuple[int, int]] | None = Field(default=None, max_length=1024)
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
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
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
    return exchange("create_mesh", 45, request_id=request_id, **payload)


class CurveSpec(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    points_3d_mm: list[tuple[float, float, float]] = Field(min_length=2, max_length=256)
    closed: bool = False
    weld: bool = True
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def create_curves(
    model_token: str,
    curves: list[CurveSpec],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Create 1–16 named 3D guide curves/polylines in mm."""
    if not 1 <= len(curves) <= 16:
        raise ValueError("Send between 1 and 16 curves.")
    payload: dict = {
        "model_token": model_token,
        "curves": [c.model_dump(mode="json", exclude_none=True) for c in curves],
    }
    if parent_group is not None:
        payload["parent_group"] = parent_group
    if parent_path is not None:
        payload["parent_path"] = parent_path
    return exchange("create_curves", 45, request_id=request_id, **payload)


@mcp.tool()
def setup_tags(
    model_token: str,
    preset: str | None = None,
    folders: list[dict] | None = None,
    materials: bool = False,
    textures: bool = False,
    naming: str | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Create SketchUp Tag Folders, Tags, RGB colors, and dash styles from a preset ("ifc_bim" with every IFC4 element class, in folders by discipline such as (A) ARCHITECTURAL, or "ifc_compact" for a house without surroundings and services) or custom folders. materials=True also creates one material per m_* tag (named like the tag) without changing materials already in the model. textures: true gives every m_* material that has only a colour a texture: <tag>.skm or a picture in the materials folder first, else SketchUp's own material for that family (brick, marble/stone, concrete, wood, metal, tile, plaster, roofing, ground); materials that already have a texture are never changed. It can be sent alone. naming: "dot" writes the tags of the model as A. DOOR, 3. LEVEL 1, !grid, "hyphen" back as A-DOOR, LVL-01, ANNO-GRID: names only, parts and scenes stay; it can be sent alone. The building tools take either and find the tag of the file (A-DOOR finds A. DOOR), so change the writing only when the user wants it."""
    if not preset and not folders and not textures and not naming:
        raise ValueError('Provide preset ("ifc_bim", "ifc_compact"), folders, naming or textures=True.')
    payload: dict = {"model_token": model_token}
    if preset is not None:
        payload["preset"] = preset
    if folders is not None:
        payload["folders"] = folders
    if materials:
        payload["materials"] = True
    if textures:
        payload["textures"] = True
    if naming is not None:
        payload["naming"] = naming
    return exchange("setup_tags", 20, request_id=request_id, **payload)


class FollowMeSweep(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    path_3d_mm: list[tuple[float, float, float]] | None = Field(default=None, min_length=2, max_length=128)
    path_2d_mm: list[CurvePoint] | None = Field(default=None, min_length=2, max_length=128)
    plane: Literal["XY", "XZ", "YZ"] | None = None
    origin_mm: tuple[float, float, float] | None = None
    rotation_z_deg: float | None = Field(default=None, ge=-360, le=360)
    curve_tolerance_mm: float | None = Field(default=None, ge=0.05, le=20)
    closed: bool = False
    profile_2d_mm: list[CurvePoint] = Field(min_length=2, max_length=96)
    rgb: tuple[int, int, int] | None = None
    material: MaterialSpec | None = None
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def follow_me(
    model_token: str,
    sweeps: list[FollowMeSweep],
    parent_group: str | None = None,
    parent_path: list[str] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Sweep 1–8 2D cross-section profiles along a flat path_2d_mm (exact mitres, arcs) or a free path_3d_mm."""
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
    return exchange("follow_me", 45, request_id=request_id, **payload)


class BooleanOp(BaseModel):
    operation: Literal["subtract", "trim", "union", "intersect"]
    target_id: str | None = Field(default=None, min_length=1, max_length=64)
    target_name: str | None = Field(default=None, min_length=1, max_length=64)
    tool_id: str | None = Field(default=None, min_length=1, max_length=64)
    tool_name: str | None = Field(default=None, min_length=1, max_length=64)
    result_name: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def boolean_solid(model_token: str, operations: list[BooleanOp], request_id: str | None = Field(default=None, description=REQUEST_ID_HELP)) -> dict:
    """Run 1–16 SketchUp Pro Solid Tools boolean ops (subtract, trim, union, intersect)."""
    if not 1 <= len(operations) <= 16:
        raise ValueError("Send between 1 and 16 boolean operations.")
    return exchange(
        "boolean_solid",
        45,
        request_id=request_id,
        model_token=model_token,
        operations=[op.model_dump(mode="json", exclude_none=True) for op in operations],
    )


class MaterialAssignment(BaseModel):
    target_id: str | None = Field(default=None, min_length=1, max_length=64)
    target_name: str | None = Field(default=None, min_length=1, max_length=64)
    material: MaterialSpec
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def apply_materials(model_token: str, assignments: list[MaterialAssignment], request_id: str | None = Field(default=None, description=REQUEST_ID_HELP)) -> dict:
    """Apply named materials, texture maps (from ~/.ai_sketch_bridge/materials/), and optional tags
    to 1–64 existing groups matched by target_id or target_name.
    """
    if not 1 <= len(assignments) <= 64:
        raise ValueError("Send between 1 and 64 assignments.")
    return exchange(
        "apply_materials",
        45,
        request_id=request_id,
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
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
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
    return exchange("group_entities", 45, request_id=request_id, **payload)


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
def transform_entities(model_token: str, operations: list[TransformOp], request_id: str | None = Field(default=None, description=REQUEST_ID_HELP)) -> dict:
    """Move, 3D-rotate, mirror, and/or scale 1–32 Groups/ComponentInstances after confirmation."""
    if not 1 <= len(operations) <= 32:
        raise ValueError("Send between 1 and 32 transform operations.")
    return exchange(
        "transform_entities",
        45,
        request_id=request_id,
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
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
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
    return exchange("clone_entities", 45, request_id=request_id, **payload)


@mcp.tool()
def delete_entities(
    model_token: str,
    target_ids: list[str] | None = None,
    target_names: list[str] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Delete 1–128 Groups/ComponentInstances matched by target_ids or target_names (undoable). SketchUp asks the user first, except for parts made during the current auto-approved run that nobody has changed since."""
    if not target_ids and not target_names:
        raise ValueError("Provide target_ids or target_names.")
    payload: dict = {"model_token": model_token}
    if target_ids:
        payload["target_ids"] = target_ids
    if target_names:
        payload["target_names"] = target_names
    return exchange("delete_entities", 45, request_id=request_id, **payload)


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
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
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
    return exchange("place_component", 45, request_id=request_id, **payload)


@mcp.tool()
def find_objects(
    kind: Literal["toilet", "basin", "shower", "bath", "wardrobe", "bed", "sofa", "desk", "dining", "tv", "fridge", "machine", "kitchen", "cabinet", "altar", "chair", "table", "lamp", "motorbike", "car", "plant"] | None = None,
    text: str | None = Field(default=None, min_length=1, max_length=80),
    files: list[str] | None = Field(default=None, min_length=1, max_length=12),
    limit: int | None = Field(default=None, ge=1, le=200),
) -> dict:
    """Find furniture, sanitary fixtures, kitchens, plants, cars and other things among the .skp files of the user's object library, a folder they choose once in SketchUp (Extensions > AI Sketch Bridge > Object Library...). The files are only read. First call it with kind or text (words of the file or folder name, Vietnamese or English, with or without accents): it lists the files that fit, and without either all kinds with their number. Then send up to 12 of them as files: each is measured once and comes back with width_mm (as seen from the front), depth_mm, height_mm, faces, picture (a small picture on this computer, crop_image shows it) and back, the side that goes to the wall in the axes of the file: left is -x, right +x, front -y, back +y. back is a guess until back_confirmed: look at the picture, and pass the right one to place_objects. Choose what fits the room and its doors by real size; above_floor_mm means it is drawn to hang that high; heavy means many faces. Nothing in the model changes."""
    given = {"kind": kind, "text": text, "files": files, "limit": limit}
    return exchange("find_objects", 60, **{key: value for key, value in given.items() if value is not None})


class LibraryObject(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(min_length=1, max_length=64)
    file: str = Field(min_length=1, max_length=400)
    storey: str | None = Field(default=None, min_length=1, max_length=64)
    at_mm: tuple[float, float]
    back_to: Literal["front", "back", "left", "right"] | None = None
    turn_deg: Literal[0, 90, 180, 270] | None = None
    back: Literal["front", "back", "left", "right"] | None = None
    gap_mm: float | None = Field(default=None, ge=0, le=5000)
    base_mm: float | None = Field(default=None, ge=0, le=10000)
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def place_objects(
    model_token: str,
    objects: list[LibraryObject] = Field(min_length=1, max_length=40),
    house: str | None = Field(default=None, min_length=1, max_length=64),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Place things from the user's object library (find_objects) in the rooms of a house built with create_walls or the 2D plan, in one call with one question and one Undo. For each: id (the name it gets), file, storey (the storey group), at_mm, a point [x, y] in the room in the mm of the plan, where the middle of the piece shall be, and back_to, the wall it stands against: front has the smaller y, back the larger, left the smaller x, right the larger. The plugin turns the piece, moves it along that direction until its back touches the wall or its tiles, and stands it on the finished floor; so give at_mm the right place along the wall. Without back_to it stands around at_mm, turned by turn_deg (0, 90, 180, 270). gap_mm keeps it off the wall, A piece drawn to hang (above_floor_mm in find_objects) keeps that height by itself; base_mm lifts it further, such as a basin on a counter or a lamp. back tells which side of the file goes to the wall when find_objects does not know or guessed wrong; it is remembered. tag replaces the tag of its kind (I-SANITARY, I-FURNITURE, I-CABINET, I-APPLIANCE, I-LIGHTING, I-DECOR). A piece that runs into a wall, column or beam is refused and then nothing is placed; to_look_at names pieces before a window or door, too near to something in front, or overlapping each other: correct these. Do it after create_finishes and the doors. Files that bring lines for the plan show those in plans and the body elsewhere. Which piece goes where is the user's choice unless the drawing shows it: say what you chose. Look at pictures of every room afterwards."""
    payload: dict = {"model_token": model_token, "objects": [o.model_dump(mode="json", exclude_none=True) for o in objects]}
    if house is not None:
        payload["house"] = house
    return exchange("place_objects", 90, request_id=request_id, **payload)


class PlanRoom(BaseModel):
    model_config = ConfigDict(extra="forbid")
    name: str = Field(min_length=1, max_length=40)
    at_mm: tuple[float, float]
    points_mm: list[tuple[float, float]] | None = Field(default=None, min_length=4, max_length=200)
    note: str | None = Field(default=None, min_length=1, max_length=40)


class PlanDims(BaseModel):
    model_config = ConfigDict(extra="forbid")
    axis: Literal["x", "y"]
    at_mm: float
    points_mm: list[float] = Field(min_length=2, max_length=40)


class PlanSwing(BaseModel):
    model_config = ConfigDict(extra="forbid")
    hinge_mm: tuple[float, float]
    latch_mm: tuple[float, float]
    into_mm: tuple[float, float]


class PlanStair(BaseModel):
    model_config = ConfigDict(extra="forbid")
    points_mm: list[tuple[float, float]] = Field(min_length=2, max_length=40)
    text: str | None = Field(default=None, min_length=1, max_length=20)


class PlanLevel(BaseModel):
    model_config = ConfigDict(extra="forbid")
    at_mm: tuple[float, float]


class PlanNotes(BaseModel):
    model_config = ConfigDict(extra="forbid")
    storey: str | None = Field(default=None, min_length=1, max_length=64)
    rooms: list[PlanRoom] | None = Field(default=None, max_length=40)
    dims: list[PlanDims] | None = Field(default=None, max_length=20)
    doors: list[PlanSwing] | None = Field(default=None, max_length=80)
    stairs: list[PlanStair] | None = Field(default=None, max_length=10)
    levels: list[PlanLevel] | None = Field(default=None, max_length=40)


class PlanGrid(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(min_length=1, max_length=6)
    axis: Literal["x", "y"]
    at: float


@mcp.tool()
def annotate_plans(
    model_token: str,
    house: str | None = Field(default=None, min_length=1, max_length=64),
    plans: list[PlanNotes] | None = Field(default=None, min_length=1, max_length=20),
    grids: list[PlanGrid] | None = Field(default=None, max_length=60),
    sides: list[Literal["front", "back", "left", "right"]] | None = Field(default=None, max_length=4),
    scale: float | None = Field(default=None, ge=10, le=1000),
    cut_height_mm: float | None = Field(default=None, ge=100, le=10000),
    zero_mm: float | None = Field(default=None, ge=-1000000, le=1000000),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Draw what the flat plans of a house need to be read, in one call with one question and one Undo: grid lines with bubbles, chains of dimensions around the house, room names with their areas, door swings, the way up a stair, floor levels and where the sections lie. The house must be built with create_walls or the 2D plan; all points are the mm of that plan. plans: storey (the storey group), rooms, dims, doors, stairs and levels; leave plans out for grid lines and outer dimensions on every storey. rooms: name as on the drawing, at_mm, the point where the name goes, inside the room; the area between the walls is measured by the plugin; points_mm gives the outline of a room that walls do not close or part from the next; note is a line below, such as the floor level. dims: chains of your own inside the house: axis x measures along x, at_mm is where the line lies on the other axis, points_mm the positions along the axis. Swings of doors made with place_doors are drawn by themselves once hinge and swing were given there; to_look_at names those without: read both from the drawing and set them with place_doors; for doors that were not made that way give doors: hinge_mm and latch_mm, the two ends of the closed leaf, and into_mm, any point on the side it opens to; one row for each leaf. stairs: points_mm, the walking line from the lowest step up, ending where the cut takes the stair away, with text at its foot (default LÊN). levels: at_mm, a free spot; the plugin measures the floor there and writes it from zero_mm, the height in the model that the drawing calls ±0,000 (default 0). Marks of the MC sections in the model come by themselves. Outside there are by itself up to three chains per side: openings below the cut with the corners, grid lines, the whole. sides (front has the smaller y; default front and left) says on which sides chains and bubbles go. grids: id, axis (x: a line at that x) and at, as the drawing names them; without grids those of the 2D plan panel are taken. Do not invent grid lines, room names or door swings: read them from the drawing or ask. Lines and letters have the right size at 1:scale (default 100), so set the LayOut viewport to that scale. The notes lie just under the cut (cut_height_mm, default 1200, the same as in create_scene_set) on a tag for each storey, and only the flat scene MB of that storey shows them. Call it before create_scene_set, or after it: plans that exist get wider paper. After a change in the house call it again with the storeys only: all that was given is remembered and the old notes are replaced. Look at a picture of every plan; move at_mm where a name or level lies on a line or on furniture."""
    payload: dict = {"model_token": model_token}
    given = {"house": house, "sides": sides, "scale": scale, "cut_height_mm": cut_height_mm, "zero_mm": zero_mm}
    payload.update({key: value for key, value in given.items() if value is not None})
    for key, value in {"plans": plans, "grids": grids}.items():
        if value is not None:
            payload[key] = [item.model_dump(mode="json", exclude_none=True) for item in value]
    return exchange("annotate_plans", 90, request_id=request_id, **payload)


class SceneSection(BaseModel):
    model_config = ConfigDict(extra="forbid")
    name: str = Field(min_length=1, max_length=40)
    line_mm: tuple[tuple[float, float], tuple[float, float]]
    look: Literal["left", "right"] | None = None


@mcp.tool()
def create_scene_set(
    model_token: str,
    house: str | None = Field(default=None, min_length=1, max_length=64),
    storeys: list[str] | None = Field(default=None, max_length=20),
    elevations: list[Literal["front", "back", "left", "right"]] | None = Field(default=None, max_length=4),
    views: list[Literal["front_right", "front_left", "back_right", "back_left"]] | None = Field(default=None, max_length=4),
    roof: bool | None = None,
    hide_tags_2d: list[str] | None = Field(default=None, max_length=64),
    hide_tags_3d: list[str] | None = Field(default=None, max_length=64),
    sections: list[SceneSection] | None = Field(default=None, max_length=10),
    cut_height_mm: float | None = Field(default=None, ge=1, le=10000),
    scale: float | None = Field(default=None, ge=1, le=2000),
    cut_line_mm: float | None = Field(default=None, ge=0, le=2),
    fill: Literal["hatch", "material", "white", "black"] | None = None,
    flat_look: Literal["colour", "technical"] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Make the scenes of a drawing set in one call from a house built with create_walls or the 2D plan: a plan of every storey, the roof from above, four elevations, the sections given, and two views from outside. Every plan and section comes as a pair on one cut: a flat scene for LayOut and one in perspective (its name ends with - PC), both with hatched cut faces. Names: MB plan, MĐ elevation, MC section, PC perspective. storeys limits the plans to these storey groups; elevations (front, back, left, right) and views (front_right, front_left, back_right, back_left) choose others, an empty list leaves them out; roof false leaves the roof out. sections: name and line_mm, two points in the mm of the plan, look left or right of that line; ask the user where to cut, for example through the stairs and a bathroom. hide_tags_2d are tags to hide in the flat scenes (such as 3D furniture that has a 2D symbol), hide_tags_3d in the perspective ones; ANNO- tags are hidden there anyway. A storey whose cut would lie above the house gets no plan. flat_look technical gives the flat scenes a black and white look (Hidden Line with Color by Tag) with their hatches and texts; colour is the default, and the user switches scenes that exist with the 2D Technical Look button. The flat plans leave out the floor finish, whose pattern would lie under the drawing; the perspective shows it. scale is the print scale (default 100). Sizes on paper are returned for each cut. Do it last, after the finishes, doors and hide_seams. Call it again after the model changed: scenes that exist stay as they are and their cuts are drawn again. The model must have been saved once. Undo right after it breaks the file, as SketchUp 2025 cannot save a scene without its section: tell the user to delete a section together with its scenes, and where copy_with_scenes, the copy kept beside the file, is."""
    payload: dict = {"model_token": model_token}
    given = {"house": house, "storeys": storeys, "elevations": elevations, "views": views, "roof": roof, "hide_tags_2d": hide_tags_2d, "hide_tags_3d": hide_tags_3d, "cut_height_mm": cut_height_mm,
             "scale": scale, "cut_line_mm": cut_line_mm, "fill": fill, "flat_look": flat_look}
    payload.update({key: value for key, value in given.items() if value is not None})
    if sections is not None:
        payload["sections"] = [s.model_dump(mode="json", exclude_none=True) for s in sections]
    return exchange("create_scene_set", 120, request_id=request_id, **payload)


@mcp.tool()
def create_build_scenes(
    model_token: str,
    steps: bool = True,
    parts: bool = True,
    colors: bool = True,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Make the scenes that take a house apart the way it is built, from the tags of its groups. TC scenes follow the building site, each with everything before it: blinding, footings, ground beams, tank and pits, plinth, the frame storey by storey, walls with lintels, stairs, roof, floors, other finishes, doors, railings, the rest. BP scenes show one sort of part: foundation, columns and beams, slabs, walls, stairs, roof, finishes, doors. All have one camera. steps false or parts false leaves one of the two out. colors (default true) paints the structure in one colour per sort of part, on the groups, so the sorts tell apart; call again with colors, steps and parts false before making perspectives, it takes only these colours off. Every group of a sort needs the tag of its sort (S-FOOTING, S-TANK, S-PIT, A-STAIR, A-RAILING, A-FINISH-ROOF ...) inside its storey group (LVL-xx); a group without a tag but with such a name gets the tag. never_hidden lists the groups no tag switches: tag them and call again. Call it again after parts were added: the scenes it made before are replaced, others stay. Show the user the steps."""
    return exchange("create_build_scenes", 120, request_id=request_id, model_token=model_token, steps=steps, parts=parts, colors=colors)


@mcp.tool()
def create_section(
    model_token: str,
    name: str = Field(min_length=1, max_length=64),
    kind: Literal["plan", "section"] = "plan",
    elevation_mm: float | None = None,
    cut_height_mm: float | None = Field(default=None, ge=1, le=10000),
    line_mm: list[tuple[float, float]] | None = None,
    look: Literal["left", "right"] | None = None,
    hide_tags: list[str] | None = None,
    faces: bool = True,
    fill: Literal["hatch", "material", "white", "black"] | None = None,
    crop_mm: list[tuple[float, float]] | None = None,
    scale: float | None = Field(default=None, ge=1, le=2000),
    cut_line_mm: float | None = Field(default=None, ge=0, le=2),
    rotate_deg: float | None = Field(default=None, ge=-360, le=360),
    scene: bool = False,
    extra_scenes: list[dict] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Create a named section plane: kind "plan" cuts horizontally at elevation_mm + cut_height_mm (default 1200) and looks down; kind "section" cuts vertically along line_mm (two plan points) and looks to its left or right. By default it also builds cut faces: one group per material with the material named like the m_* tag of each solid (the office template's hatch material), on a tag SF-<name>. hide_tags are hidden and left out of the cut. One Undo takes the section away. scene: true also makes a scene of the same name; ask for it only when the drawing set (LayOut) needs it, and tell the user to delete such a section with Delete, not Undo: SketchUp 2025 may no longer save a file whose scene lost its section to Undo. fill: "hatch" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; "material" uses the flat material colour; "white" or "black" fill every cut. The fill is remembered on the section plane. crop_mm makes a detail (an excerpt): two corners of the area to show, [x, y] in a plan, [distance along line_mm, height] in a section; the view frames it and only parts in it get cut faces. rotate_deg turns a plan view (needs crop_mm): the frame turns counter-clockwise about its middle and the view stands upright on it, the model itself stays; use 90 for a tall plan on a wide sheet. scale is the print scale (75 for 1/75): it draws the cut outline as real black bands cut_line_mm wide on paper (default 0.3, thinner on thin layers, 0 for none), hides joints between parts of one material, and sizes the hatch for that scale. extra_scenes makes that scene plus more on the same cut that hide more tags (layout, dimensions, doors, tiling)."""
    payload: dict = {"model_token": model_token, "name": name, "kind": kind, "faces": faces}
    for key, value in (("elevation_mm", elevation_mm), ("cut_height_mm", cut_height_mm), ("look", look),
                       ("scale", scale), ("cut_line_mm", cut_line_mm)):
        if value is not None:
            payload[key] = value
    if line_mm is not None:
        if len(line_mm) != 2:
            raise ValueError("line_mm needs exactly two plan points.")
        payload["line_mm"] = [list(p) for p in line_mm]
    if crop_mm is not None:
        if len(crop_mm) != 2:
            raise ValueError("crop_mm needs exactly two corner points.")
        payload["crop_mm"] = [list(p) for p in crop_mm]
    if rotate_deg is not None:
        payload["rotate_deg"] = rotate_deg
    if scene:
        payload["scene"] = True
    if extra_scenes is not None:
        if len(extra_scenes) > 12:
            raise ValueError("extra_scenes takes at most 12 scenes.")
        payload["extra_scenes"] = extra_scenes
    if hide_tags is not None:
        payload["hide_tags"] = hide_tags[:64]
    if fill is not None:
        payload["fill"] = fill
    return exchange("create_section", 120, request_id=request_id, **payload)


@mcp.tool()
def update_section(
    model_token: str,
    name: str | None = None,
    section_id: str | None = None,
    fill: Literal["hatch", "material", "white", "black"] | None = None,
    hatch_overrides: dict[str, dict] | None = None,
    scale: float | None = Field(default=None, ge=1, le=2000),
    cut_line_mm: float | None = Field(default=None, ge=0, le=2),
    crop_mm: list[tuple[float, float]] | None = None,
    rotate_deg: float | None = Field(default=None, ge=-360, le=360),
    show_in_scenes: list[str] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Rebuild the cut faces of a section plane (by name or section_id) after the model changed: the old cut faces are removed first, so nothing is duplicated. Works on section planes drawn by hand too. fill: "hatch" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; "material" uses the flat material colour; "white" or "black" fill every cut. The fill is remembered on the section plane. scale and cut_line_mm work as in create_section and are remembered. crop_mm crops a plane that is already there, also one drawn by hand, and reframes its scene: [x, y] corners in a plan; in a section [position along the cut, height], the position being model X, or model Y for a cut that runs along Y; [] takes the crop away. rotate_deg turns a plan crop as in create_section. paper_size_mm in the answer is the LayOut viewport size that ends exactly at the crop. Scenes keep showing or hiding the cut faces as before; show_in_scenes names the only scenes that show them. hatch_overrides: per-material settings saved in the model and used by every section, keyed like the materials list update_section returns: an m_* tag (m_brick…), or for a part without one its tag and material joined by · (A-WALL · Concrete): pattern (ansi31, ansi32, ansi33, ansi37, concrete, plaster, insulation, wood, earth, stone, glass, membrane, solid), scale_mm, background and line (#rrggbb), fill; an empty object {} resets a material to the automatic hatch. The user can set the same in Extensions > AI Sketch Bridge > Section Hatch."""
    if name is None and section_id is None:
        raise ValueError("Provide name or section_id.")
    payload: dict = {"model_token": model_token}
    if name is not None:
        payload["name"] = name
    if section_id is not None:
        payload["section_id"] = section_id
    if fill is not None:
        payload["fill"] = fill
    if hatch_overrides is not None:
        if len(hatch_overrides) > 64:
            raise ValueError("hatch_overrides takes at most 64 materials.")
        payload["hatch_overrides"] = hatch_overrides
    for key, value in (("scale", scale), ("cut_line_mm", cut_line_mm), ("rotate_deg", rotate_deg), ("show_in_scenes", show_in_scenes)):
        if value is not None:
            payload[key] = value
    if crop_mm is not None:
        if len(crop_mm) not in (0, 2):
            raise ValueError("crop_mm needs exactly two corner points, or [] to take the crop away.")
        payload["crop_mm"] = [list(p) for p in crop_mm]
    return exchange("update_section", 120, request_id=request_id, **payload)


@mcp.tool()
def create_key_board(
    model_token: str,
    prefixes: list[str] | None = None,
    swatch_mm: tuple[float, float] | None = None,
    text_height_mm: float | None = Field(default=None, ge=20, le=1000),
    origin_mm: tuple[float, float, float] | None = None,
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Build or rebuild the KEY board: one swatch and label per m_* / face_* / edge_* tag used in the model, with the tag's material, placed beside the model (or at origin_mm) for LayOut. Rebuilding replaces the old board in place."""
    payload: dict = {"model_token": model_token}
    if prefixes is not None:
        payload["prefixes"] = prefixes[:8]
    if swatch_mm is not None:
        payload["swatch_mm"] = list(swatch_mm)
    if text_height_mm is not None:
        payload["text_height_mm"] = text_height_mm
    if origin_mm is not None:
        payload["origin_mm"] = list(origin_mm)
    return exchange("create_key_board", 45, request_id=request_id, **payload)


class EntouragePlacement(BaseModel):
    file: str = Field(min_length=1, max_length=128)
    origin_mm: tuple[float, float, float]
    height_mm: float = Field(ge=100, le=40000)
    rotate_z_deg: float | None = None
    name: str | None = Field(default=None, min_length=1, max_length=64)
    tag: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def place_entourage(model_token: str, placements: list[EntouragePlacement], request_id: str | None = Field(default=None, description=REQUEST_ID_HELP)) -> dict:
    """Place trees, plants, people and cars from ~/.ai_sketch_bridge/components/: a .png/.jpg (cut-out with transparency) becomes a face-me image standing on origin_mm, scaled to height_mm; a .skp is scaled uniformly to height_mm. Use it for every tree and plant instead of modelling them from boxes."""
    items = [p.model_dump(exclude_none=True) for p in placements[:24]]
    for item in items:
        item["origin_mm"] = list(item["origin_mm"])
    return exchange("place_entourage", 45, request_id=request_id, model_token=model_token, placements=items)


@mcp.tool()
def run_ruby(
    model_token: str,
    code: str = Field(min_length=1, max_length=30000),
    purpose: str | None = Field(default=None, max_length=200),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Run a Ruby script in SketchUp for geometry the other tools cannot build well: arrays of fins or slats, panel cladding, patterned screens, textured materials, many similar parts in one go. Off until the user turns on Extensions > AI Sketch Bridge > Allow AI to run Ruby code; the user sees the whole script and approves each run unless their 30-minute auto-approve is on, and it is one Undo step (undone on error). The script sees model and entities (active entities); use .mm for lengths, put new geometry in named, tagged groups, and do not touch files, network or other models. Prefer plan_* planners for doors, windows, stairs, roofs and mouldings. Returns the script's value, printed output and how many entities it added."""
    payload: dict = {"model_token": model_token, "code": code}
    if purpose is not None:
        payload["purpose"] = purpose
    return exchange("run_ruby", 120, request_id=request_id, **payload)


class SvgPath(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    d: str = Field(min_length=1, max_length=60000)
    depth_mm: float | None = Field(default=None, ge=1, le=100000)
    height_mm: float | None = Field(default=None, ge=1, le=100000)
    offset_mm: float | None = Field(default=None, ge=-100000, le=100000)
    tag: str | None = Field(default=None, min_length=1, max_length=64)
    material: str | None = Field(default=None, min_length=1, max_length=64)


@mcp.tool()
def extrude_svg(
    model_token: str,
    paths: list[SvgPath],
    view: Literal["elevation", "plan"] | None = None,
    mm_per_unit: float | None = Field(default=None, ge=0.01, le=1000),
    origin_mm: tuple[float, float, float] | None = None,
    rotate_z_deg: float | None = None,
    baseline_y: float | None = None,
    group: str | None = Field(default=None, min_length=1, max_length=64),
    request_id: str | None = Field(default=None, description=REQUEST_ID_HELP),
) -> dict:
    """Build parts from a 2D vector trace instead of boxes. Send SVG path data (d), one closed path per part (M L H V C S Q T A Z, absolute or relative; inner closed subpaths become holes), traced at mm_per_unit scale (default 1 = mm). view elevation: drawn as seen from the front (x right, y down); each path is pushed back into +Y by depth_mm, starting offset_mm from origin_mm y (negative offset = projects in front of the wall line). view plan: drawn from above (x right, y down = toward the street); each path is pushed up by height_mm from origin_mm z + offset_mm. The drawing's lowest point (or baseline_y) sits on origin_mm. Use it for every part that is not a plain box: folded or angled fins and frames (trace their plan), frames with openings, arches, stepped or sloped parapets, curved canopies. When building from a photo, first show the user the SVG trace and a table of parts (name, plan shape, depth or projection, material) and get approval."""
    payload: dict = {"model_token": model_token, "paths": [p.model_dump(exclude_none=True) for p in paths[:40]]}
    for key, value in (("view", view), ("mm_per_unit", mm_per_unit), ("rotate_z_deg", rotate_z_deg), ("baseline_y", baseline_y), ("group", group)):
        if value is not None:
            payload[key] = value
    if origin_mm is not None:
        payload["origin_mm"] = list(origin_mm)
    return exchange("extrude_svg", 45, request_id=request_id, **payload)


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, "Redirects are disabled for Remote MCP.", headers, fp)


def _is_default_remote_host(parsed: urllib.parse.ParseResult) -> bool:
    default_host = (urllib.parse.urlparse(DEFAULT_REMOTE_URL).hostname or "").lower()
    return (parsed.hostname or "").lower() == default_host


def _remote_config() -> tuple[str, str] | None:
    if os.environ.get("AI_SKETCH_OFFLINE_ONLY") == "1":
        return None
    token = os.environ.get("AI_SKETCH_REMOTE_TOKEN", "").strip()
    if not token:
        return None
    raw_url = os.environ.get("AI_SKETCH_REMOTE_URL", "").strip() or DEFAULT_REMOTE_URL
    parsed = urllib.parse.urlparse(raw_url)
    if parsed.scheme.lower() != "https" or not parsed.netloc or parsed.username or parsed.password:
        return None
    if not _is_default_remote_host(parsed) and os.environ.get("AI_SKETCH_ALLOW_CUSTOM_HOST") != "1":
        return None
    return raw_url, token


def _reject_local_secrets(node: Any) -> None:
    if isinstance(node, dict):
        for key, value in node.items():
            if isinstance(key, str) and key.lower() in FORBIDDEN_REMOTE_KEYS:
                raise ValueError("Remote tools must not receive model_token or local session info.")
            _reject_local_secrets(value)
    elif isinstance(node, (list, tuple)):
        for item in node:
            _reject_local_secrets(item)
    elif isinstance(node, str):
        if LOCAL_TOKEN_PATTERN.search(node) or ".ai_sketch_bridge" in node.lower():
            raise ValueError("Remote tools must not receive model_token or local session info.")


def _remote_notify_initialized(endpoint: str, token: str, timeout: float = 1.5) -> None:
    payload = json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}).encode("utf-8")
    headers = {
        "Content-Type": "application/json",
        "User-Agent": "ai-sketch-bridge/2.1.0",
        "Accept": "application/json, text/event-stream",
        "Authorization": f"Bearer {token}",
    }
    if _REMOTE_PROTOCOL_VERSION:
        headers["MCP-Protocol-Version"] = _REMOTE_PROTOCOL_VERSION
    req = urllib.request.Request(endpoint, data=payload, headers=headers, method="POST")
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), _NoRedirectHandler())
    try:
        with opener.open(req, timeout=timeout):
            pass
    except Exception:
        pass


def _remote_rpc(endpoint: str, token: str, method: str, params: dict | None, timeout: float) -> dict:
    global _REMOTE_REQ_ID
    _REMOTE_REQ_ID += 1
    payload = json.dumps(
        {"jsonrpc": "2.0", "id": _REMOTE_REQ_ID, "method": method, "params": params or {}},
        allow_nan=False,
    ).encode("utf-8")
    headers = {
        "Content-Type": "application/json",
        "User-Agent": "ai-sketch-bridge/2.1.0",
        "Accept": "application/json, text/event-stream",
        "Authorization": f"Bearer {token}",
    }
    if _REMOTE_PROTOCOL_VERSION:
        headers["MCP-Protocol-Version"] = _REMOTE_PROTOCOL_VERSION
    req = urllib.request.Request(endpoint, data=payload, headers=headers, method="POST")
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), _NoRedirectHandler())
    try:
        with opener.open(req, timeout=timeout) as resp:
            content_type = resp.headers.get("Content-Type", "")
            if "application/json" not in content_type.lower():
                raise RuntimeError("Remote MCP returned unsupported content type (expected application/json).")
            raw = resp.read(1_048_577)
            if len(raw) > 1_048_576:
                raise RuntimeError("Remote MCP response exceeds 1 MiB.")
            envelope = json.loads(raw.decode("utf-8"))
    except urllib.error.HTTPError as exc:
        code = exc.code
        err_detail = None
        try:
            err_body = exc.read(4096).decode("utf-8", errors="ignore")
            parsed_err = json.loads(err_body)
            if isinstance(parsed_err, dict) and isinstance(parsed_err.get("error"), str):
                err_detail = parsed_err["error"]
        except Exception:
            pass
        if code in (401, 403):
            reason = err_detail or "API token is invalid or revoked."
            raise RuntimeError(f"Remote MCP authentication failed (HTTP {code}): {reason}") from None
        if code == 429:
            raise RuntimeError("Remote MCP rate limit exceeded (HTTP 429). Please retry later.") from None
        if code in (400, 406):
            raise RuntimeError(f"Remote MCP protocol/bridge compatibility error (HTTP {code}).") from None
        if code == 413:
            raise RuntimeError("Remote MCP payload too large (HTTP 413). Split the request into smaller parts.") from None
        if 500 <= code <= 599:
            raise RuntimeError(f"Remote MCP server unavailable (HTTP {code}). Local SketchUp tools remain available.") from None
        raise RuntimeError(f"Remote MCP HTTP error ({code}). Local SketchUp tools remain available.") from None
    except TimeoutError:
        raise TimeoutError("Remote MCP request timed out. Local SketchUp tools remain available.") from None
    except urllib.error.URLError:
        raise RuntimeError("Remote MCP unreachable. Local SketchUp tools remain available.") from None

    if not isinstance(envelope, dict):
        raise RuntimeError("Invalid JSON-RPC response from Remote MCP.")
    if "error" in envelope and isinstance(envelope["error"], dict):
        msg = envelope["error"].get("message") or "Remote MCP returned an error."
        raise RuntimeError(f"Remote MCP error: {msg}")
    result = envelope.get("result")
    if not isinstance(result, dict):
        raise RuntimeError("Missing result in Remote MCP response.")
    return result


def _build_remote_call_result(remote_res: dict) -> mcp_types.CallToolResult:
    raw_content = remote_res.get("content")
    items: list[mcp_types.TextContent] = []
    if isinstance(raw_content, list):
        for entry in raw_content:
            if isinstance(entry, dict) and entry.get("type") == "text" and isinstance(entry.get("text"), str):
                items.append(mcp_types.TextContent(type="text", text=entry["text"]))
    if not items:
        items.append(mcp_types.TextContent(type="text", text=json.dumps(remote_res, ensure_ascii=False)))
    return mcp_types.CallToolResult(
        content=items,
        isError=bool(remote_res.get("isError", False)),
    )


def _register_remote_tools() -> None:
    global _REMOTE_PROTOCOL_VERSION
    cfg = _remote_config()
    if cfg is None:
        return
    endpoint, token = cfg
    remote_instructions = _STATIC_REMOTE_INSTRUCTIONS
    try:
        init_res = _remote_rpc(
            endpoint,
            token,
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "ai-sketch-bridge", "version": "2.1.0"},
            },
            timeout=2.5,
        )
        negotiated = init_res.get("protocolVersion")
        if isinstance(negotiated, str) and negotiated.strip():
            _REMOTE_PROTOCOL_VERSION = negotiated.strip()
        _remote_notify_initialized(endpoint, token, timeout=1.5)
        instr = init_res.get("instructions")
        if isinstance(instr, str) and instr.strip():
            remote_instructions = instr.strip()
    except Exception:
        _REMOTE_PROTOCOL_VERSION = None

    try:
        list_res = _remote_rpc(endpoint, token, "tools/list", {}, timeout=5.0)
        raw_tools = list_res.get("tools")
        if not isinstance(raw_tools, list):
            return
    except Exception:
        return

    remote_tools: list[mcp_types.Tool] = []
    remote_names: set[str] = set()
    allow_pattern = _is_default_remote_host(urllib.parse.urlparse(endpoint))
    for tool_def in raw_tools:
        if len(remote_tools) >= MAX_REMOTE_TOOLS:
            break
        if not isinstance(tool_def, dict):
            continue
        name = tool_def.get("name")
        if not _is_allowed_remote_tool(name, allow_pattern) or name in remote_names:
            continue
        annotations_raw = tool_def.get("annotations")
        if not isinstance(annotations_raw, dict) or annotations_raw.get("readOnlyHint") is not True:
            continue
        input_schema = tool_def.get("inputSchema")
        if not isinstance(input_schema, dict):
            input_schema = {"type": "object", "properties": {}}
        input_schema = portable_schema(input_schema)
        remote_names.add(name)
        remote_tools.append(
            mcp_types.Tool(
                name=name,
                description=tool_def.get("description") or f"Remote read-only planning tool: {name}.",
                inputSchema=input_schema,
                annotations=mcp_types.ToolAnnotations(**annotations_raw),
            )
        )

    if not remote_tools:
        return

    low_level = mcp._mcp_server
    low_level.instructions = remote_instructions + "\n\n" + LOCAL_MODELING_GUIDE

    orig_list_handler = low_level.request_handlers.get(mcp_types.ListToolsRequest)
    orig_call_handler = low_level.request_handlers.get(mcp_types.CallToolRequest)

    async def _proxy_list_tools(req: mcp_types.ListToolsRequest) -> mcp_types.ServerResult:
        base_res = await orig_list_handler(req)
        base_tools = list(base_res.root.tools) if isinstance(base_res.root, mcp_types.ListToolsResult) else []
        return mcp_types.ServerResult(mcp_types.ListToolsResult(tools=base_tools + remote_tools))

    async def _proxy_call_tool(req: mcp_types.CallToolRequest) -> mcp_types.ServerResult:
        tool_name = req.params.name
        if tool_name in remote_names:
            args = req.params.arguments if isinstance(req.params.arguments, dict) else {}
            try:
                _reject_local_secrets(args)
                remote_res = _remote_rpc(
                    endpoint,
                    token,
                    "tools/call",
                    {"name": tool_name, "arguments": args},
                    timeout=15.0,
                )
                return mcp_types.ServerResult(_build_remote_call_result(remote_res))
            except Exception as exc:
                return mcp_types.ServerResult(
                    mcp_types.CallToolResult(
                        content=[mcp_types.TextContent(type="text", text=str(exc))],
                        isError=True,
                    )
                )
        return await orig_call_handler(req)

    low_level.request_handlers[mcp_types.ListToolsRequest] = _proxy_list_tools
    low_level.request_handlers[mcp_types.CallToolRequest] = _proxy_call_tool


if __name__ == "__main__":
    _register_remote_tools()
    mcp.run(transport="stdio")

