// Zero-dependency local STDIO MCP adapter & optional stateless Remote MCP gateway for AI Sketch Bridge.
// Node.js >= 18.17 (Windows & macOS). Zero native binaries, zero .exe compilation.
// Offline with zero network access when no API token is configured; when a token is configured,
// sends only allowlisted read-only remote planning tool arguments over HTTPS.
// No local TCP listeners, no arbitrary Ruby evaluation, and no local session/model_token sent remotely.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

export const NAME = 'ai-sketch-bridge';
export const VERSION = '2.1.0';
export const DEFAULT_REMOTE_URL = 'https://mcp.ktsdata.com/mcp';
export const LOCAL_MODELING_GUIDE =
  "Modeling guide (local): pick the tool by shape, not by habit. Plain rectangular block: create_boxes. Folded, angled, L/U-shaped or chamfered part, frame with openings, arch: create_extrusions with its plan or elevation profile, or extrude_svg with a traced SVG path. Sloped roof or face: plan_hip_roof or create_mesh. Ledge, cornice, handrail: follow_me or plan_molding. Cut-out: boolean_solid. End of a bar, beam, truss member or wall that meets a curved or sloped part: build it a little long, then fit_to_part. Many repeated slats, fins or panels: run_ruby when the user allows it. Doors and windows: place_doors fills the openings of walls with a type from plan_doors; plan_door_window or plan_arch_opening for one read from a detail. Trees and plants: place_entourage. Building from a photo or render: 1) trace the facade, and the plan of every folded or projecting part, as SVG at real scale; 2) list every part with its plan shape (box, folded, angled, sloped, curved), projection or depth and material; 3) show both to the user and wait for approval; 4) build; 5) capture_view from the photo's angle and list what still differs, then fix it; 6) check_model. Keep floors as LVL-xx groups and every part a named, tagged group with an m_* material tag on its innermost group.";

export const STATIC_REMOTE_FALLBACK_INSTRUCTIONS =
  'AI Sketch Bridge provides 26 local SketchUp tools and optional read-only remote planning tools. ' +
  'Always start with model_info to inspect installed_extensions and tags_summary automatically (without asking the user). ' +
  'Tag every created Group/Component from the start: reuse the model\'s existing tags, or call setup_tags with preset "ifc_bim" first if tags_summary.standard_detected is "none". ' +
  'Nest geometry for section hatching: innermost group per material tagged with a tags_summary.material_tags name (m_* convention, e.g. m_brick#1, m_concrete#1), inside an element group (A-WALL, S-SLAB), inside a storey group (LVL-01); intermediate groups stay Untagged. ' +
  'Leverage installed third-party extensions when appropriate. ' +
  'Remote tools return data recipes only; apply geometry locally with model_token after SketchUp confirmation.';
export const PROTOCOLS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
export const ALLOWED_REMOTE_TOOLS = [
  'remote_status',
  'plan_box',
  'plan_hip_roof',
  'plan_opening',
  'plan_molding',
  'plan_stair',
  'plan_lathe',
  'plan_loft',
  'check_assembly',
];
export const REMOTE_PLAN_TOOL_PATTERN = /^plan_[a-z][a-z0-9_]{1,58}$/;
export const MAX_REMOTE_TOOLS = 32;
// plan_* names beyond the static allowlist are accepted only from the default (owner-operated) host.
// Remote planners describe inputs with draft-07 JSON Schema: tuple `items` arrays and `$ref` pointers.
// ChatGPT and Gemini-based apps (Antigravity) silently drop any tool whose schema uses them, so the AI
// saw only remote_status. Rewrite each schema into the plain subset every client accepts.
export function portableSchema(schema) {
  if (!schema || typeof schema !== 'object' || Array.isArray(schema)) return { type: 'object', properties: {} };
  const root = schema;
  const lookup = (ref) => {
    if (typeof ref !== 'string' || !ref.startsWith('#')) return null;
    let node = root;
    for (const raw of ref.slice(1).split('/').filter(Boolean)) {
      const key = raw.replace(/~1/g, '/').replace(/~0/g, '~');
      if (!node || typeof node !== 'object' || !(key in node)) return null;
      node = node[key];
    }
    return node && typeof node === 'object' ? node : null;
  };
  const walk = (node, depth, refs, props = false) => {
    if (Array.isArray(node)) return node.map((v) => walk(v, depth + 1, refs));
    if (!node || typeof node !== 'object') return node;
    if (depth > 64) return {};
    // A map of property names: every value is a schema, no keyword lives here.
    if (props) return Object.fromEntries(Object.entries(node).map(([k, v]) => [k, walk(v, depth + 1, refs)]));
    if (typeof node.$ref === 'string') {
      const target = refs.includes(node.$ref) ? null : lookup(node.$ref);
      const { $ref, ...rest } = node;
      return walk({ ...(target || {}), ...rest }, depth + 1, [...refs, $ref]);
    }
    const out = {};
    for (const [k, v] of Object.entries(node)) {
      if (k === '$schema' || k === 'definitions' || k === '$defs') continue;
      out[k] = walk(v, depth + 1, refs, k === 'properties' || k === 'patternProperties');
    }
    if (Array.isArray(out.items)) {
      const parts = out.items;
      const n = parts.length;
      const same = parts.every((p) => JSON.stringify(p) === JSON.stringify(parts[0]));
      out.items = n === 0 ? {} : same ? parts[0] : { anyOf: parts };
      if (out.minItems === undefined) out.minItems = n;
      if (out.maxItems === undefined && out.additionalItems === false) out.maxItems = n;
      delete out.additionalItems;
    }
    // Keywords outside the OpenAPI subset some clients read: keep the meaning, loosen only the edge.
    if (typeof out.exclusiveMinimum === 'number') {
      if (out.minimum === undefined) out.minimum = out.exclusiveMinimum;
      delete out.exclusiveMinimum;
    }
    if (typeof out.exclusiveMaximum === 'number') {
      if (out.maximum === undefined) out.maximum = out.exclusiveMaximum;
      delete out.exclusiveMaximum;
    }
    if ('const' in out) {
      out.enum = [out.const];
      delete out.const;
    }
    return out;
  };
  const result = walk(root, 0, []);
  if (result.type === undefined) result.type = 'object';
  return result;
}

export function isAllowedRemoteTool(name, { allowPattern = true } = {}) {
  return (
    typeof name === 'string' &&
    !KNOWN_TOOLS.includes(name) &&
    (ALLOWED_REMOTE_TOOLS.includes(name) || (allowPattern && REMOTE_PLAN_TOOL_PATTERN.test(name)))
  );
}
export function remoteToolPolicy(cfg) {
  let allowPattern = false;
  try {
    allowPattern = Boolean(cfg?.endpoint) && isDefaultRemoteHost(new URL(cfg.endpoint));
  } catch {
    allowPattern = false;
  }
  return { allowPattern };
}
export const KNOWN_TOOLS = [
  'model_info',
  'list_materials',
  'list_entities',
  'inspect_entities',
  'capture_view',
  'list_extensions',
  'select_entities',
  'read_drawing',
  'check_clashes',
  'check_model',
  'create_boxes',
  'create_extrusions',
  'create_walls',
  'create_finishes',
  'hide_seams',
  'edit_openings',
  'fit_to_part',
  'place_doors',
  'create_mesh',
  'create_curves',
  'follow_me',
  'boolean_solid',
  'apply_materials',
  'group_entities',
  'transform_entities',
  'clone_entities',
  'delete_entities',
  'place_component',
  'setup_tags',
  'create_section',
  'update_section',
  'create_scene_set',
  'create_build_scenes',
  'create_key_board',
  'place_entourage',
  'run_ruby',
  'extrude_svg',
  'save_project',
  'read_project',
  'crop_image',
  'cover_doors',
  'read_plan2d',
  'edit_plan2d',
  'find_objects',
  'place_objects',
  'annotate_plans',
];


// place_doors: what one opening, or the whole call, can say about its unit.
const doorType = { type: 'string', pattern: '^[a-z][a-z0-9_]{1,40}$' };
const doorFields = {
  type: doorType,
  hinge: { type: 'string', enum: ['left', 'right', 'both'] },
  swing: { type: 'string', enum: ['in', 'out'] },
  open_deg: { type: 'number', minimum: 0, maximum: 90 },
  flip: { type: 'boolean' },
  opening_shape: { type: 'string', enum: ['arched', 'half_round', 'low_arch', 'rectangular', 'round'] },
  width_mm: { type: 'number', minimum: 50 },
  height_mm: { type: 'number', minimum: 50 },
  sill_mm: { type: 'number', minimum: 0 },
  options: { type: 'object', additionalProperties: true },
};
export const PLACE_DOORS_KEYS = ['wall_ids', 'door_ids', 'openings', 'selection', 'all', 'door_type', 'window_type', ...Object.keys(doorFields), 'tag_map', 'dry_run'];

export const READ_DRAWING_DESCRIPTION =
  'Read a DXF (ASCII) or DWG drawing on this computer (read-only; a DWG keeps its texts and dimensions only when AutoCAD is installed there, which the plugin then uses by itself; otherwise prefer a DXF). mode "recognize" is the first step for a floor plan: it finds walls, doors, windows, columns and room names by itself and returns them as a draft in mm, with a list of everything to check with the user (layer_roles names the layers when they are unclear, a file with the plans of several floors is answered with that list first: each plan with its title, the storeys it seems to be, its region and the origin_mm that lays it over the others; region picks one plan of a sheet, storey numbers the floor, origin_mm is the point of this plan that lies above the origin of storey 1, so that the storeys line up). mode "summary" lists units, extents, layers with entity counts, blocks with sizes and title/attribute texts with positions. mode "extract" returns lines, polylines, circles, arcs, texts, dimensions (measured value_mm), block inserts (bbox_mm, attributes) and hatches inside a region, filtered by layers and types, in mm relative to origin_mm; expand_blocks returns the geometry inside named blocks such as grid blocks. Build a dimension table from it and have the user approve it before modeling. It does not decide what a layer means: ask the user when layer names are unclear.';
const xy = { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } };
export const READ_DRAWING_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['path'],
  properties: {
    path: { type: 'string', minLength: 1, maxLength: 1024 },
    mode: { type: 'string', enum: ['summary', 'extract', 'recognize'] },
    region: {
      type: 'object',
      additionalProperties: false,
      required: ['min_mm', 'max_mm'],
      properties: { min_mm: xy, max_mm: xy },
    },
    origin_mm: xy,
    layers: { type: 'array', minItems: 1, maxItems: 64, items: { type: 'string', minLength: 1, maxLength: 255 } },
    types: {
      type: 'array',
      minItems: 1,
      maxItems: 8,
      items: { type: 'string', enum: ['line', 'polyline', 'circle', 'arc', 'text', 'dimension', 'insert', 'hatch'] },
    },
    expand_blocks: { type: 'array', minItems: 1, maxItems: 16, items: { type: 'string', minLength: 1, maxLength: 255 } },
    limit: { type: 'integer', minimum: 1, maximum: 2000 },
    layer_roles: {
      type: 'object',
      additionalProperties: false,
      properties: Object.fromEntries(['wall', 'door', 'window', 'column', 'ignore'].map((role) => [role, { type: 'array', maxItems: 64, items: { type: 'string', minLength: 1, maxLength: 255 } }])),
    },
    storey: { type: 'integer', minimum: 1, maximum: 60 },
  },
};
const READ_DRAWING_KEYS = ['path', 'mode', 'region', 'origin_mm', 'layers', 'types', 'expand_blocks', 'limit', 'layer_roles', 'storey'];
export const READ_PROJECT_DESCRIPTION =
  'Read the project record kept in this .skp by save_project: record (the JSON object as saved, or null when there is none), revision, saved_at, the reference images with exists and hash_matches (false when the file was moved or changed), and locked_sizes with size_checks: each approved size measured again on the model as pass, fail or unverified. plan_check: the walls, columns and openings built with create_walls, compared with the plan they were built from. Read-only. Call it at the start of every new chat about a model, before building, so work goes on from the saved record instead of starting over.';
export const SAVE_PROJECT_DESCRIPTION =
  'Keep a project record inside the .skp so any later chat, with any AI client, can go on from it: record is a JSON object of your own (dimensions read from drawings, levels, checklist, assumptions, answers, build progress), at most 64 KB, stored as is without being checked. Send base_revision = the revision read_project returned (0 or none for a model without a record); a stale revision is refused so two chats do not overwrite each other. image_paths: up to 8 reference images on this computer the user chose (png, jpg, jpeg, webp, pdf); in a saved model they are copied to a folder next to the .skp named <model>_AI_Sketch_Bridge, never overwriting another file, and each is kept with its name, path and sha256. One undo step; asks the user like other edits. Nothing is sent to the remote planner. locked_sizes: sizes the user approved (up to 64): target (a part name or persistent id), axis x, y or z along the part\'s own axes, value_mm, tolerance_mm and source (where the size came from: drawing, dimension text, user). Leave locked_sizes out to keep the saved list, send [] to clear it. read_project and check_model measure them again and answer pass, fail or unverified for each.';
export const SAVE_PROJECT_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['model_token', 'record'],
  properties: {
    model_token: { type: 'string' },
    record: { type: 'object' },
    base_revision: { type: 'integer', minimum: 0 },
    image_paths: { type: 'array', minItems: 1, maxItems: 8, items: { type: 'string', minLength: 1, maxLength: 1024 } },
    locked_sizes: {
      type: 'array',
      maxItems: 64,
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['target', 'axis', 'value_mm', 'tolerance_mm', 'source'],
        properties: {
          target: { type: 'string', minLength: 1, maxLength: 128 },
          axis: { type: 'string', enum: ['x', 'y', 'z'] },
          value_mm: { type: 'number', minimum: 0.001, maximum: 1000000 },
          tolerance_mm: { type: 'number', minimum: 0, maximum: 1000 },
          source: { type: 'string', minLength: 1, maxLength: 300 },
        },
      },
    },
  },
};
export const SAVE_PROJECT_KEYS = ['model_token', 'record', 'base_revision', 'image_paths', 'locked_sizes', 'request_id'];
export const MAX_LOCKED_SIZES = 64;
// Shape of locked_sizes, checked by every bridge before SketchUp sees it. Returns an error message or null.
export function lockedSizesError(list) {
  if (!Array.isArray(list) || list.length > MAX_LOCKED_SIZES) return `locked_sizes must be a list of at most ${MAX_LOCKED_SIZES} sizes.`;
  const seen = new Set();
  for (const t of list) {
    if (!t || typeof t !== 'object' || Array.isArray(t)) return 'Each locked size must be an object.';
    for (const k of Object.keys(t)) if (!['target', 'axis', 'value_mm', 'tolerance_mm', 'source'].includes(k)) return `Unknown locked size field: ${k}`;
    if (typeof t.target !== 'string' || !t.target.trim() || t.target.length > 128 || /[\x00-\x1f]/.test(t.target)) return 'target must be a part name or persistent id of up to 128 characters.';
    if (!['x', 'y', 'z'].includes(t.axis)) return 'axis must be x, y or z.';
    if (typeof t.value_mm !== 'number' || !Number.isFinite(t.value_mm) || t.value_mm <= 0 || t.value_mm > 1000000) return 'value_mm must be a size above 0 and up to 1000000 mm.';
    if (typeof t.tolerance_mm !== 'number' || !Number.isFinite(t.tolerance_mm) || t.tolerance_mm < 0 || t.tolerance_mm > 1000) return 'tolerance_mm must be from 0 to 1000 mm.';
    if (typeof t.source !== 'string' || !t.source.trim() || t.source.length > 300) return 'source must say where the size came from (up to 300 characters).';
    const key = `${t.target.trim()}:${t.axis}`;
    if (seen.has(key)) return `${key} is listed twice.`;
    seen.add(key);
  }
  return null;
}
export const CROP_IMAGE_DESCRIPTION =
  'Cut a region out of an image file on this computer (png, jpg, jpeg, bmp, tif, webp) at its original resolution, to read small dimension text, levels and labels on a drawing or photo that you only see scaled down. region is [left, top, right, bottom] as shares 0 to 1 of the width and height, from the top left (default: the whole image). The longest side of the result is at most 2000 px; a larger region is scaled down, so crop smaller pieces to read fine text. Read-only: writes a PNG to ~/.ai_sketch_bridge/captures/ and returns its path, the source size and the crop in pixels.';
export const CROP_IMAGE_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['path'],
  properties: {
    path: { type: 'string', minLength: 1, maxLength: 1024 },
    region: { type: 'array', minItems: 4, maxItems: 4, items: { type: 'number', minimum: 0, maximum: 1 } },
  },
};
// cover_doors: company drawings that become samples of the door library.
export const COVER_DOORS_DESCRIPTION =
  'Turn the doors a company has as .skp drawings into finished samples of the door library. The user puts doors aside for you in SketchUp (Doors and Windows, tab Cửa công ty, button Nhờ AI). Without covers: lists the doors that wait, each with its id, the size, leaves and type the plugin read, and picture (seen from the front) and picture_3d: look at the pictures. With covers: decides about each. how standard rebuilds it with a type of plan_doors (call plan_doors without openings for the list), so every setting stays editable: give type and options (leaves, materials, profile, ...) as in place_doors. how keep saves the drawing itself, cut out and cleaned: for lattices, carvings and whatever no type matches. Set name, kind, width_mm, height_mm or opening_shape where the plugin read them wrong; width and height are the wall opening. Writes only to the sample folder; the original files and the model are not changed. The user places the samples from the library window.';
export const COVER_DOORS_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  properties: {
    covers: {
      type: 'array',
      minItems: 1,
      maxItems: 60,
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['id', 'how'],
        properties: {
          id: { type: 'string', pattern: '^s[0-9]{1,6}$' },
          how: { type: 'string', enum: ['standard', 'keep'] },
          name: { type: 'string', minLength: 1, maxLength: 60 },
          kind: { type: 'string', enum: ['door', 'window'] },
          width_mm: { type: 'number', minimum: 100, maximum: 12000 },
          height_mm: { type: 'number', minimum: 100, maximum: 12000 },
          opening_shape: { type: 'string', enum: ['rectangular', 'half_round', 'low_arch', 'round'] },
          type: { type: 'string', pattern: '^[a-z][a-z0-9_]{1,40}$' },
          options: { type: 'object' },
        },
      },
    },
  },
};
const COVER_KEYS = Object.keys(COVER_DOORS_SCHEMA.properties.covers.items.properties);
const MAX_PICTURES = 12;
const MAX_PICTURE_BYTES = 400000;
// The front pictures of the doors that wait, for AI apps that cannot open files of this computer.
export function coverPictures(values) {
  const out = [];
  for (const row of Array.isArray(values?.waiting) ? values.waiting : []) {
    if (out.length >= MAX_PICTURES * 2) break;
    try {
      if (typeof row.picture !== 'string' || !/\.png$/i.test(row.picture) || fs.statSync(row.picture).size > MAX_PICTURE_BYTES) continue;
      out.push({ type: 'text', text: `${row.id}: ${row.name}` }, { type: 'image', data: fs.readFileSync(row.picture).toString('base64'), mimeType: 'image/png' });
    } catch {
      // The numbers are still there without the picture.
    }
  }
  return out;
}
const CROP_IMAGE_PATTERN = /\.(png|jpe?g|bmp|tiff?|webp)$/i;
export const MAX_PROJECT_RECORD_BYTES = 65536;
export const MAX_REQUEST_BYTES = 131072;
const PROJECT_IMAGE_PATTERN = /\.(png|jpe?g|webp|pdf)$/i;

export const READ_PLAN2D_DESCRIPTION =
  "Read the drawing of the 2D plan panel (Extensions > AI Sketch Bridge > 2D Plan) as the user sees it now: plan holds storeys (base_mm, top_mm), grids (grid lines), types (element types with their sizes) and parts (walls, columns, beams, slabs, doors and windows in plan, in mm); null when nothing is drawn yet. changed_in_3d names parts the user changed by hand in the model since they were built. underlays are the drawings the user put under a storey: give read_drawing a .dxf path with its origin_mm and the result lies in the same place as the plan. proposal tells whether the user accepted or declined the last edit_plan2d.A drawing of more than 400 parts comes as parts_per_storey; call again with storey for the parts of one storey. Read-only.";
export const EDIT_PLAN2D_DESCRIPTION =
  "Change the drawing of the 2D plan panel, which the user draws in as well, so both of you work on one plan and SketchUp follows it. The changes show dashed in the panel until the user takes them; with auto-approve on they are drawn at once. Use this instead of create_walls when read_plan2d returns a plan. add takes new parts with the same fields as create_walls (types wall, column, beam, slab, door, window), change takes an id with only the fields that change, remove takes ids of parts or grid lines; a wall takes its doors with it. storeys and grids add new ones or replace those with the same number or id. underlays puts a drawing file under a storey for the user to see and draw over: path, page of a PDF with its print_scale (100 for 1:100), or for a DXF or DWG the origin_mm, region_mm and scaled_by of that plan from read_drawing recognize. With read, for a DXF or DWG, the plugin reads the walls, columns, doors and windows of that plan by itself and adds them all, so do not copy them into add: give door_height_mm, window_height_mm and window_sill_mm as the user says, layer_roles when a layer name is unclear (as in read_drawing). The answer has their number per storey, left_out and check to go through with the user. A tower floor of a thousand parts takes up to a minute, so send one storey per call. Floors that are all alike: read one, build it, and after the user has checked it copy its storey group upwards with clone_entities. A door or window needs in, its ends along the wall and height_mm, a window base_mm too. Walls that meet should touch, not cross: end one at the face of the other. Beams and slabs of a storey carry its floor. note tells the user in one or two sentences what changes. Do not guess sizes the user has not given.";
const EDIT_PLAN2D_LISTS = ['storeys', 'grids', 'underlays', 'add', 'change', 'remove'];
const planPoint = { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } };
const planId = { type: 'string', minLength: 1, maxLength: 64 };
const planPart = (required, extra) => ({
  type: 'array',
  minItems: 1,
  maxItems: 400,
  items: {
    type: 'object',
    additionalProperties: false,
    required,
    properties: {
      id: planId,
      ...extra,
      storey: { type: 'integer', minimum: 1, maximum: 60 },
      ...Object.fromEntries(['x_from', 'x_to', 'y_from', 'y_to', 'base_mm', 'height_mm', 'top_mm'].map((k) => [k, { type: 'number' }])),
      in: planId,
      points_mm: { type: 'array', minItems: 3, maxItems: 200, items: planPoint },
      holes_mm: { type: 'array', maxItems: 20, items: { type: 'array', minItems: 3, maxItems: 200, items: planPoint } },
    },
  },
});
export const EDIT_PLAN2D_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['model_token'],
  properties: {
    model_token: { type: 'string' },
    note: { type: 'string', maxLength: 400 },
    storeys: {
      type: 'array',
      minItems: 1,
      maxItems: 60,
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['storey', 'base_mm', 'top_mm'],
        properties: { storey: { type: 'integer', minimum: 1, maximum: 60 }, name: planId, base_mm: { type: 'number' }, top_mm: { type: 'number' } },
      },
    },
    grids: {
      type: 'array',
      minItems: 1,
      maxItems: 200,
      items: { type: 'object', additionalProperties: false, required: ['id', 'axis', 'at'], properties: { id: planId, axis: { type: 'string', enum: ['x', 'y'] }, at: { type: 'number' } } },
    },
    underlays: {
      type: 'array',
      minItems: 1,
      maxItems: 60,
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['storey', 'path'],
        properties: {
          storey: { type: 'integer', minimum: 1, maximum: 60 },
          path: { type: 'string', minLength: 1, maxLength: 1024 },
          page: { type: 'integer', minimum: 1, maximum: 2000 },
          print_scale: { type: 'number', exclusiveMinimum: 0 },
          origin_mm: planPoint,
          region_mm: { type: 'object', additionalProperties: false, required: ['min_mm', 'max_mm'], properties: { min_mm: planPoint, max_mm: planPoint } },
          scaled_by: { type: 'number', exclusiveMinimum: 0 },
          read: {
            type: 'object',
            additionalProperties: false,
            required: ['door_height_mm', 'window_height_mm', 'window_sill_mm'],
            properties: {
              door_height_mm: { type: 'number', exclusiveMinimum: 0 },
              window_height_mm: { type: 'number', exclusiveMinimum: 0 },
              window_sill_mm: { type: 'number', minimum: 0 },
              layer_roles: READ_DRAWING_SCHEMA.properties.layer_roles,
            },
          },
        },
      },
    },
    add: planPart(['id', 'type'], { type: { type: 'string', enum: ['wall', 'column', 'beam', 'slab', 'door', 'window'] } }),
    change: planPart(['id'], {}),
    remove: { type: 'array', minItems: 1, maxItems: 400, items: planId },
  },
};

// cover_doors writes to the folder of the samples, never to the model, so it needs no model_token.
const READ_ONLY_TOOLS = new Set([
  'find_objects',
  'read_plan2d',
  'cover_doors',
  'model_info',
  'list_materials',
  'list_entities',
  'inspect_entities',
  'capture_view',
  'list_extensions',
  'select_entities',
  'read_drawing',
  'check_clashes',
  'check_model',
  'read_project',
  'crop_image',
]);
const EDIT_TOOLS = new Set(KNOWN_TOOLS.filter((t) => !READ_ONLY_TOOLS.has(t)));
export const REQUEST_ID_PATTERN = /^[0-9a-f]{32}$/;
export const RECEIPT_ID_DESCRIPTION =
  'receipt_id: the request id named in a timeout error; the answer\'s receipt says whether that edit was committed (with created_ids), rolled_back, still started, waiting_for_user (a Yes/No box is open in SketchUp), or not_found (it never reached SketchUp and built nothing).';
export const REQUEST_ID_DESCRIPTION =
  'Optional. Only to send again a request that timed out: pass the request id named in the error. SketchUp then returns the old receipt instead of building it a second time.';
export function editTimeoutMessage(requestId, seconds) {
  return (
    `SketchUp did not answer within ${seconds} s. Request id: ${requestId}. Usually this is not a failure: a Yes/No box is open in SketchUp and still works, so ask the user to answer it. Do not send this command again. ` +
    `Call model_info with receipt_id "${requestId}": committed means it was built (continue from created_ids), ` +
    'rolled_back means nothing was built, started means it is still running (wait and look again), waiting_for_user means a Yes/No box is open in SketchUp (ask the user to answer it; it does not expire), ' +
    `not_found means it never reached SketchUp. To resend anyway, pass request_id "${requestId}" so it cannot be built twice.`
  );
}
const FORBIDDEN_REMOTE_KEYS = new Set([
  'model_token',
  'session',
  'session_id',
  'session_dir',
  'local_session',
]);
const LOCAL_TOKEN_PATTERN = /\b[a-f0-9]{32}:[0-9]+\b/;
const TOKEN_ENTROPY = 'AI-Sketch-Bridge.RemoteToken.v1';

export function requireCond(cond, msg) {
  if (!cond) throw new Error(msg);
}

export function isPlainPath(p) {
  try {
    return !fs.lstatSync(p).isSymbolicLink();
  } catch {
    return false;
  }
}

export function getHomeDir() {
  return process.env.AI_SKETCH_HOME || os.homedir();
}

export function getRemoteConfigPaths() {
  if (process.env.AI_SKETCH_REMOTE_CONFIG) {
    const file = process.env.AI_SKETCH_REMOTE_CONFIG;
    return { dir: path.dirname(file), file };
  }
  if (process.platform === 'win32') {
    const localAppData = process.env.LOCALAPPDATA || path.join(getHomeDir(), 'AppData', 'Local');
    const dir = path.join(localAppData, 'AI-Sketch-Bridge');
    return { dir, file: path.join(dir, 'remote.json') };
  }
  const dir = path.join(getHomeDir(), '.ai_sketch_bridge');
  return { dir, file: path.join(dir, 'remote.json') };
}

export function validateRemoteUrl(rawUrl) {
  requireCond(typeof rawUrl === 'string' && rawUrl.trim().length > 0, 'Remote URL must not be empty.');
  let url;
  try {
    url = new URL(rawUrl.trim());
  } catch {
    throw new Error('Remote URL must be a valid https:// URL without embedded credentials.');
  }
  requireCond(
    url.protocol === 'https:' && Boolean(url.hostname) && !url.username && !url.password,
    'Remote URL must be a valid https:// URL without embedded credentials.'
  );
  return url;
}

export function isDefaultRemoteHost(url) {
  const def = new URL(DEFAULT_REMOTE_URL);
  return url.hostname.toLowerCase() === def.hostname.toLowerCase();
}

export function maskTokenHint(token) {
  if (typeof token !== 'string' || !token.trim()) return '(not set)';
  const t = token.trim();
  if (t.length >= 16) return `${t.slice(0, 9)}****${t.slice(-4)}`;
  if (t.length >= 8) return `${t.slice(0, 2)}****${t.slice(-2)}`;
  return '****';
}

// Windows DPAPI protect/unprotect via built-in PowerShell (passing secret via stdin, NEVER CLI args).
export function protectTokenDpapi(token) {
  const psScript = [
    'Add-Type -AssemblyName System.Security;',
    '$t = [Console]::In.ReadToEnd().Trim();',
    '$e = [Text.Encoding]::UTF8.GetBytes("' + TOKEN_ENTROPY + '");',
    '$b = [Text.Encoding]::UTF8.GetBytes($t);',
    '$c = [Security.Cryptography.ProtectedData]::Protect($b, $e, [Security.Cryptography.DataProtectionScope]::CurrentUser);',
    '[Console]::Out.Write([Convert]::ToBase64String($c))',
  ].join(' ');
  const res = spawnSync(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', psScript],
    { input: token, encoding: 'utf8', windowsHide: true, timeout: 10000 }
  );
  if (res.status !== 0 || !res.stdout) {
    throw new Error('Failed to encrypt token with Windows DPAPI.');
  }
  return res.stdout.trim();
}

export function unprotectTokenDpapi(b64) {
  const psScript = [
    'Add-Type -AssemblyName System.Security;',
    '$s = [Console]::In.ReadToEnd().Trim();',
    '$e = [Text.Encoding]::UTF8.GetBytes("' + TOKEN_ENTROPY + '");',
    '$c = [Convert]::FromBase64String($s);',
    '$p = [Security.Cryptography.ProtectedData]::Unprotect($c, $e, [Security.Cryptography.DataProtectionScope]::CurrentUser);',
    '[Console]::Out.Write([Text.Encoding]::UTF8.GetString($p))',
  ].join(' ');
  const res = spawnSync(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', psScript],
    { input: b64, encoding: 'utf8', windowsHide: true, timeout: 10000 }
  );
  if (res.status !== 0) return null;
  return (res.stdout || '').trim() || null;
}

export function readRemoteConfigFile() {
  try {
    const { dir, file } = getRemoteConfigPaths();
    if (!fs.existsSync(dir) || !isPlainPath(dir)) return null;
    if (!fs.existsSync(file) || !isPlainPath(file)) return null;
    if (fs.statSync(file).size > 16384) return null;
    const parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function saveRemoteConfigFile({ endpoint, tokenDpapi, tokenPlain, approvedCustomHost }) {
  const { dir, file } = getRemoteConfigPaths();
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  requireCond(isPlainPath(dir), 'Remote config directory is a link.');
  if (fs.existsSync(file)) requireCond(isPlainPath(file), 'remote.json is a link.');
  const payload = { endpoint };
  if (approvedCustomHost) payload.approved_custom_host = true;
  if (tokenDpapi) payload.token_dpapi = tokenDpapi;
  else if (tokenPlain) payload.token = tokenPlain;
  const tmp = path.join(dir, `remote-${crypto.randomBytes(8).toString('hex')}.tmp`);
  try {
    fs.writeFileSync(tmp, JSON.stringify(payload, null, 2) + '\n', { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(tmp, file);
  } finally {
    try {
      if (fs.existsSync(tmp) && isPlainPath(tmp)) fs.unlinkSync(tmp);
    } catch {}
  }
}

export function resolveRemoteConfig() {
  if (process.env.AI_SKETCH_OFFLINE_ONLY === '1') return null;
  const envToken = (process.env.AI_SKETCH_REMOTE_TOKEN || '').trim();
  const envUrl = (process.env.AI_SKETCH_REMOTE_URL || '').trim();
  const stored = readRemoteConfigFile();

  let token = null;
  let fromEnv = false;
  let source = 'none';
  if (envToken) {
    token = envToken;
    fromEnv = true;
    source = 'env';
  } else if (stored) {
    if (typeof stored.token_dpapi === 'string' && stored.token_dpapi.trim() && process.platform === 'win32') {
      token = unprotectTokenDpapi(stored.token_dpapi.trim());
      if (token) source = 'DPAPI';
    } else if (typeof stored.token === 'string' && stored.token.trim()) {
      token = stored.token.trim();
      source = 'file';
    }
  }
  if (!token) return null;

  const urlFromEnv = Boolean(envUrl);
  const rawEndpoint = urlFromEnv
    ? envUrl
    : typeof stored?.endpoint === 'string' && stored.endpoint.trim()
      ? stored.endpoint.trim()
      : DEFAULT_REMOTE_URL;

  let uri;
  try {
    uri = validateRemoteUrl(rawEndpoint);
  } catch {
    return null;
  }

  if (!isDefaultRemoteHost(uri)) {
    if (urlFromEnv) {
      const envApproved = process.env.AI_SKETCH_ALLOW_CUSTOM_HOST === '1';
      if (!envApproved || !fromEnv) return null;
    } else {
      if (stored?.approved_custom_host !== true) return null;
    }
  }

  return { endpoint: uri.toString(), token, fromEnv, source };
}

export function rejectLocalSecrets(node) {
  if (Array.isArray(node)) {
    for (const item of node) rejectLocalSecrets(item);
    return;
  }
  if (node && typeof node === 'object') {
    for (const [k, v] of Object.entries(node)) {
      requireCond(
        !FORBIDDEN_REMOTE_KEYS.has(k.toLowerCase()),
        'Remote tools must not receive model_token or local session info.'
      );
      rejectLocalSecrets(v);
    }
    return;
  }
  if (typeof node === 'string') {
    requireCond(
      !LOCAL_TOKEN_PATTERN.test(node) && !node.toLowerCase().includes('.ai_sketch_bridge'),
      'Remote tools must not receive model_token or local session info.'
    );
  }
}

export function buildCatalog() {
  const xyz = {
    type: 'array',
    items: { type: 'number', minimum: -1000000, maximum: 1000000 },
    minItems: 3,
    maxItems: 3,
  };
  const dims = {
    type: 'array',
    items: { type: 'number', minimum: 1, maximum: 1000000 },
    minItems: 3,
    maxItems: 3,
  };
  const scaleSchema = {
    type: 'array',
    items: { type: 'number', minimum: 0.01, maximum: 100 },
    minItems: 3,
    maxItems: 3,
  };
  const rotSchema = { type: 'number', minimum: -360, maximum: 360 };
  const rot3Schema = { type: 'array', minItems: 3, maxItems: 3, items: rotSchema };
  const mirrorSchema = { type: 'string', enum: ['X', 'Y', 'Z'] };
  const rgbSchema = {
    type: 'array',
    minItems: 3,
    maxItems: 3,
    items: { type: 'integer', minimum: 0, maximum: 255 },
  };
  const matSchema = {
    type: 'object',
    additionalProperties: false,
    properties: {
      name: { type: 'string', minLength: 1, maxLength: 64 },
      rgb: rgbSchema,
      texture: { type: 'string', minLength: 1, maxLength: 128 },
      size_mm: {
        type: 'array',
        minItems: 2,
        maxItems: 2,
        items: { type: 'number', minimum: 1, maximum: 1000000 },
      },
      alpha: { type: 'number', minimum: 0.0, maximum: 1.0 },
      pattern: {
        type: 'object',
        additionalProperties: false,
        description: "A picture of real pieces drawn for this size, starting at the lower left corner of the part: tile, brick, stone, wood boards or roof tiles. size_mm is the piece, along its row and across it (usual: tile 600x600, brick 220x60, stone 600x300, wood 1200x120, roof 300x340); for a roof the style gives the covering: flat or wave concrete tiles, glazed, interlocking clay tiles (22 to the square metre), barrel (half-round covers and pans), fish_scale, pointed, slate, shingle (bitumen), sheet (ribbed metal), seam (standing seam), each with its usual visible size; mix_rgb adds up to 5 more colours spread over the pieces; bond grid, half or third shifts the rows; turn runs them the other way. rgb of the material is the colour of the pieces, joint_rgb that of the joints. Ask the user for the size of the pieces or say which usual one you took. For a photo of a real product use texture with size_mm.",
        required: ['kind'],
        properties: {
          kind: { type: 'string', enum: ['tile', 'brick', 'stone', 'wood', 'roof'] },
          style: { type: 'string', enum: ['flat', 'wave', 'glazed', 'interlocking', 'barrel', 'fish_scale', 'pointed', 'slate', 'shingle', 'sheet', 'seam'] },
          mix_rgb: { type: 'array', minItems: 1, maxItems: 5, items: rgbSchema },
          size_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number', minimum: 10, maximum: 5000 } },
          joint_mm: { type: 'number', minimum: 0, maximum: 50 },
          joint_rgb: rgbSchema,
          bond: { type: 'string', enum: ['grid', 'half', 'third'] },
          turn: { type: 'boolean' },
        },
      },
    },
  };
  const finishKind = { type: 'string', enum: ['tile', 'stone', 'wood', 'gypsum', 'paint', 'board', 'metal'] };
  const finishSchema = (more, need = []) => ({
    type: 'object',
    additionalProperties: false,
    required: ['thick_mm', 'kind', ...need],
    properties: { thick_mm: { type: 'number', minimum: 1, maximum: 300 }, kind: finishKind, material: matSchema, ...more },
  });
  const tagSchema = { type: 'string', minLength: 1, maxLength: 64 };
  const parentPathSchema = { type: 'array', minItems: 1, maxItems: 6, items: tagSchema };
  const idList12 = { type: 'array', minItems: 1, maxItems: 12, items: tagSchema };
  const idList128 = { type: 'array', minItems: 1, maxItems: 128, items: tagSchema };
  const pts2dSchema = {
    type: 'array',
    minItems: 2,
    maxItems: 96,
    description: 'Points [x, y] or [x, y, bulge] in mm.',
    items: {
      type: 'array',
      minItems: 2,
      maxItems: 3,
      items: { type: 'number', minimum: -1000000, maximum: 1000000 },
    },
  };
  const box = {
    type: 'object',
    additionalProperties: false,
    required: ['name', 'origin_mm', 'size_mm'],
    properties: {
      name: tagSchema,
      origin_mm: xyz,
      size_mm: dims,
      rotation_z_deg: rotSchema,
      rotate_deg: rot3Schema,
      rgb: rgbSchema,
      material: matSchema,
      tag: tagSchema,
    },
  };
  const meshSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['name', 'vertices_mm', 'faces'],
    properties: {
      name: tagSchema,
      vertices_mm: { type: 'array', minItems: 3, maxItems: 512, items: xyz },
      faces: {
        type: 'array',
        minItems: 1,
        maxItems: 512,
        items: {
          type: 'array',
          minItems: 3,
          maxItems: 64,
          items: { type: 'integer', minimum: 0, maximum: 511 },
        },
      },
      smooth_angle_deg: { type: 'number', minimum: 0, maximum: 180 },
      smooth_edges: { type: 'array', maxItems: 1024, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'integer', minimum: 0 } } },
      require_solid: { type: 'boolean' },
      rgb: rgbSchema,
      material: matSchema,
      tag: tagSchema,
    },
  };
  const curveSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['name', 'points_3d_mm'],
    properties: {
      name: tagSchema,
      points_3d_mm: { type: 'array', minItems: 2, maxItems: 256, items: xyz },
      closed: { type: 'boolean' },
      weld: { type: 'boolean' },
      tag: tagSchema,
    },
  };
  const curveTolSchema = { type: 'number', minimum: 0.05, maximum: 20, description: 'Largest gap between facet and true arc. Default 0.5.' };
  const sweepSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['name', 'profile_2d_mm'],
    properties: {
      name: tagSchema,
      path_3d_mm: { type: 'array', minItems: 2, maxItems: 128, items: xyz },
      path_2d_mm: { ...pts2dSchema, maxItems: 128 },
      plane: { type: 'string', enum: ['XY', 'XZ', 'YZ'] },
      origin_mm: xyz,
      rotation_z_deg: rotSchema,
      curve_tolerance_mm: curveTolSchema,
      closed: { type: 'boolean' },
      profile_2d_mm: pts2dSchema,
      rgb: rgbSchema,
      material: matSchema,
      tag: tagSchema,
    },
  };
  const boolOpSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['operation'],
    properties: {
      operation: { type: 'string', enum: ['subtract', 'trim', 'union', 'intersect'] },
      target_id: tagSchema,
      target_name: tagSchema,
      tool_id: tagSchema,
      tool_name: tagSchema,
      result_name: tagSchema,
    },
  };
  const assignSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['material'],
    properties: {
      target_id: tagSchema,
      target_name: tagSchema,
      material: matSchema,
      tag: tagSchema,
    },
  };
  const transformOpSchema = {
    type: 'object',
    additionalProperties: false,
    properties: {
      target_id: tagSchema,
      target_name: tagSchema,
      translate_mm: xyz,
      rotate_z_deg: rotSchema,
      rotate_deg: rot3Schema,
      mirror: mirrorSchema,
      scale: scaleSchema,
      pivot_mm: xyz,
    },
  };
  const linearArraySchema = {
    type: 'object',
    additionalProperties: false,
    required: ['count', 'step_mm'],
    properties: {
      count: { type: 'integer', minimum: 2, maximum: 64 },
      step_mm: xyz,
      step_rotate_z_deg: rotSchema,
    },
  };
  const cloneSchema = {
    type: 'object',
    additionalProperties: false,
    properties: {
      source_id: tagSchema,
      source_name: tagSchema,
      name: tagSchema,
      translate_mm: xyz,
      place_min_mm: xyz,
      rotate_z_deg: rotSchema,
      rotate_deg: rot3Schema,
      mirror: mirrorSchema,
      scale: scaleSchema,
      linear_array: linearArraySchema,
      rgb: rgbSchema,
      material: matSchema,
      tag: tagSchema,
    },
  };
  const placementSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['file', 'origin_mm'],
    properties: {
      file: { type: 'string', minLength: 1, maxLength: 128 },
      name: tagSchema,
      origin_mm: xyz,
      rotate_z_deg: rotSchema,
      rotate_deg: rot3Schema,
      mirror: mirrorSchema,
      scale: scaleSchema,
      tag: tagSchema,
    },
  };

  const ro = { readOnlyHint: true, destructiveHint: false, openWorldHint: false, idempotentHint: true };
  const wr = { readOnlyHint: false, destructiveHint: false, openWorldHint: false, idempotentHint: false };
  const de = { readOnlyHint: false, destructiveHint: true, openWorldHint: false, idempotentHint: false };

  const catalog = [
    {
      name: 'model_info',
      description: 'Read active SketchUp model title, version, entity count, installed_extensions (loaded plugins), tags_summary (existing tags/folders and detected naming scheme: none, ifc_bim, discipline_codes or custom), materials_dir, captures_dir, components_dir and model_token. ' + RECEIPT_ID_DESCRIPTION,
      inputSchema: { type: 'object', properties: { receipt_id: { type: 'string', pattern: '^[0-9a-f]{32}$' } }, additionalProperties: false },
      annotations: ro,
    },
    {
      name: 'list_materials',
      description: 'List materials in the active SketchUp model and texture image files in ~/.ai_sketch_bridge/materials/.',
      inputSchema: { type: 'object', properties: {}, additionalProperties: false },
      annotations: ro,
    },
    {
      name: 'list_entities',
      description: 'List top-level Groups and ComponentInstances (or only_selected) with persistent_id, name, definition, material, tag, world bounds_mm, and grouped summary.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          limit: { type: 'integer', minimum: 1, maximum: 200 },
          name_contains: { type: 'string', maxLength: 64 },
          only_selected: { type: 'boolean' },
        },
      },
      annotations: ro,
    },
    {
      name: 'inspect_entities',
      description: 'Deep-inspect selected Groups/ComponentInstances (or up to 12 target_ids): world bounds_mm, origin_mm, rotation_z_deg, nested materials with texture sizes, direct children (with tags), horizontal Z levels, and major vertical faces (with automatic large-group face/time budget guard).',
      inputSchema: { type: 'object', additionalProperties: false, properties: { target_ids: idList12 } },
      annotations: ro,
    },
    {
      name: 'check_clashes',
      description: 'Find solids that run into each other (a stair tread through a wall, a window on a solid wall, overlapping walls). Read-only. Measures each overlap with SketchUp Pro solid intersection on temporary copies and returns volume_mm3, overlap box and both parts with id, path and tag. Touching faces thinner than tolerance_mm are ignored. target_ids limits the check to the parts inside those placed instances (other copies of the same component elsewhere are not targets) against the whole model. The temporary copies live in an operation that is always undone: the file is not marked modified and nothing enters Undo, but other extensions watching the model may see a scratch group added and removed.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          target_ids: { type: 'array', minItems: 1, maxItems: 64, items: tagSchema },
          tolerance_mm: { type: 'number', minimum: 0.1, maximum: 100 },
          limit: { type: 'integer', minimum: 1, maximum: 200 },
        },
      },
      annotations: ro,
    },
    {
      name: 'check_model',
      description: "Check the model before making sections or handing it over. Read-only. Lists parts that are not solid, closed parts whose faces point inwards, parts with no tag on them or any group above, faces loose beside nested groups, and edges that only split a flat face, each with id, path and tag. It also checks doors and windows (A-DOOR/A-WINDOW tags, Frame/Mullion/Transom/Glass names): bars or glass outside the depth of their frame, bars running past their frame and bars with no frame; then rebuild that opening with plan_arch_opening or plan_opening. It lists mouldings grouped inside a wall, door or window (keep each one a group of its own) and top-level groups with no name. It also checks joints on the real faces (5 mm tolerance, each row with the measured distance_mm): railing balusters whose top misses the handrail or whose foot misses the tread or slab, neighbouring parts 5-50 mm apart, parts hanging with nothing under or beside them within 300 mm, soil or water not touching its container on every side, and railings with no floor under them. plan_check compares every wall, column and opening built with create_walls with the plan it was built from: what moved, changed size, is missing or was added. standard tells how the model is organised, apart from faults: parts with no m_* material tag, no name, outside a storey group, and colours on walls, beams, columns or slabs that belong on a finish.",
      inputSchema: { type: 'object', additionalProperties: false, properties: { limit: { type: 'integer', minimum: 1, maximum: 200 } } },
      annotations: ro,
    },
    {
      name: 'capture_view',
      description: "Save the SketchUp view as an image in ~/.ai_sketch_bridge/captures/. Without views: the current view (zoom_to_ids frames parts first). With views: up to 8 pictures in one call, each with a preset (front, back, left, right, top, front_left, front_right, back_left, back_right; front looks from -Y) or eye_mm and target_mm, and optional hide_tags (for example hide walls to see a stair) and zoom_to_ids. The user's camera and tags are put back. After building, capture front_left, back_right and the straight views and look at them before saying it is done.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          filename: { type: 'string', minLength: 1, maxLength: 128 },
          width: { type: 'integer', minimum: 320, maximum: 1920 },
          height: { type: 'integer', minimum: 240, maximum: 1080 },
          zoom_to_ids: { type: 'array', minItems: 1, maxItems: 64, items: tagSchema },
          views: {
            type: 'array',
            minItems: 1,
            maxItems: 8,
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                name: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,32}$' },
                preset: { type: 'string', enum: ['front', 'back', 'left', 'right', 'top', 'front_left', 'front_right', 'back_left', 'back_right'] },
                eye_mm: xyz,
                target_mm: xyz,
                perspective: { type: 'boolean' },
                fov_deg: { type: 'number', minimum: 10, maximum: 100 },
                hide_tags: { type: 'array', maxItems: 64, items: tagSchema },
                zoom_to_ids: { type: 'array', minItems: 1, maxItems: 64, items: tagSchema },
              },
            },
          },
        },
      },
      annotations: ro,
    },
    {
      name: 'list_extensions',
      description: 'List installed SketchUp extensions (name, version, creator, loaded status) via official Sketchup.extensions API.',
      inputSchema: { type: 'object', properties: {}, additionalProperties: false },
      annotations: ro,
    },
    {
      name: 'select_entities',
      description: 'Select Groups/ComponentInstances in SketchUp by target_ids or target_names (optionally clearing current selection first) so users or installed extensions can act on them.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          clear: { type: 'boolean' },
          target_ids: idList128,
          target_names: idList128,
        },
      },
      annotations: ro,
    },
    {
      name: 'read_drawing',
      description: READ_DRAWING_DESCRIPTION,
      inputSchema: READ_DRAWING_SCHEMA,
      annotations: ro,
    },
    {
      name: 'create_boxes',
      description: 'Create 1–64 named box groups in world mm with optional 3D rotation (rotate_deg/rotation_z_deg), nested parent_path, materials/textures and tags. Only for plain rectangular blocks: for folded, angled, L/U-shaped, chamfered or curved parts use create_extrusions or extrude_svg.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'boxes'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          boxes: { type: 'array', minItems: 1, maxItems: 64, items: box },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_extrusions',
      description: 'Extrude 1–12 closed 2D profiles as solid groups with real holes (holes_mm) and true arcs: a point [x, y, bulge] bends the segment that starts there, bulge = 2*rise/chord, positive = left turn. Curved facets are smoothed automatically. Optional 3D rotation (rotate_deg/rotation_z_deg), nested parent_path, materials/textures and tags.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'profiles'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          profiles: {
            type: 'array',
            minItems: 1,
            maxItems: 12,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['name', 'origin_mm', 'plane', 'points_mm', 'depth_mm'],
              properties: {
                name: tagSchema,
                origin_mm: xyz,
                plane: { type: 'string', enum: ['XY', 'XZ', 'YZ'] },
                depth_mm: { type: 'number', minimum: 1, maximum: 1000000 },
                points_mm: pts2dSchema,
                holes_mm: { type: 'array', maxItems: 24, items: pts2dSchema },
                curve_tolerance_mm: curveTolSchema,
                rotation_z_deg: rotSchema,
                rotate_deg: rot3Schema,
                rgb: rgbSchema,
                material: matSchema,
                tag: tagSchema,
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_walls',
      description: 'Build all walls, columns, beams and slabs of a house in one call, openings cut in, storeys stacked, straight from the parts that read_drawing mode recognize returns or that plan_project keeps (up to 400 parts, one question to the user, one Undo). Pass the parts as they are: walls and columns with x_from, x_to, y_from, y_to in mm; doors, windows and openings with in = the id of their wall. storeys gives for each storey base_mm (where its walls start, the finished floor) and top_mm (underside of the slab or beam above). An opening takes its own base_mm and height_mm, counted from the floor of its storey, else defaults; arch_rise_mm gives it an arched head (half its width = half round, height_mm is to the crown) and round: true makes a circle. A wall may have its own base_mm, height_mm, or top_points_mm [[distance from its left or front end, height], ...] for a stepped or sloped top. Beams and slabs go in the same list and hang from the floor they carry: a slab of storey 2 has its top at base_mm of storey 2 (top_mm shifts it, e.g. -50 under a screed), height_mm is its thickness, points_mm and holes_mm give an outline that is not a rectangle and stair holes; a beam has its box in plan and height_mm = its depth from the top of the slab, as written 200x400 on drawings. A roof slab needs a storey of its own. With a beam or slab in the list the parts are made to meet (fit): columns run through, beams stop at columns and deeper beams, every slab is divided into the fields between the beams and lies level with them, walls are cut at columns and end under the beam or slab above, unless they have height_mm or top_points_mm. slab_joint over_beams keeps a slab whole on top of its beams. The foundation has types of its own: footing and ground_beam (top_mm and height_mm), plinth (bricks on a ground beam: base_mm and height_mm); put them in a storey of their own, such as name MONG with the base_mm of the ground floor, levels counted from there, negative below. blinding lays lean concrete under all of them: thick_mm, edge_mm past the edges, plot_mm [x_from, y_from, x_to, y_to] where it must stop. lintels lays a concrete lintel over every straight opening, as a part of its own set into the wall: height_mm, bearing_mm on each side; edit_openings moves it with the opening. Sizes of the foundation and of lintels come from the structural drawing or the user, never from you. fit: true does the same for walls and columns alone. Give all parts of a house in one call, or parts drawn before are not taken into account. Heights are not in a floor plan: get them from the user or a section before calling. Everything is checked first; if a part does not fit, nothing is drawn and every problem is listed. Returns the measured box of each part (built) for plan_project, and keeps the plan in the model so check_model and read_project can compare the walls with it later. Other types are listed in not_built. Storeys, kinds and materials are grouped and tagged by themselves (LVL-xx, A-WALL, A-PLINTH or S-*, m_brick or m_concrete); leave the frame without colours, they come with create_finishes.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'parts', 'storeys'],
        properties: {
          model_token: { type: 'string' },
          parent_path: parentPathSchema,
          parts: {
            type: 'array',
            minItems: 1,
            maxItems: 400,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['id', 'type'],
              properties: {
                id: tagSchema,
                type: { type: 'string', minLength: 1, maxLength: 32 },
                storey: { type: 'integer', minimum: 1, maximum: 60 },
                x_from: { type: 'number' },
                x_to: { type: 'number' },
                y_from: { type: 'number' },
                y_to: { type: 'number' },
                in: tagSchema,
                base_mm: { type: 'number' },
                height_mm: { type: 'number' },
                top_points_mm: { type: 'array', minItems: 2, maxItems: 40, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
                arch_rise_mm: { type: 'number', minimum: 0 },
                round: { type: 'boolean' },
                top_mm: { type: 'number' },
                points_mm: { type: 'array', minItems: 3, maxItems: 200, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
                holes_mm: { type: 'array', maxItems: 20, items: { type: 'array', minItems: 3, maxItems: 200, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } } },
                from: { type: 'string', maxLength: 64 },
                note: { type: 'string', maxLength: 400 },
              },
            },
          },
          storeys: {
            type: 'array',
            minItems: 1,
            maxItems: 60,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['storey', 'base_mm', 'top_mm'],
              properties: {
                storey: { type: 'integer', minimum: 1, maximum: 60 },
                name: tagSchema,
                base_mm: { type: 'number' },
                top_mm: { type: 'number' },
              },
            },
          },
          defaults: {
            type: 'object',
            additionalProperties: false,
            properties: { door_height_mm: { type: 'number' }, window_base_mm: { type: 'number' }, window_height_mm: { type: 'number' } },
          },
          origin_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } },
          wall_tag: tagSchema,
          column_tag: tagSchema,
          beam_tag: tagSchema,
          slab_tag: tagSchema,
          wall_material: matSchema,
          column_material: matSchema,
          beam_material: matSchema,
          slab_material: matSchema,
          fit: { type: 'boolean' },
          slab_joint: { type: 'string', enum: ['between_beams', 'over_beams'] },
          blinding: {
            type: 'object',
            additionalProperties: false,
            required: ['thick_mm', 'edge_mm'],
            properties: { thick_mm: { type: 'number', minimum: 20, maximum: 500 }, edge_mm: { type: 'number', minimum: 0, maximum: 1000 }, plot_mm: { type: 'array', minItems: 4, maxItems: 4, items: { type: 'number' } } },
          },
          lintels: {
            type: 'object',
            additionalProperties: false,
            required: ['height_mm', 'bearing_mm'],
            properties: { height_mm: { type: 'number', minimum: 50, maximum: 1000 }, bearing_mm: { type: 'number', minimum: 0, maximum: 1000 } },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_finishes',
      description: "Draw floor finishes, wall tiles, ceilings and cladding in one call (one question to the user, one Undo) on walls, columns, beams and slabs built with create_walls or the 2D plan. Sizes and points are the same mm as the parts of that plan. rooms: give at_mm, a point inside the room, and the plugin finds the outline between the walls by itself; for an open room give points_mm, its outline. Per room: floor (thick_mm, kind), which lies on the slab, leaves stair holes open and runs through the doors unless threshold is false; walls (thick_mm, kind, height_mm above the floor, else up to the beam, slab or ceiling), one panel per stretch of wall with doors and windows cut out; ceiling (thick_mm, kind, height_mm above the floor). faces: cladding on one side of one wall or column, such as stone outside: wall, side (front has the smaller y, back the larger, left the smaller x, right the larger), from_mm and to_mm along it, base_mm above the start of the storey, height_mm; from_mm may be negative and to_mm longer than the wall, to go round a corner. whole true makes one sheet over everything of that storey that lies in one plane with the wall and is joined to it: walls, columns, beams and slab edges, with the openings cut out; give all sides of the house in one call and the corners are closed. Make such a sheet 15 mm thick, paint too: through a thinner one the edges behind it show as dots from afar. base_mm below 0 takes it down over the edge of the floor slab. kind gives the tag a section is hatched by: tile, stone, wood, gypsum, paint, board, metal. material is what the picture shows; give a texture its real tile size in size_mm, and it starts in the corner of each room. Colours belong here, not on the walls and slabs behind. Do this after the walls and before the doors, which stand on the finished floor. Do not guess thicknesses, heights or which rooms are tiled: read them from the drawing or ask. No wall plaster unless the user wants it. Everything is checked first; if something does not fit, nothing is drawn and every problem is listed. Returns the measured square metres per room.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          house: tagSchema,
          rooms: {
            type: 'array',
            minItems: 1,
            maxItems: 60,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['id'],
              properties: {
                id: tagSchema,
                storey: tagSchema,
                at_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } },
                points_mm: { type: 'array', minItems: 4, maxItems: 200, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
                floor: finishSchema({ threshold: { type: 'boolean' } }),
                walls: finishSchema({ height_mm: { type: 'number' } }),
                ceiling: finishSchema({ height_mm: { type: 'number' } }, ['height_mm']),
              },
            },
          },
          faces: {
            type: 'array',
            minItems: 1,
            maxItems: 100,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['id', 'wall', 'side', 'thick_mm', 'kind'],
              properties: {
                id: tagSchema,
                storey: tagSchema,
                wall: tagSchema,
                side: { type: 'string', enum: ['front', 'back', 'left', 'right'] },
                from_mm: { type: 'number' },
                to_mm: { type: 'number' },
                base_mm: { type: 'number' },
                height_mm: { type: 'number' },
                whole: { type: 'boolean' },
                thick_mm: { type: 'number', minimum: 1, maximum: 300 },
                kind: finishKind,
                material: matSchema,
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'hide_seams',
      description: "Hide the lines between walls, columns, beams, slabs and finishes that lie in one plane and have the same colour, so a perspective shows one surface instead of the frame behind it. The parts stay separate solids for sections and quantities: only their shared edges go on the tag A-SEAM, which is turned off. A line that is a seam for part of its length is cut there first; lines at a corner, a step or a change of colour stay. Call it after the walls, structure and finishes are done, and again after they were changed. show true turns the lines back on. One Undo.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: { model_token: { type: 'string' }, show: { type: 'boolean' } },
      },
      annotations: wr,
    },
    {
      name: 'edit_openings',
      description: 'Move, resize, add or remove doors and windows in a wall that is already built, without rebuilding the wall: it keeps its id, name, tag and material. Call inspect_entities on the wall first: its wall.openings lists each opening with an id and sizes in mm, from_mm/to_mm measured along the wall from start_mm, sill_mm/head_mm measured up from the bottom of the wall (sill 0 = door); arch_rise_mm is there for an arched head and round: true for a circle. In changes, give the id with only the sizes that change, or the id with remove: true, or no id to add an opening (from_mm, to_mm, head_mm, and sill_mm for a window). arch_rise_mm makes the head one arc: its height from where the arc starts to its crown at head_mm, at most half the width (= half round); 0 makes it straight again. round: true makes the opening a circle as wide as from_mm to to_mm. A half round stays half round at another width. Works on any straight upright wall part. Door and window parts standing in the opening are not moved.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'wall_id', 'changes'],
        properties: {
          model_token: { type: 'string' },
          wall_id: tagSchema,
          changes: {
            type: 'array',
            minItems: 1,
            maxItems: 24,
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                id: { type: 'string', pattern: '^o[0-9]{1,3}$' },
                remove: { type: 'boolean' },
                from_mm: { type: 'number' },
                to_mm: { type: 'number' },
                sill_mm: { type: 'number' },
                head_mm: { type: 'number' },
                arch_rise_mm: { type: 'number', minimum: 0 },
                round: { type: 'boolean' },
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'fit_to_part',
      description: 'Cut or lengthen the end of parts so that they lie exactly on the surface of the part they meet, curved, sloped, creased or stepped: a transom or mullion under an arch, a rail between posts, a beam on a round column, truss and space-frame members on a chord, tube or node, a wall under a stair flight or sloped roof. Use it for every bar_end_open and wall_top_open row of check_model, instead of leaving a square end or guessing an angle. part_id is the part itself (not the group around it); to_ids are the parts it meets, a group counts with everything in it. A bar is fitted along its length: each end that is near the other part, or only the end that direction [x, y, z] points out of. Any other part, such as a wall, is fitted upwards unless direction says otherwise, and keeps its height where nothing is above it. gap_mm leaves a joint open on purpose. Id, name, tag and materials stay; the part it meets is not changed. Up to 64 fits, one question to the user, one Undo.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'fits'],
        properties: {
          model_token: { type: 'string' },
          fits: {
            type: 'array',
            minItems: 1,
            maxItems: 64,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['part_id', 'to_ids'],
              properties: {
                part_id: tagSchema,
                to_ids: { type: 'array', minItems: 1, maxItems: 16, items: tagSchema },
                direction: { type: 'array', minItems: 3, maxItems: 3, items: { type: 'number' } },
                gap_mm: { type: 'number', minimum: 0, maximum: 100 },
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'place_doors',
      description: 'Put doors and windows of the type library into the openings of walls, and change them in place later: another type, size, hinge side or options is a rebuild, never a stretch. plan_doors without openings lists the types with their size limits (needs the planning server, like every type). Choose the openings with wall_ids (every opening of these walls), openings (single ones: wall_id and opening_id as inspect_entities lists them; or, to cut a new opening into solid wall, wall_id with from_mm = its left jamb measured from the start of the wall, width_mm, height_mm and sill_mm), door_ids (units placed before), selection: true (what the user selected in SketchUp) or all: true. Give door_type and window_type for all of them, or type for one kind or one opening. The size comes from the opening itself, so openings of different sizes go in one call; width_mm, height_mm and sill_mm change the opening and its unit together (width about its middle); equal ones share a component and a code (D1, W1). options takes the fields of plan_door_window: profile, materials, casing, leaves, handle, leaf_design... flip: true swaps outside and inside. A unit already in the opening is replaced where it stands; anything else in it is reported and left alone. Arched and round openings are read from the wall and get frame, leaves and glass on the same arc (types with opening arched or round need such an opening). opening_shape first gives the opening another shape in its own width and height: arched (keeps an arch that is there, else half_round), half_round, low_arch, rectangular, or round (a circle about its middle). After moving or resizing an opening call it again with door_ids and no type. tag_map puts parts on the tags of the company template, such as {"A-DOOR": "Doors"}; the file remembers it. dry_run: true lists the openings, their sizes and what stands in them without building. One question to the user, one Undo.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          wall_ids: { type: 'array', minItems: 1, maxItems: 200, items: tagSchema },
          door_ids: { type: 'array', minItems: 1, maxItems: 200, items: tagSchema },
          openings: {
            type: 'array',
            minItems: 1,
            maxItems: 200,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['wall_id'],
              properties: {
                wall_id: tagSchema,
                opening_id: { type: 'string', pattern: '^o[0-9]{1,3}$' },
                from_mm: { type: 'number' },
                ...doorFields,
              },
            },
          },
          selection: { type: 'boolean' },
          all: { type: 'boolean' },
          door_type: doorType,
          window_type: doorType,
          ...doorFields,
          tag_map: { type: 'object', additionalProperties: { type: 'string' } },
          dry_run: { type: 'boolean' },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_mesh',
      description: 'Create 1–8 true 3D polygon meshes/solids from 3D vertices_mm and face index lists (ideal for sloped hip/L-shaped roofs, gables, chamfers, stairs and angled planes).',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'meshes'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          meshes: { type: 'array', minItems: 1, maxItems: 8, items: meshSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_curves',
      description: 'Create 1–16 named 3D guide curves/polylines (welded by default) in mm for Curviloft, ClothWorks, Follow Me, or Profile Builder workflows.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'curves'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          curves: { type: 'array', minItems: 1, maxItems: 16, items: curveSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_section',
      description: "Create a named section plane: kind \"plan\" cuts horizontally at elevation_mm + cut_height_mm (default 1200) and looks down; kind \"section\" cuts vertically along line_mm (two plan points) and looks to its left or right. By default it also builds cut faces: one group per material with the material named like the m_* tag of each solid (the office template's hatch material), on a tag SF-<name>. hide_tags are hidden and left out of the cut. One Undo takes the section away. scene: true also makes a scene of the same name; ask for it only when the drawing set (LayOut) needs it, and tell the user to delete such a section with Delete, not Undo: SketchUp 2025 may no longer save a file whose scene lost its section to Undo. fill: \"hatch\" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; \"material\" uses the flat material colour; \"white\" or \"black\" fill every cut. The fill is remembered on the section plane. crop_mm makes a detail (an excerpt): two corners of the area to show, [x, y] in a plan, [distance along line_mm, height] in a section; the view frames it and only parts in it get cut faces. rotate_deg turns a plan view (needs crop_mm): the frame turns counter-clockwise about its middle and the view stands upright on it, the model itself stays; use 90 for a tall plan on a wide sheet. scale is the print scale (75 for 1/75): it draws the cut outline as real black bands cut_line_mm wide on paper (default 0.3, thinner on thin layers, 0 for none), hides joints between parts of one material, and sizes the hatch for that scale. extra_scenes makes that scene plus more on the same cut that hide more tags (layout, dimensions, doors, tiling).",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'name', 'kind'],
        properties: {
          model_token: { type: 'string' },
          name: tagSchema,
          kind: { type: 'string', enum: ['plan', 'section'] },
          elevation_mm: { type: 'number' },
          cut_height_mm: { type: 'number', minimum: 1, maximum: 10000 },
          line_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
          look: { type: 'string', enum: ['left', 'right'] },
          hide_tags: { type: 'array', maxItems: 64, items: tagSchema },
          faces: { type: 'boolean' },
          fill: { type: 'string', enum: ['hatch', 'material', 'white', 'black'] },
          crop_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
          scale: { type: 'number', minimum: 1, maximum: 2000 },
          cut_line_mm: { type: 'number', minimum: 0, maximum: 2 },
          rotate_deg: { type: 'number', minimum: -360, maximum: 360 },
          scene: { type: 'boolean' },
          extra_scenes: { type: 'array', maxItems: 12, items: { type: 'object', additionalProperties: false, required: ['name'], properties: { name: tagSchema, hide_tags: { type: 'array', maxItems: 64, items: tagSchema } } } },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_scene_set',
      description: "Make the scenes of a drawing set in one call from a house built with create_walls or the 2D plan: a plan of every storey, the roof from above, four elevations, the sections given, and two views from outside. Every plan and section comes as a pair on one cut: a flat scene for LayOut and one in perspective (its name ends with - PC), both with hatched cut faces. Names: MB plan, MĐ elevation, MC section, PC perspective. storeys limits the plans to these storey groups; elevations (front, back, left, right) and views (front_right, front_left, back_right, back_left) choose others, an empty list leaves them out; roof false leaves the roof out. sections: name and line_mm, two points in the mm of the plan, look left or right of that line; ask the user where to cut, for example through the stairs and a bathroom. hide_tags_2d are tags to hide in the flat scenes (such as 3D furniture that has a 2D symbol), hide_tags_3d in the perspective ones; ANNO- tags are hidden there anyway. A storey whose cut would lie above the house gets no plan. flat_look technical gives the flat scenes a black and white look (Hidden Line with Color by Tag) with their hatches and texts; colour is the default, and the user switches scenes that exist with the 2D Technical Look button. The flat plans leave out the floor finish, whose pattern would lie under the drawing; the perspective shows it. scale is the print scale (default 100). Sizes on paper are returned for each cut. Do it last, after the finishes, doors and hide_seams. Call it again after the model changed: scenes that exist stay as they are and their cuts are drawn again. The model must have been saved once. Undo right after it breaks the file, as SketchUp 2025 cannot save a scene without its section: tell the user to delete a section together with its scenes, and where copy_with_scenes, the copy kept beside the file, is.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          house: tagSchema,
          storeys: { type: 'array', maxItems: 20, items: tagSchema },
          elevations: { type: 'array', maxItems: 4, items: { type: 'string', enum: ['front', 'back', 'left', 'right'] } },
          views: { type: 'array', maxItems: 4, items: { type: 'string', enum: ['front_right', 'front_left', 'back_right', 'back_left'] } },
          roof: { type: 'boolean' },
          hide_tags_2d: { type: 'array', maxItems: 64, items: tagSchema },
          hide_tags_3d: { type: 'array', maxItems: 64, items: tagSchema },
          sections: {
            type: 'array',
            maxItems: 10,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['name', 'line_mm'],
              properties: {
                name: { type: 'string', minLength: 1, maxLength: 40 },
                line_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
                look: { type: 'string', enum: ['left', 'right'] },
              },
            },
          },
          cut_height_mm: { type: 'number', minimum: 1, maximum: 10000 },
          scale: { type: 'number', minimum: 1, maximum: 2000 },
          cut_line_mm: { type: 'number', minimum: 0, maximum: 2 },
          fill: { type: 'string', enum: ['hatch', 'material', 'white', 'black'] },
          flat_look: { type: 'string', enum: ['colour', 'technical'] },
        },
      },
      annotations: wr,
    },
    {
      name: 'create_build_scenes',
      description: 'Make the scenes that take a house apart the way it is built, from the tags of its groups. TC scenes follow the building site, each with everything before it: blinding, footings, ground beams, tank and pits, plinth, the frame storey by storey, walls with lintels, stairs, roof, floors, other finishes, doors, railings, the rest. BP scenes show one sort of part: foundation, columns and beams, slabs, walls, stairs, roof, finishes, doors. All have one camera. steps false or parts false leaves one of the two out. colors (default true) paints the structure in one colour per sort of part, on the groups, so the sorts tell apart; call again with colors, steps and parts false before making perspectives, it takes only these colours off. Every group of a sort needs the tag of its sort (S-FOOTING, S-TANK, S-PIT, A-STAIR, A-RAILING, A-FINISH-ROOF ...) inside its storey group (LVL-xx); a group without a tag but with such a name gets the tag. never_hidden lists the groups no tag switches: tag them and call again. Call it again after parts were added: the scenes it made before are replaced, others stay. Show the user the steps.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: { model_token: { type: 'string' }, steps: { type: 'boolean' }, parts: { type: 'boolean' }, colors: { type: 'boolean' } },
      },
      annotations: wr,
    },
    {
      name: 'update_section',
      description: "Rebuild the cut faces of a section plane (by name or section_id) after the model changed: the old cut faces are removed first, so nothing is duplicated. Works on section planes drawn by hand too. fill: \"hatch\" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; \"material\" uses the flat material colour; \"white\" or \"black\" fill every cut. The fill is remembered on the section plane. scale and cut_line_mm work as in create_section and are remembered. crop_mm crops a plane that is already there, also one drawn by hand, and reframes its scene: [x, y] corners in a plan; in a section [position along the cut, height], the position being model X, or model Y for a cut that runs along Y; [] takes the crop away. rotate_deg turns a plan crop as in create_section. paper_size_mm in the answer is the LayOut viewport size that ends exactly at the crop. Scenes keep showing or hiding the cut faces as before; show_in_scenes names the only scenes that show them. hatch_overrides: per-material settings saved in the model and used by every section, keyed like the materials list update_section returns: an m_* tag (m_brick…), or for a part without one its tag and material joined by · (A-WALL · Concrete): pattern (ansi31, ansi32, ansi33, ansi37, concrete, plaster, insulation, wood, earth, stone, glass, membrane, solid), scale_mm, background and line (#rrggbb), fill; an empty object {} resets a material to the automatic hatch. The user can set the same in Extensions > AI Sketch Bridge > Section Hatch.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: { model_token: { type: 'string' }, name: tagSchema, section_id: tagSchema, scale: { type: 'number', minimum: 1, maximum: 2000 }, cut_line_mm: { type: 'number', minimum: 0, maximum: 2 }, crop_mm: { type: 'array', maxItems: 2, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } }, rotate_deg: { type: 'number', minimum: -360, maximum: 360 }, show_in_scenes: { type: 'array', minItems: 1, maxItems: 64, items: tagSchema }, fill: { type: 'string', enum: ['hatch', 'material', 'white', 'black'] }, hatch_overrides: { type: 'object', maxProperties: 64, additionalProperties: { type: 'object', additionalProperties: false, properties: { pattern: { type: 'string', enum: ['ansi31', 'ansi32', 'ansi33', 'ansi37', 'concrete', 'plaster', 'insulation', 'wood', 'earth', 'stone', 'glass', 'membrane', 'solid'] }, scale_mm: { type: 'number', minimum: 20, maximum: 5000 }, background: { type: 'string', pattern: '^#?[0-9a-fA-F]{6}$' }, line: { type: 'string', pattern: '^#?[0-9a-fA-F]{6}$' }, fill: { type: 'string', enum: ['hatch', 'material', 'white', 'black'] } } } } },
      },
      annotations: wr,
    },
    {
      name: 'create_key_board',
      description: "Build or rebuild the KEY board: one swatch and label per m_* / face_* / edge_* tag used in the model, with the tag's material, placed beside the model (or at origin_mm) for LayOut. Rebuilding replaces the old board in place.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          prefixes: { type: 'array', minItems: 1, maxItems: 8, items: { type: 'string', minLength: 1, maxLength: 16 } },
          swatch_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number', minimum: 50, maximum: 5000 } },
          text_height_mm: { type: 'number', minimum: 20, maximum: 1000 },
          origin_mm: { type: 'array', minItems: 3, maxItems: 3, items: { type: 'number' } },
        },
      },
      annotations: wr,
    },
    {
      name: 'place_entourage',
      description: 'Place trees, plants, people and cars from ~/.ai_sketch_bridge/components/: a .png/.jpg (cut-out with transparency) becomes a face-me image standing on origin_mm, scaled to height_mm; a .skp is scaled uniformly to height_mm. Use it for every tree and plant instead of modelling them from boxes.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'placements'],
        properties: {
          model_token: { type: 'string' },
          placements: {
            type: 'array',
            minItems: 1,
            maxItems: 24,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['file', 'origin_mm', 'height_mm'],
              properties: {
                file: { type: 'string', minLength: 1, maxLength: 128 },
                origin_mm: { type: 'array', minItems: 3, maxItems: 3, items: { type: 'number' } },
                height_mm: { type: 'number', minimum: 100, maximum: 40000 },
                rotate_z_deg: { type: 'number' },
                name: tagSchema,
                tag: tagSchema,
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'crop_image',
      description: CROP_IMAGE_DESCRIPTION,
      inputSchema: CROP_IMAGE_SCHEMA,
      annotations: ro,
    },
    {
      name: 'find_objects',
      description: "Find furniture, sanitary fixtures, kitchens, plants, cars and other things among the .skp files of the user's object library, a folder they choose once in SketchUp (Extensions > AI Sketch Bridge > Object Library...). The files are only read. First call it with kind or text (words of the file or folder name, Vietnamese or English, with or without accents): it lists the files that fit, and without either all kinds with their number. Then send up to 12 of them as files: each is measured once and comes back with width_mm (as seen from the front), depth_mm, height_mm, faces, picture (a small picture on this computer, crop_image shows it) and back, the side that goes to the wall in the axes of the file: left is -x, right +x, front -y, back +y. back is a guess until back_confirmed: look at the picture, and pass the right one to place_objects. Choose what fits the room and its doors by real size; above_floor_mm means it is drawn to hang that high; heavy means many faces. Nothing in the model changes.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          kind: { type: 'string', enum: ['toilet', 'basin', 'shower', 'bath', 'wardrobe', 'bed', 'sofa', 'desk', 'dining', 'tv', 'fridge', 'machine', 'kitchen', 'cabinet', 'altar', 'chair', 'table', 'lamp', 'motorbike', 'car', 'plant'] },
          text: { type: 'string', minLength: 1, maxLength: 80 },
          files: { type: 'array', minItems: 1, maxItems: 12, items: { type: 'string', minLength: 1, maxLength: 400 } },
          limit: { type: 'integer', minimum: 1, maximum: 200 },
        },
      },
      annotations: ro,
    },
    {
      name: 'place_objects',
      description: "Place things from the user's object library (find_objects) in the rooms of a house built with create_walls or the 2D plan, in one call with one question and one Undo. For each: id (the name it gets), file, storey (the storey group), at_mm, a point [x, y] in the room in the mm of the plan, where the middle of the piece shall be, and back_to, the wall it stands against: front has the smaller y, back the larger, left the smaller x, right the larger. The plugin turns the piece, moves it along that direction until its back touches the wall or its tiles, and stands it on the finished floor; so give at_mm the right place along the wall. Without back_to it stands around at_mm, turned by turn_deg (0, 90, 180, 270). gap_mm keeps it off the wall, A piece drawn to hang (above_floor_mm in find_objects) keeps that height by itself; base_mm lifts it further, such as a basin on a counter or a lamp. back tells which side of the file goes to the wall when find_objects does not know or guessed wrong; it is remembered. tag replaces the tag of its kind (I-SANITARY, I-FURNITURE, I-CABINET, I-APPLIANCE, I-LIGHTING, I-DECOR). A piece that runs into a wall, column or beam is refused and then nothing is placed; to_look_at names pieces before a window or door, too near to something in front, or overlapping each other: correct these. Do it after create_finishes and the doors. Files that bring lines for the plan show those in plans and the body elsewhere. Which piece goes where is the user's choice unless the drawing shows it: say what you chose. Look at pictures of every room afterwards.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'objects'],
        properties: {
          model_token: { type: 'string' },
          house: tagSchema,
          objects: {
            type: 'array',
            minItems: 1,
            maxItems: 40,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['id', 'file', 'at_mm'],
              properties: {
                id: tagSchema,
                file: { type: 'string', minLength: 1, maxLength: 400 },
                storey: tagSchema,
                at_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } },
                back_to: { type: 'string', enum: ['front', 'back', 'left', 'right'] },
                turn_deg: { type: 'integer', enum: [0, 90, 180, 270] },
                back: { type: 'string', enum: ['front', 'back', 'left', 'right'] },
                gap_mm: { type: 'number', minimum: 0, maximum: 5000 },
                base_mm: { type: 'number', minimum: 0, maximum: 10000 },
                tag: tagSchema,
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'annotate_plans',
      description: "Draw what the flat plans of a house need to be read, in one call with one question and one Undo: grid lines with bubbles, chains of dimensions around the house, room names with their areas, door swings, the way up a stair, floor levels and where the sections lie. The house must be built with create_walls or the 2D plan; all points are the mm of that plan. plans: storey (the storey group), rooms, dims, doors, stairs and levels; leave plans out for grid lines and outer dimensions on every storey. rooms: name as on the drawing, at_mm, the point where the name goes, inside the room; the area between the walls is measured by the plugin; points_mm gives the outline of a room that walls do not close or part from the next; note is a line below, such as the floor level. dims: chains of your own inside the house: axis x measures along x, at_mm is where the line lies on the other axis, points_mm the positions along the axis. Swings of doors made with place_doors are drawn by themselves once hinge and swing were given there; to_look_at names those without: read both from the drawing and set them with place_doors; for doors that were not made that way give doors: hinge_mm and latch_mm, the two ends of the closed leaf, and into_mm, any point on the side it opens to; one row for each leaf. stairs: points_mm, the walking line from the lowest step up, ending where the cut takes the stair away, with text at its foot (default LÊN). levels: at_mm, a free spot; the plugin measures the floor there and writes it from zero_mm, the height in the model that the drawing calls ±0,000 (default 0). Marks of the MC sections in the model come by themselves. Outside there are by itself up to three chains per side: openings below the cut with the corners, grid lines, the whole. sides (front has the smaller y; default front and left) says on which sides chains and bubbles go. grids: id, axis (x: a line at that x) and at, as the drawing names them; without grids those of the 2D plan panel are taken. Do not invent grid lines, room names or door swings: read them from the drawing or ask. Lines and letters have the right size at 1:scale (default 100), so set the LayOut viewport to that scale. The notes lie just under the cut (cut_height_mm, default 1200, the same as in create_scene_set) on a tag for each storey, and only the flat scene MB of that storey shows them. Call it before create_scene_set, or after it: plans that exist get wider paper. After a change in the house call it again with the storeys only: all that was given is remembered and the old notes are replaced. Look at a picture of every plan; move at_mm where a name or level lies on a line or on furniture.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          house: tagSchema,
          plans: {
            type: 'array',
            minItems: 1,
            maxItems: 20,
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                storey: tagSchema,
                rooms: {
                  type: 'array',
                  maxItems: 40,
                  items: {
                    type: 'object',
                    additionalProperties: false,
                    required: ['name', 'at_mm'],
                    properties: {
                      name: { type: 'string', minLength: 1, maxLength: 40 },
                      at_mm: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } },
                      points_mm: { type: 'array', minItems: 4, maxItems: 200, items: { type: 'array', minItems: 2, maxItems: 2, items: { type: 'number' } } },
                      note: { type: 'string', minLength: 1, maxLength: 40 },
                    },
                  },
                },
                dims: {
                  type: 'array',
                  maxItems: 20,
                  items: {
                    type: 'object',
                    additionalProperties: false,
                    required: ['axis', 'at_mm', 'points_mm'],
                    properties: { axis: { type: 'string', enum: ['x', 'y'] }, at_mm: { type: 'number' }, points_mm: { type: 'array', minItems: 2, maxItems: 40, items: { type: 'number' } } },
                  },
                },
                doors: {
                  type: 'array',
                  maxItems: 80,
                  items: {
                    type: 'object',
                    additionalProperties: false,
                    required: ['hinge_mm', 'latch_mm', 'into_mm'],
                    properties: { hinge_mm: xy, latch_mm: xy, into_mm: xy },
                  },
                },
                stairs: {
                  type: 'array',
                  maxItems: 10,
                  items: {
                    type: 'object',
                    additionalProperties: false,
                    required: ['points_mm'],
                    properties: { points_mm: { type: 'array', minItems: 2, maxItems: 40, items: xy }, text: { type: 'string', minLength: 1, maxLength: 20 } },
                  },
                },
                levels: {
                  type: 'array',
                  maxItems: 40,
                  items: { type: 'object', additionalProperties: false, required: ['at_mm'], properties: { at_mm: xy } },
                },
              },
            },
          },
          grids: {
            type: 'array',
            maxItems: 60,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['id', 'axis', 'at'],
              properties: { id: { type: 'string', minLength: 1, maxLength: 6 }, axis: { type: 'string', enum: ['x', 'y'] }, at: { type: 'number' } },
            },
          },
          sides: { type: 'array', maxItems: 4, items: { type: 'string', enum: ['front', 'back', 'left', 'right'] } },
          scale: { type: 'number', minimum: 10, maximum: 1000 },
          cut_height_mm: { type: 'number', minimum: 100, maximum: 10000 },
          zero_mm: { type: 'number', minimum: -1000000, maximum: 1000000 },
        },
      },
      annotations: wr,
    },
    {
      name: 'cover_doors',
      description: COVER_DOORS_DESCRIPTION,
      inputSchema: COVER_DOORS_SCHEMA,
      annotations: wr,
    },
    {
      name: 'read_plan2d',
      description: READ_PLAN2D_DESCRIPTION,
      inputSchema: { type: 'object', properties: { storey: { type: 'integer', minimum: 1, maximum: 60 } }, additionalProperties: false },
      annotations: ro,
    },
    {
      name: 'edit_plan2d',
      description: EDIT_PLAN2D_DESCRIPTION,
      inputSchema: EDIT_PLAN2D_SCHEMA,
      annotations: wr,
    },
    {
      name: 'read_project',
      description: READ_PROJECT_DESCRIPTION,
      inputSchema: { type: 'object', properties: {}, additionalProperties: false },
      annotations: ro,
    },
    {
      name: 'save_project',
      description: SAVE_PROJECT_DESCRIPTION,
      inputSchema: SAVE_PROJECT_SCHEMA,
      annotations: wr,
    },
    {
      name: 'extrude_svg',
      description: "Build parts from a 2D vector trace instead of boxes. Send SVG path data (d), one closed path per part (M L H V C S Q T A Z, absolute or relative; inner closed subpaths become holes), traced at mm_per_unit scale (default 1 = mm). view elevation: drawn as seen from the front (x right, y down); each path is pushed back into +Y by depth_mm, starting offset_mm from origin_mm y (negative offset = projects in front of the wall line). view plan: drawn from above (x right, y down = toward the street); each path is pushed up by height_mm from origin_mm z + offset_mm. The drawing's lowest point (or baseline_y) sits on origin_mm. Use it for every part that is not a plain box: folded or angled fins and frames (trace their plan), frames with openings, arches, stepped or sloped parapets, curved canopies. When building from a photo, first show the user the SVG trace and a table of parts (name, plan shape, depth or projection, material) and get approval.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'paths'],
        properties: {
          model_token: { type: 'string' },
          view: { type: 'string', enum: ['elevation', 'plan'] },
          mm_per_unit: { type: 'number', minimum: 0.01, maximum: 1000 },
          origin_mm: { type: 'array', minItems: 3, maxItems: 3, items: { type: 'number' } },
          rotate_z_deg: { type: 'number' },
          baseline_y: { type: 'number' },
          group: tagSchema,
          paths: {
            type: 'array',
            minItems: 1,
            maxItems: 40,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['name', 'd'],
              properties: {
                name: tagSchema,
                d: { type: 'string', minLength: 1, maxLength: 60000 },
                depth_mm: { type: 'number', minimum: 1, maximum: 100000 },
                height_mm: { type: 'number', minimum: 1, maximum: 100000 },
                offset_mm: { type: 'number', minimum: -100000, maximum: 100000 },
                tag: tagSchema,
                material: tagSchema,
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'run_ruby',
      description: "Run a Ruby script in SketchUp for geometry the other tools cannot build well: arrays of fins or slats, panel cladding, patterned screens, textured materials, many similar parts in one go. Off until the user turns on Extensions > AI Sketch Bridge > Allow AI to run Ruby code; the user sees the whole script and approves each run unless their 30-minute auto-approve is on, and it is one Undo step (undone on error). The script sees model and entities (active entities); use .mm for lengths, put new geometry in named, tagged groups, and do not touch files, network or other models. Prefer plan_* planners for doors, windows, stairs, roofs and mouldings. Returns the script's value, printed output and how many entities it added.",
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'code'],
        properties: {
          model_token: { type: 'string' },
          code: { type: 'string', minLength: 1, maxLength: 30000 },
          purpose: { type: 'string', maxLength: 200 },
        },
      },
      annotations: wr,
    },
    {
      name: 'setup_tags',
      description: 'Create SketchUp Tag Folders, Tags, RGB colors, and dash line styles from a built-in IFC4-based preset ("ifc_bim" with every IFC4 element class, in folders by discipline such as (A) ARCHITECTURAL, or "ifc_compact" for a house without surroundings and services) and/or a custom folders array (e.g. a company template) in one undoable step. Each tag may carry an IFC4 class (ifc) stored as a tag attribute. materials: true also creates one material per m_* tag, named like the tag, from <tag>.skm or <tag>.jpg/.png in the materials folder or else the tag colour; existing materials of the template are never changed. textures: true gives every m_* material that has only a colour a texture: <tag>.skm or a picture in the materials folder first, else SketchUp\'s own material for that family (brick, marble/stone, concrete, wood, metal, tile, plaster, roofing, ground); materials that already have a texture are never changed. It can be sent alone. naming: "dot" writes the tags of the model as A. DOOR, 3. LEVEL 1, !grid, "hyphen" back as A-DOOR, LVL-01, ANNO-GRID: names only, parts and scenes stay; it can be sent alone. The building tools take either and find the tag of the file (A-DOOR finds A. DOOR), so change the writing only when the user wants it.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          preset: { type: 'string', enum: ['ifc_bim', 'ifc_compact', 'ifc_full'] },
          naming: { type: 'string', enum: ['hyphen', 'dot'] },
          materials: { type: 'boolean' },
          textures: { type: 'boolean' },
          folders: {
            type: 'array',
            maxItems: 50,
            items: {
              type: 'object',
              additionalProperties: false,
              required: ['tags'],
              properties: {
                name: { type: 'string', maxLength: 64 },
                tags: {
                  type: 'array',
                  minItems: 1,
                  maxItems: 100,
                  items: {
                    type: 'object',
                    additionalProperties: false,
                    required: ['name'],
                    properties: {
                      name: { type: 'string', minLength: 1, maxLength: 64 },
                      rgb: { type: 'array', minItems: 3, maxItems: 3, items: { type: 'integer', minimum: 0, maximum: 255 } },
                      dash: { type: 'string', maxLength: 32 },
                      ifc: { type: 'string', pattern: '^Ifc[A-Za-z]{2,60}$' },
                    },
                  },
                },
              },
            },
          },
        },
      },
      annotations: wr,
    },
    {
      name: 'follow_me',
      description: 'Sweep 1–8 2D cross-section profiles [right_mm, up_mm]. Use path_2d_mm (plane, origin_mm) for moldings, cornices and arch trims: exact mitres, arcs by bulge. Use path_3d_mm for free 3D paths such as handrails.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'sweeps'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          sweeps: { type: 'array', minItems: 1, maxItems: 8, items: sweepSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'boolean_solid',
      description: 'Run 1–16 SketchUp Pro Solid Tools boolean operations (subtract, trim, union, intersect) on manifold solids in the same context. Preserves target name/material/tag.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'operations'],
        properties: {
          model_token: { type: 'string' },
          operations: { type: 'array', minItems: 1, maxItems: 16, items: boolOpSchema },
        },
      },
      annotations: de,
    },
    {
      name: 'apply_materials',
      description: 'Apply named materials, texture maps (from ~/.ai_sketch_bridge/materials/ with size_mm, or a pattern of tiles, bricks, stone, boards or roof tiles in real size), and optional tags to up to 64 existing groups.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'assignments'],
        properties: {
          model_token: { type: 'string' },
          assignments: { type: 'array', minItems: 1, maxItems: 64, items: assignSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'group_entities',
      description: 'Wrap existing entities (in model root or parent_path) into a named Group or reusable Component (as_component: true) with optional tag.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'group_name'],
        properties: {
          model_token: { type: 'string' },
          group_name: tagSchema,
          tag: tagSchema,
          as_component: { type: 'boolean' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          target_ids: idList128,
          target_names: idList128,
        },
      },
      annotations: wr,
    },
    {
      name: 'transform_entities',
      description: 'Move (translate_mm), 3D-rotate (rotate_deg [rx,ry,rz] or rotate_z_deg), mirror (X/Y/Z), and/or scale up to 32 existing Groups/ComponentInstances.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'operations'],
        properties: {
          model_token: { type: 'string' },
          operations: { type: 'array', minItems: 1, maxItems: 32, items: transformOpSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'clone_entities',
      description: 'Clone up to 32 existing Groups/Components (including nested modules) with 3D rotation, mirror, scale, parent_path and optional linear_array (up to 64 copies per item, 500 per call).',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'clones'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          clones: { type: 'array', minItems: 1, maxItems: 32, items: cloneSchema },
        },
      },
      annotations: wr,
    },
    {
      name: 'delete_entities',
      description: 'Delete 1–128 Groups or ComponentInstances matched by target_ids or target_names (undoable). SketchUp asks the user first, except for parts made during the current auto-approved run that nobody has changed since.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token'],
        properties: {
          model_token: { type: 'string' },
          target_ids: idList128,
          target_names: idList128,
        },
      },
      annotations: de,
    },
    {
      name: 'place_component',
      description: 'Load and place 1–16 local .skp library components from ~/.ai_sketch_bridge/components/ with world origin_mm, 3D rotation, mirror, scale, tag and parent_path.',
      inputSchema: {
        type: 'object',
        additionalProperties: false,
        required: ['model_token', 'placements'],
        properties: {
          model_token: { type: 'string' },
          parent_group: tagSchema,
          parent_path: parentPathSchema,
          placements: { type: 'array', minItems: 1, maxItems: 16, items: placementSchema },
        },
      },
      annotations: wr,
    },
  ];
  // Every editing tool takes an optional request_id, so a request can be sent again without being built twice.
  for (const t of catalog) {
    if (EDIT_TOOLS.has(t.name)) t.inputSchema.properties.request_id = { type: 'string', pattern: '^[0-9a-f]{32}$', description: REQUEST_ID_DESCRIPTION };
  }
  return catalog;
}

// --- Local SketchUp File-IPC ---

function liveSession() {
  const root = path.join(getHomeDir(), '.ai_sketch_bridge');
  const live = [];
  if (fs.existsSync(root) && isPlainPath(root)) {
    for (const entry of fs.readdirSync(root)) {
      if (!/^[a-f0-9]{32}$/.test(entry)) continue;
      const dir = path.join(root, entry);
      const beat = path.join(dir, 'alive');
      try {
        if (!isPlainPath(dir) || !fs.existsSync(beat) || !isPlainPath(beat)) continue;
        const ageSec = (Date.now() - fs.statSync(beat).mtimeMs) / 1000;
        if (ageSec >= -2 && ageSec < 15) live.push(dir);
      } catch {}
    }
  }
  requireCond(
    live.length > 0,
    'Open one SketchUp window, select Extensions > AI Sketch Bridge > Start bridge and close the OK dialog.'
  );
  if (live.length > 1) {
    const versions = live.map((dir) => {
      const v = sessionMeta(dir)?.extension_version;
      return typeof v === 'string' && /^[0-9.]{1,16}$/.test(v) ? `v${v}` : 'unknown version';
    });
    throw new Error(
      `More than one active bridge (${live.length} SketchUp windows: ${versions.join(', ')}). ` +
        'Press Stop bridge in the extra windows, or close them, so exactly one window runs the bridge.'
    );
  }
  return live[0];
}

// The AI app runs its own copy of this gateway. When the SketchUp plugin is newer, that copy hides tools.
export function gatewayNotice(meta) {
  if (!Array.isArray(meta?.tools)) return null;
  const missing = meta.tools.filter((t) => typeof t === 'string' && !KNOWN_TOOLS.includes(t)).slice(0, 32);
  if (missing.length === 0) return null;
  const ver = typeof meta.extension_version === 'string' ? ` v${meta.extension_version}` : '';
  return (
    `The MCP gateway this AI app runs is older than the SketchUp plugin${ver} and cannot offer: ${missing.join(', ')}. ` +
    'Press Start bridge once in SketchUp 1.8.2 or later (it updates the installed gateway) or run Cai-MCP.cmd from the same release, then restart the AI app.'
  );
}

function sessionMeta(sessionDir) {
  const metaPath = path.join(sessionDir, 'meta.json');
  try {
    if (!fs.existsSync(metaPath) || !isPlainPath(metaPath) || fs.statSync(metaPath).size > 16384) return null;
    return JSON.parse(fs.readFileSync(metaPath, 'utf8'));
  } catch {
    return null;
  }
}

export function validateModelToken(args, sessionDir) {
  const t = args?.model_token;
  const sessionId = path.basename(sessionDir);
  requireCond(
    typeof t === 'string' && /^[a-f0-9]{32}:[0-9]+$/.test(t) && t.startsWith(`${sessionId}:`),
    'Call model_info for the active SketchUp session first.'
  );
}

function validateVector(v, isSize) {
  requireCond(Array.isArray(v) && v.length === 3, 'Each vector must contain three numbers in mm.');
  for (const x of v) {
    requireCond(typeof x === 'number' && Number.isFinite(x), 'Use numeric coordinates.');
    requireCond(
      Math.abs(x) <= 1000000 && (!isSize || x >= 1),
      'Coordinate limit +/-1000000 mm. Each size must be at least 1 mm.'
    );
  }
}

function removeOwnFile(p) {
  try {
    if (fs.existsSync(p) && isPlainPath(p)) fs.unlinkSync(p);
  } catch {}
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

export async function callLocalTool(tool, args) {
  const readOnly = READ_ONLY_TOOLS.has(tool);
  const edit = EDIT_TOOLS.has(tool);
  requireCond(readOnly || edit, 'Unknown tool.');
  requireCond(args && typeof args === 'object' && !Array.isArray(args), 'Invalid tool arguments.');
  if (tool === 'list_materials' || tool === 'list_extensions') {
    requireCond(Object.keys(args).length === 0, 'Invalid tool arguments.');
  }
  if (tool === 'model_info') {
    for (const k of Object.keys(args)) requireCond(k === 'receipt_id', `Unknown model_info argument: ${k}`);
    if ('receipt_id' in args) requireCond(typeof args.receipt_id === 'string' && REQUEST_ID_PATTERN.test(args.receipt_id), 'receipt_id must be 32 lowercase hex characters.');
  }
  if (edit && 'request_id' in args) {
    requireCond(typeof args.request_id === 'string' && REQUEST_ID_PATTERN.test(args.request_id), 'request_id must be 32 lowercase hex characters, as named in the timeout error.');
  }

  if (tool === 'read_project') {
    requireCond(Object.keys(args).length === 0, 'Invalid tool arguments.');
  }
  if (tool === 'read_plan2d') {
    requireCond(Object.keys(args).every((k) => k === 'storey') && (!('storey' in args) || (Number.isInteger(args.storey) && args.storey >= 1 && args.storey <= 60)), 'Invalid tool arguments.');
  }

  if (tool === 'cover_doors') {
    for (const k of Object.keys(args)) requireCond(k === 'covers', `Unknown cover_doors argument: ${k}`);
    if ('covers' in args) {
      requireCond(Array.isArray(args.covers) && args.covers.length >= 1 && args.covers.length <= 60, 'covers must list 1 to 60 doors.');
      for (const c of args.covers) {
        requireCond(c && typeof c === 'object' && typeof c.id === 'string' && ['standard', 'keep'].includes(c.how), 'Every cover needs id and how: "standard" or "keep".');
        for (const k of Object.keys(c)) requireCond(COVER_KEYS.includes(k), `Unknown field of a cover: ${k}`);
      }
    }
  }

  if (tool === 'crop_image') {
    for (const k of Object.keys(args)) requireCond(['path', 'region'].includes(k), `Unknown crop_image argument: ${k}`);
    requireCond(typeof args.path === 'string' && args.path.trim().length > 0 && args.path.length <= 1024 && !/[\x00-\x1f]/.test(args.path), 'Provide path: the full path of an image file.');
    requireCond(CROP_IMAGE_PATTERN.test(args.path.trim()), 'Only png, jpg, jpeg, bmp, tif and webp images can be cropped.');
    if ('region' in args) {
      const r = args.region;
      requireCond(Array.isArray(r) && r.length === 4 && r.every((v) => typeof v === 'number' && Number.isFinite(v) && v >= 0 && v <= 1), 'region must be [left, top, right, bottom], each a share from 0 to 1.');
      requireCond(r[2] > r[0] && r[3] > r[1], 'region right must be greater than left, and bottom greater than top.');
    }
  }

  if (tool === 'save_project') {
    for (const k of Object.keys(args)) requireCond(SAVE_PROJECT_KEYS.includes(k), `Unknown save_project argument: ${k}`);
    requireCond(args.record && typeof args.record === 'object' && !Array.isArray(args.record), 'record must be a JSON object.');
    const recordBytes = Buffer.byteLength(JSON.stringify(args.record), 'utf8');
    requireCond(recordBytes <= MAX_PROJECT_RECORD_BYTES, `record is ${recordBytes} bytes; the limit is ${MAX_PROJECT_RECORD_BYTES} bytes.`);
    if ('base_revision' in args) requireCond(Number.isInteger(args.base_revision) && args.base_revision >= 0, 'base_revision must be a whole number of 0 or more.');
    if ('locked_sizes' in args) {
      const problem = lockedSizesError(args.locked_sizes);
      requireCond(problem === null, problem);
    }
    if ('image_paths' in args) {
      requireCond(Array.isArray(args.image_paths) && args.image_paths.length >= 1 && args.image_paths.length <= 8, 'image_paths must list 1 to 8 files.');
      for (const p of args.image_paths) {
        requireCond(typeof p === 'string' && p.trim().length > 0 && p.length <= 1024 && !/[\x00-\x1f]/.test(p), 'Each image path must be a file path of up to 1024 characters.');
        requireCond(PROJECT_IMAGE_PATTERN.test(p.trim()), `Only png, jpg, jpeg, webp and pdf files can be kept: ${path.basename(p)}`);
      }
    }
  }

  if (tool === 'read_drawing') {
    requireCond(typeof args.path === 'string' && args.path.trim().length > 0 && args.path.length <= 1024, 'Provide path: the full path of a .dxf or .dwg file.');
    requireCond(/\.(dxf|dwg)$/i.test(args.path.trim()), 'Only .dxf and .dwg files can be read.');
    for (const k of Object.keys(args)) requireCond(READ_DRAWING_KEYS.includes(k), `Unknown read_drawing argument: ${k}`);
  }

  const session = liveSession();
  const meta = sessionMeta(session);
  if (Array.isArray(meta?.tools) && !meta.tools.includes(tool)) {
    const ver = meta.extension_version ? ` (running v${meta.extension_version})` : '';
    throw new Error(
      `SketchUp is running an older AI Sketch Bridge extension in memory${ver} that does not support '${tool}'. ` +
        'Install the latest RBZ and select Extensions > AI Sketch Bridge > Reload bridge (or restart SketchUp).'
    );
  }

  const seconds = tool === 'create_section' || tool === 'create_scene_set' || tool === 'create_build_scenes' || tool === 'update_section' || tool === 'run_ruby' || tool === 'edit_plan2d' || tool === 'read_drawing' ? 120 : tool === 'save_project' || tool === 'place_doors' || tool === 'place_objects' || tool === 'annotate_plans' ? 90 : tool === 'read_project' || tool === 'read_plan2d' ? 30 : tool === 'crop_image' || tool === 'cover_doors' || tool === 'find_objects' ? 60 : edit ? 45 : tool === 'check_clashes' || tool === 'check_model' ? 40 : tool === 'capture_view' && 'views' in args ? 60 : tool === 'capture_view' || tool === 'inspect_entities' ? 15 : 8;
  const payload = { tool };

  if (readOnly) {
    if (tool === 'list_entities') {
      if ('limit' in args) payload.limit = args.limit;
      if ('name_contains' in args) payload.name_contains = args.name_contains;
      if ('only_selected' in args) payload.only_selected = args.only_selected;
    } else if (tool === 'inspect_entities') {
      if ('target_ids' in args) payload.target_ids = args.target_ids;
    } else if (tool === 'capture_view') {
      if ('filename' in args) payload.filename = args.filename;
      if ('width' in args) payload.width = args.width;
      if ('height' in args) payload.height = args.height;
      if ('zoom_to_ids' in args) payload.zoom_to_ids = args.zoom_to_ids;
      if ('views' in args) payload.views = args.views;
    } else if (tool === 'check_clashes') {
      for (const k of ['target_ids', 'tolerance_mm', 'limit']) if (k in args) payload[k] = args[k];
    } else if (tool === 'check_model') {
      if ('limit' in args) payload.limit = args.limit;
    } else if (tool === 'find_objects') {
      for (const k of ['kind', 'text', 'files', 'limit']) if (k in args) payload[k] = args[k];
    } else if (tool === 'cover_doors') {
      if ('covers' in args) payload.covers = args.covers;
    } else if (tool === 'crop_image') {
      for (const k of ['path', 'region']) if (k in args) payload[k] = args[k];
    } else if (tool === 'read_plan2d') {
      if ('storey' in args) payload.storey = args.storey;
    } else if (tool === 'read_drawing') {
      for (const k of READ_DRAWING_KEYS) if (k in args) payload[k] = args[k];
    } else if (tool === 'model_info') {
      if ('receipt_id' in args) payload.receipt_id = args.receipt_id;
    } else if (tool === 'select_entities') {
      if ('clear' in args) payload.clear = args.clear;
      if ('target_ids' in args) payload.target_ids = args.target_ids;
      if ('target_names' in args) payload.target_names = args.target_names;
    }
  }

  let requestId = null;
  if (edit) {
    validateModelToken(args, session);
    payload.model_token = args.model_token;
    requestId = args.request_id || crypto.randomBytes(16).toString('hex');
    payload.request_id = requestId;
    if ('parent_group' in args) payload.parent_group = args.parent_group;
    if ('parent_path' in args) payload.parent_path = args.parent_path;

    if (tool === 'create_boxes') {
      requireCond(Array.isArray(args.boxes) && args.boxes.length >= 1 && args.boxes.length <= 64, 'Provide 1 to 64 boxes and the current model_token.');
      for (const b of args.boxes) {
        requireCond(
          typeof b?.name === 'string' && b.name.trim().length > 0 && b.name.length <= 64 && !/[\x00-\x1f]/.test(b.name),
          'Use a visible box name of 1 to 64 characters and two vectors.'
        );
        validateVector(b.origin_mm, false);
        validateVector(b.size_mm, true);
      }
      payload.boxes = args.boxes;
    } else if (tool === 'create_extrusions') {
      requireCond(Array.isArray(args.profiles), 'Provide model_token and profiles.');
      payload.profiles = args.profiles;
    } else if (tool === 'create_walls') {
      requireCond(Array.isArray(args.parts) && args.parts.length >= 1 && args.parts.length <= 400 && Array.isArray(args.storeys), 'Provide model_token, parts (1 to 400) and storeys.');
      for (const k of ['parts', 'storeys', 'defaults', 'origin_mm', 'wall_tag', 'column_tag', 'beam_tag', 'slab_tag', 'wall_material', 'column_material', 'beam_material', 'slab_material', 'fit', 'slab_joint', 'blinding', 'lintels']) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_finishes') {
      requireCond([args.rooms, args.faces].some((l) => Array.isArray(l) && l.length > 0), 'Provide model_token and rooms or faces.');
      for (const k of ['house', 'rooms', 'faces']) if (k in args) payload[k] = args[k];
    } else if (tool === 'hide_seams') {
      if ('show' in args) payload.show = args.show;
    } else if (tool === 'edit_plan2d') {
      requireCond(EDIT_PLAN2D_LISTS.some((k) => Array.isArray(args[k]) && args[k].length > 0), 'Give at least one of storeys, grids, underlays, add, change, remove.');
      for (const k of [...EDIT_PLAN2D_LISTS, 'note']) if (k in args) payload[k] = args[k];
    } else if (tool === 'edit_openings') {
      requireCond(typeof args.wall_id === 'string' && Array.isArray(args.changes), 'Provide model_token, wall_id and changes.');
      payload.wall_id = args.wall_id;
      payload.changes = args.changes;
    } else if (tool === 'fit_to_part') {
      requireCond(Array.isArray(args.fits) && args.fits.length >= 1 && args.fits.length <= 64, 'Provide model_token and fits (1 to 64).');
      payload.fits = args.fits;
    } else if (tool === 'place_doors') {
      requireCond(
        Array.isArray(args.wall_ids) || Array.isArray(args.door_ids) || Array.isArray(args.openings) || args.selection === true || args.all === true,
        'Say which openings: wall_ids, openings, door_ids, selection: true or all: true.'
      );
      for (const k of PLACE_DOORS_KEYS) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_mesh') {
      requireCond(Array.isArray(args.meshes), 'Provide model_token and meshes.');
      payload.meshes = args.meshes;
    } else if (tool === 'create_curves') {
      requireCond(Array.isArray(args.curves), 'Provide model_token and curves.');
      payload.curves = args.curves;
    } else if (tool === 'setup_tags') {
      requireCond(
        typeof args.preset === 'string' || Array.isArray(args.folders) || args.textures === true || typeof args.naming === 'string',
        'Provide model_token and preset ("ifc_bim", "ifc_compact"), folders, naming or textures: true.'
      );
      if (typeof args.preset === 'string') payload.preset = args.preset;
      if (Array.isArray(args.folders)) payload.folders = args.folders;
      if ('naming' in args) payload.naming = args.naming;
      if ('materials' in args) payload.materials = args.materials;
      if ('textures' in args) payload.textures = args.textures;
    } else if (tool === 'follow_me') {
      requireCond(Array.isArray(args.sweeps), 'Provide model_token and sweeps.');
      payload.sweeps = args.sweeps;
    } else if (tool === 'boolean_solid') {
      requireCond(Array.isArray(args.operations), 'Provide model_token and operations.');
      payload.operations = args.operations;
    } else if (tool === 'apply_materials') {
      requireCond(Array.isArray(args.assignments), 'Provide model_token and assignments.');
      payload.assignments = args.assignments;
    } else if (tool === 'group_entities') {
      requireCond(
        typeof args.group_name === 'string' && (Array.isArray(args.target_ids) || Array.isArray(args.target_names)),
        'Provide model_token, group_name, and target_ids or target_names.'
      );
      payload.group_name = args.group_name;
      if ('target_ids' in args) payload.target_ids = args.target_ids;
      if ('target_names' in args) payload.target_names = args.target_names;
      if ('tag' in args) payload.tag = args.tag;
      if ('as_component' in args) payload.as_component = args.as_component;
    } else if (tool === 'transform_entities') {
      requireCond(Array.isArray(args.operations), 'Provide model_token and operations.');
      payload.operations = args.operations;
    } else if (tool === 'clone_entities') {
      requireCond(Array.isArray(args.clones), 'Provide model_token and clones.');
      payload.clones = args.clones;
    } else if (tool === 'delete_entities') {
      requireCond(Array.isArray(args.target_ids) || Array.isArray(args.target_names), 'Provide target_ids or target_names.');
      if ('target_ids' in args) payload.target_ids = args.target_ids;
      if ('target_names' in args) payload.target_names = args.target_names;
    } else if (tool === 'place_component') {
      requireCond(Array.isArray(args.placements), 'Provide model_token and placements.');
      payload.placements = args.placements;
    } else if (tool === 'annotate_plans') {
      for (const k of ['house', 'plans', 'grids', 'sides', 'scale', 'cut_height_mm', 'zero_mm']) if (k in args) payload[k] = args[k];
    } else if (tool === 'place_objects') {
      requireCond(Array.isArray(args.objects) && args.objects.length > 0, 'Provide model_token and objects.');
      for (const k of ['house', 'objects']) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_scene_set') {
      for (const k of ['house', 'storeys', 'elevations', 'views', 'roof', 'hide_tags_2d', 'hide_tags_3d', 'sections', 'cut_height_mm', 'scale', 'cut_line_mm', 'fill', 'flat_look']) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_build_scenes') {
      for (const k of ['steps', 'parts', 'colors']) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_section') {
      requireCond(typeof args.name === 'string' && ['plan', 'section'].includes(args.kind), 'Provide model_token, name and kind (plan or section).');
      for (const k of ['name', 'kind', 'elevation_mm', 'cut_height_mm', 'line_mm', 'look', 'hide_tags', 'faces', 'fill', 'crop_mm', 'scale', 'cut_line_mm', 'rotate_deg', 'scene', 'extra_scenes']) if (k in args) payload[k] = args[k];
    } else if (tool === 'update_section') {
      requireCond(typeof args.name === 'string' || typeof args.section_id === 'string', 'Provide model_token and name or section_id.');
      for (const k of ['name', 'section_id', 'fill', 'hatch_overrides', 'scale', 'cut_line_mm', 'crop_mm', 'rotate_deg', 'show_in_scenes']) if (k in args) payload[k] = args[k];
    } else if (tool === 'create_key_board') {
      for (const k of ['prefixes', 'swatch_mm', 'text_height_mm', 'origin_mm']) if (k in args) payload[k] = args[k];
    } else if (tool === 'place_entourage') {
      requireCond(Array.isArray(args.placements), 'Provide model_token and placements.');
      payload.placements = args.placements;
    } else if (tool === 'extrude_svg') {
      requireCond(Array.isArray(args.paths), 'Provide model_token and paths.');
      for (const k of ['view', 'mm_per_unit', 'origin_mm', 'rotate_z_deg', 'baseline_y', 'group', 'paths']) if (k in args) payload[k] = args[k];
    } else if (tool === 'save_project') {
      for (const k of ['record', 'base_revision', 'image_paths', 'locked_sizes']) if (k in args) payload[k] = args[k];
    } else if (tool === 'run_ruby') {
      requireCond(typeof args.code === 'string' && args.code.length > 0, 'Provide model_token and code.');
      payload.code = args.code;
      if (typeof args.purpose === 'string') payload.purpose = args.purpose;
    }
  }

  payload.deadline = Date.now() / 1000 + seconds;
  const data = Buffer.from(JSON.stringify(payload), 'utf8');
  requireCond(data.length <= MAX_REQUEST_BYTES, 'Request exceeds 128 KiB.');

  const prefix = path.join(session, requestId && !('request_id' in args) ? requestId : crypto.randomBytes(16).toString('hex'));
  const tmp = `${prefix}.sending`;
  const req = `${prefix}.request`;
  const res = `${prefix}.response`;

  const started = Date.now();
  try {
    fs.writeFileSync(tmp, data, { flag: 'wx' });
    fs.renameSync(tmp, req);
    while ((Date.now() - started) / 1000 < seconds) {
      if (fs.existsSync(res)) {
        requireCond(isPlainPath(res) && fs.statSync(res).size <= 1048576, 'Unexpected response file.');
        const envelope = JSON.parse(fs.readFileSync(res, 'utf8'));
        if (envelope?.ok !== true) {
          throw new Error(typeof envelope?.error === 'string' ? envelope.error : 'Invalid reply from SketchUp.');
        }
        requireCond(envelope.result && typeof envelope.result === 'object', 'Empty response from SketchUp.');
        if (tool === 'model_info') {
          requireCond(
            typeof envelope.result.title === 'string' && typeof envelope.result.selected_count === 'number',
            'Missing model title or selected_count.'
          );
          const notice = gatewayNotice(meta);
          if (notice) envelope.result.gateway_warning = notice;
        }
        return envelope.result;
      }
      await sleep(75);
    }
    throw new Error(
      edit
        ? editTimeoutMessage(requestId, seconds)
        : 'No reply in 8 seconds. Close dialogs in SketchUp and check Start bridge.'
    );
  } finally {
    removeOwnFile(tmp);
    removeOwnFile(req);
    removeOwnFile(res);
  }
}

// --- Remote MCP Stateless HTTP Client ---

export class RemoteClient {
  constructor(fetchImpl = globalThis.fetch) {
    this.fetch = fetchImpl;
    this.protocolVersion = null;
    this.toolsCache = null;
    this.toolsCached = false;
    this.listFailed = false;
    this.reqId = 1;
  }

  reset() {
    this.protocolVersion = null;
    this.toolsCache = null;
    this.toolsCached = false;
    this.listFailed = false;
  }

  // A remote call is forwarded only for a name the server advertised (read-only) in its latest tools/list.
  async isAdvertised(cfg, name) {
    const tools = await this.fetchAllowedTools(cfg);
    return tools.some((t) => t.name === name);
  }

  async rpc(cfg, method, params, timeoutMs) {
    requireCond(cfg && cfg.token, 'Remote MCP token is not configured.');
    const headers = {
      'Content-Type': 'application/json',
      Accept: 'application/json, text/event-stream',
      Authorization: `Bearer ${cfg.token}`,
      'User-Agent': `${NAME}/${VERSION}`,
    };
    if (this.protocolVersion) headers['MCP-Protocol-Version'] = this.protocolVersion;

    const ac = new AbortController();
    const timer = setTimeout(() => ac.abort(), timeoutMs);
    let resp;
    try {
      resp = await this.fetch(cfg.endpoint, {
        method: 'POST',
        headers,
        redirect: 'manual',
        signal: ac.signal,
        body: JSON.stringify({
          jsonrpc: '2.0',
          id: this.reqId++,
          method,
          params: params || {},
        }),
      });
    } catch (err) {
      if (err?.name === 'AbortError') {
        throw new Error('Remote MCP request timed out. Local SketchUp tools remain available.');
      }
      throw new Error('Remote MCP unreachable. Local SketchUp tools remain available.');
    } finally {
      clearTimeout(timer);
    }

    const code = resp.status;
    if (code >= 300 && code < 400) {
      throw new Error(`Remote MCP redirect blocked (HTTP ${code}).`);
    }
    if (!resp.ok) {
      let errDetail = null;
      try {
        const errJson = await resp.json();
        if (typeof errJson?.error === 'string') errDetail = errJson.error;
      } catch {}
      if (code === 401 || code === 403) {
        throw new Error(`Remote MCP authentication failed (HTTP ${code}): ${errDetail || 'API token is invalid or revoked.'}`);
      }
      if (code === 429) throw new Error('Remote MCP rate limit exceeded (HTTP 429). Please retry later.');
      if (code === 400 || code === 406) throw new Error(`Remote MCP protocol/bridge compatibility error (HTTP ${code}).`);
      if (code === 413) throw new Error('Remote MCP payload too large (HTTP 413). Split the request into smaller parts.');
      if (code >= 500 && code <= 599) throw new Error(`Remote MCP server unavailable (HTTP ${code}). Local SketchUp tools remain available.`);
      throw new Error(`Remote MCP HTTP error (${code}). Local SketchUp tools remain available.`);
    }

    const ct = resp.headers.get('content-type') || '';
    if (!ct.toLowerCase().includes('application/json')) {
      throw new Error('Remote MCP returned unsupported content type (expected application/json).');
    }
    const raw = await resp.text();
    requireCond(Buffer.byteLength(raw, 'utf8') <= 1048576, 'Remote MCP response exceeds 1 MiB.');
    const envelope = JSON.parse(raw);
    if (envelope?.error) {
      throw new Error(`Remote MCP error: ${envelope.error.message || 'Remote MCP returned an error.'}`);
    }
    requireCond(envelope && typeof envelope.result === 'object' && envelope.result !== null, 'Missing result in Remote MCP response.');
    return envelope.result;
  }

  async notifyInitialized(cfg, timeoutMs) {
    try {
      const headers = {
        'Content-Type': 'application/json',
        Accept: 'application/json, text/event-stream',
        Authorization: `Bearer ${cfg.token}`,
        'User-Agent': `${NAME}/${VERSION}`,
      };
      if (this.protocolVersion) headers['MCP-Protocol-Version'] = this.protocolVersion;
      const ac = new AbortController();
      const timer = setTimeout(() => ac.abort(), timeoutMs);
      try {
        await this.fetch(cfg.endpoint, {
          method: 'POST',
          headers,
          redirect: 'manual',
          signal: ac.signal,
          body: JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }),
        });
      } finally {
        clearTimeout(timer);
      }
    } catch {}
  }

  async initialize(cfg, clientProtocol, timeoutMs = 2500) {
    try {
      const res = await this.rpc(
        cfg,
        'initialize',
        { protocolVersion: clientProtocol, capabilities: {}, clientInfo: { name: NAME, version: VERSION } },
        timeoutMs
      );
      this.protocolVersion = typeof res.protocolVersion === 'string' && res.protocolVersion.trim()
        ? res.protocolVersion.trim()
        : clientProtocol;
      await this.notifyInitialized(cfg, Math.min(timeoutMs, 1500));
      return typeof res.instructions === 'string' && res.instructions.trim()
        ? res.instructions.trim()
        : STATIC_REMOTE_FALLBACK_INSTRUCTIONS;
    } catch {
      this.protocolVersion = null;
      return STATIC_REMOTE_FALLBACK_INSTRUCTIONS;
    }
  }

  // A cold worker can take several seconds to answer; an empty list here hides every planner from the AI.
  async fetchAllowedTools(cfg, { attempts = 2, timeoutMs = REMOTE_LIST_TIMEOUT_MS } = {}) {
    if (this.toolsCached) return this.toolsCache || [];
    for (let i = 0; i < attempts; i++) {
      const tools = await this.tryFetchTools(cfg, timeoutMs);
      if (tools) return tools;
    }
    this.listFailed = true;
    return [];
  }

  async tryFetchTools(cfg, timeoutMs) {
    try {
      const res = await this.rpc(cfg, 'tools/list', {}, timeoutMs);
      const rawTools = Array.isArray(res.tools) ? res.tools : [];
      const filtered = [];
      const seen = new Set();
      const policy = remoteToolPolicy(cfg);
      for (const item of rawTools) {
        if (filtered.length >= MAX_REMOTE_TOOLS) break;
        if (!item || typeof item !== 'object') continue;
        const name = item.name;
        if (typeof name !== 'string' || !name) continue;
        if (!isAllowedRemoteTool(name, policy)) continue;
        if (item.annotations?.readOnlyHint !== true) continue;
        if (seen.has(name)) continue;
        seen.add(name);
        filtered.push({ ...item, inputSchema: portableSchema(item.inputSchema) });
      }
      this.toolsCache = filtered;
      this.toolsCached = true;
      this.listFailed = false;
      return filtered;
    } catch {
      return null;
    }
  }
}

export const REMOTE_LIST_TIMEOUT_MS = 12000;
export const REMOTE_LIST_RETRY_MS = [15000, 30000, 60000, 120000];

// --- MCP STDIO Server ---

export function createStdioHandler({
  remoteClient = new RemoteClient(),
  localCaller = callLocalTool,
  configResolver = resolveRemoteConfig,
  notify = null,
  retryDelaysMs = REMOTE_LIST_RETRY_MS,
} = {}) {
  let protocol = null;
  let ready = false;
  let retrying = false;

  // When the planner list could not be fetched, keep trying in the background and tell the client to list again.
  async function retryRemoteList(cfg) {
    if (retrying || typeof notify !== 'function') return;
    retrying = true;
    try {
      for (const delay of retryDelaysMs) {
        await new Promise((r) => setTimeout(r, delay));
        const tools = await remoteClient.fetchAllowedTools(cfg, { attempts: 1 });
        if (remoteClient.toolsCached) {
          if (tools.length) notify({ jsonrpc: '2.0', method: 'notifications/tools/list_changed' });
          return;
        }
      }
    } finally {
      retrying = false;
    }
  }

  return async function handleMessage(msg) {
    if (!msg || typeof msg !== 'object' || msg.jsonrpc !== '2.0' || typeof msg.method !== 'string') {
      return { jsonrpc: '2.0', id: msg?.id ?? null, error: { code: -32600, message: 'Invalid request' } };
    }
    const hasId = Object.prototype.hasOwnProperty.call(msg, 'id');
    const id = msg.id;
    const method = msg.method;
    const params = msg.params && typeof msg.params === 'object' ? msg.params : {};

    if (!hasId) {
      if (method === 'notifications/initialized' && protocol) ready = true;
      return null;
    }

    try {
      if (method === 'initialize') {
        const requested = typeof params.protocolVersion === 'string' ? params.protocolVersion : '';
        protocol = PROTOCOLS.includes(requested) ? requested : PROTOCOLS[0];
        ready = false;
        remoteClient.reset();
        const initRes = {
          protocolVersion: protocol,
          capabilities: { tools: { listChanged: typeof notify === 'function' } },
          serverInfo: { name: NAME, version: VERSION },
          instructions: STATIC_REMOTE_FALLBACK_INSTRUCTIONS,
        };
        const cfg = configResolver();
        if (cfg) {
          const instructions = await remoteClient.initialize(cfg, protocol, 2500);
          if (instructions) initRes.instructions = instructions;
        }
        initRes.instructions = `${initRes.instructions}\n\n${LOCAL_MODELING_GUIDE}`;
        return { jsonrpc: '2.0', id, result: initRes };
      }

      if (method === 'ping') return { jsonrpc: '2.0', id, result: {} };
      if (!ready) return { jsonrpc: '2.0', id, error: { code: -32600, message: 'Complete initialization first.' } };

      if (method === 'tools/list') {
        const localTools = buildCatalog();
        const cfg = configResolver();
        if (!cfg) return { jsonrpc: '2.0', id, result: { tools: localTools } };
        const remoteTools = await remoteClient.fetchAllowedTools(cfg);
        if (remoteClient.listFailed) retryRemoteList(cfg);
        return { jsonrpc: '2.0', id, result: { tools: [...localTools, ...remoteTools] } };
      }

      if (method === 'tools/call') {
        const tool = typeof params.name === 'string' ? params.name : '';
        const args = 'arguments' in params ? params.arguments : {};
        if (!args || typeof args !== 'object' || Array.isArray(args)) {
          return { jsonrpc: '2.0', id, error: { code: -32602, message: 'arguments must be an object' } };
        }
        if (KNOWN_TOOLS.includes(tool)) {
          try {
            const values = await localCaller(tool, args);
            const result = {
              content: [{ type: 'text', text: JSON.stringify(values) }, ...(tool === 'cover_doors' ? coverPictures(values) : [])],
              isError: false,
            };
            if (protocol === '2025-06-18' || protocol === '2025-11-25') result.structuredContent = values;
            return { jsonrpc: '2.0', id, result };
          } catch (err) {
            return {
              jsonrpc: '2.0',
              id,
              result: { isError: true, content: [{ type: 'text', text: err?.message || String(err) }] },
            };
          }
        }
        const cfg = configResolver();
        if (cfg && isAllowedRemoteTool(tool, remoteToolPolicy(cfg)) && (await remoteClient.isAdvertised(cfg, tool))) {
          try {
            rejectLocalSecrets(args);
            if (!remoteClient.protocolVersion) remoteClient.protocolVersion = protocol;
            const remoteRes = await remoteClient.rpc(cfg, 'tools/call', { name: tool, arguments: args }, 15000);
            const content = remoteRes.content ?? [{ type: 'text', text: JSON.stringify(remoteRes) }];
            if (tool === 'remote_status' && Array.isArray(content)) {
              const n = (remoteClient.toolsCache || []).length;
              content.push({ type: 'text', text: `gateway_remote_tools: ${n} remote tools listed to this AI app${n ? '' : ' (none: ask the AI app to reload its MCP tools)'}` });
            }
            const outRes = {
              content,
              isError: remoteRes.isError === true,
            };
            if (remoteRes.structuredContent != null && (protocol === '2025-06-18' || protocol === '2025-11-25')) {
              outRes.structuredContent = remoteRes.structuredContent;
            }
            return { jsonrpc: '2.0', id, result: outRes };
          } catch (err) {
            return {
              jsonrpc: '2.0',
              id,
              result: { isError: true, content: [{ type: 'text', text: err?.message || String(err) }] },
            };
          }
        }
        return { jsonrpc: '2.0', id, error: { code: -32602, message: 'Tool not found' } };
      }

      return { jsonrpc: '2.0', id, error: { code: -32601, message: 'Method not found' } };
    } catch {
      return { jsonrpc: '2.0', id, error: { code: -32603, message: 'Request failed.' } };
    }
  };
}

export async function serveStdio() {
  const handle = createStdioHandler({ notify: (msg) => process.stdout.write(JSON.stringify(msg) + '\n') });
  const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of rl) {
    if (!line.trim()) continue;
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Parse error' } }) + '\n');
      continue;
    }
    const reply = await handle(msg);
    if (reply) process.stdout.write(JSON.stringify(reply) + '\n');
  }
}

// --- CLI Commands ---

async function testRemoteConnection() {
  const cfg = resolveRemoteConfig();
  if (!cfg) {
    console.log('[INFO] REMOTE   /  Offline mode (no API Token configured; 16 local tools).');
    return;
  }
  const uri = new URL(cfg.endpoint);
  console.log(`Remote host     ${uri.hostname} (${cfg.source})`);
  console.log(`API Token       ${maskTokenHint(cfg.token)}`);
  const client = new RemoteClient();
  try {
    await client.initialize(cfg, PROTOCOLS[0], 2500);
    const res = await client.rpc(cfg, 'tools/call', { name: 'remote_status', arguments: {} }, 5000);
    let summary = 'Connected';
    const text = res?.content?.[0]?.text;
    if (typeof text === 'string' && text.trim()) {
      summary = text.replace(/[\r\n]+/g, ' ').trim();
      if (summary.length > 180) summary = summary.slice(0, 177) + '...';
    }
    if (res?.isError === true) {
      console.log(`[WARN] REMOTE   /  ${summary}`);
    } else {
      console.log(`[OK] REMOTE     /  ${summary}`);
    }
  } catch (err) {
    console.log(`[WARN] REMOTE   /  ${err?.message || String(err)}`);
  }
}

async function readTokenFromStdin() {
  if (!process.stdin.isTTY) {
    const chunks = [];
    for await (const c of process.stdin) chunks.push(c);
    return Buffer.concat(chunks).toString('utf8').split(/\r?\n/)[0].trim();
  }
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  return await new Promise((resolve) => {
    rl.question('Enter API Token for Remote MCP: ', (ans) => {
      rl.close();
      resolve(ans.trim());
    });
  });
}

async function setTokenFlow(rawToken) {
  const token = (rawToken || '').trim();
  requireCond(token.length > 0 && !/[\x00-\x1f]/.test(token), 'API token must be non-empty and contain no control characters.');
  const existing = readRemoteConfigFile();
  const endpoint = typeof existing?.endpoint === 'string' && existing.endpoint.trim() ? existing.endpoint.trim() : DEFAULT_REMOTE_URL;
  const uri = validateRemoteUrl(endpoint);
  const approvedCustom = !isDefaultRemoteHost(uri) && existing?.approved_custom_host === true;
  if (!isDefaultRemoteHost(uri) && !approvedCustom) {
    throw new Error(`Custom remote host '${uri.hostname}' is not approved. Run --remote-url with --allow-custom-host first.`);
  }
  const { file } = getRemoteConfigPaths();
  if (process.platform === 'win32') {
    const encrypted = protectTokenDpapi(token);
    saveRemoteConfigFile({ endpoint: uri.toString(), tokenDpapi: encrypted, approvedCustomHost: approvedCustom });
    console.log(`[OK] TOKEN      /  Encrypted with DPAPI and saved at ${file}`);
  } else {
    saveRemoteConfigFile({ endpoint: uri.toString(), tokenPlain: token, approvedCustomHost: approvedCustom });
    console.log(`[OK] TOKEN      /  Saved (0600) at ${file}`);
  }
  await testRemoteConnection();
  console.log('[NOTE] Restart your AI client (Antigravity / ChatGPT / Claude / Cursor) to refresh the MCP tool list.');
}

async function runStdioSelfTest(live) {
  const handle = createStdioHandler();
  const init = await handle({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: { protocolVersion: PROTOCOLS[0], capabilities: {}, clientInfo: { name: 'self-test', version: '1.0' } },
  });
  requireCond(init?.result?.serverInfo?.name === NAME, 'Invalid initialize response.');
  await handle({ jsonrpc: '2.0', method: 'notifications/initialized' });
  const listed = await handle({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
  const names = (listed?.result?.tools || []).map((t) => t.name);
  for (const k of KNOWN_TOOLS) requireCond(names.includes(k), `Missing local tool: ${k}`);
  const remoteCount = names.length - KNOWN_TOOLS.length;
  console.log(
    `[OK] MCP STDIO  /  ${KNOWN_TOOLS.length} local${remoteCount > 0 ? ` + ${remoteCount} remote = ${names.length}` : ''} tools (Node.js ${process.version})`
  );
  if (live) {
    const info = await handle({ jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'model_info', arguments: {} } });
    if (info?.result?.isError) {
      console.log(`[INFO] SKETCHUP /  ${info.result.content?.[0]?.text || 'Not connected'}`);
      return 2;
    }
    const parsed = JSON.parse(info.result.content[0].text);
    console.log(`[OK] SKETCHUP   /  v${parsed.version} | extension v${parsed.bridge_extension_version} | title="${parsed.title || 'Untitled'}"`);
  }
  return 0;
}

function getInstalledNodePaths() {
  const { dir } = getRemoteConfigPaths();
  const nodeRoot = path.join(dir, 'node');
  return {
    root: nodeRoot,
    binDir: path.join(nodeRoot, 'bin'),
    libDir: path.join(nodeRoot, 'lib'),
    binFile: path.join(nodeRoot, 'bin', 'ai-sketch-bridge.mjs'),
    libFile: path.join(nodeRoot, 'lib', 'gateway.mjs'),
  };
}

function upsertJsonMcpConfig(configPath, remove, binFile) {
  const dir = path.dirname(configPath);
  if (!fs.existsSync(dir)) {
    if (remove) return false;
    return false;
  }
  let data = {};
  if (fs.existsSync(configPath)) {
    try {
      data = JSON.parse(fs.readFileSync(configPath, 'utf8'));
    } catch {
      return false;
    }
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) data = {};
  if (!data.mcpServers || typeof data.mcpServers !== 'object') data.mcpServers = {};
  if (remove) {
    if (!Object.prototype.hasOwnProperty.call(data.mcpServers, NAME)) return false;
    delete data.mcpServers[NAME];
  } else {
    data.mcpServers[NAME] = {
      command: process.execPath,
      args: [binFile],
    };
  }
  fs.writeFileSync(configPath, JSON.stringify(data, null, 2) + '\n', 'utf8');
  return true;
}

export function stripCodexMcpSections(existing) {
  const markerStart = '# BEGIN AI-SKETCH-BRIDGE';
  const markerEnd = '# END AI-SKETCH-BRIDGE';
  const markerRe = new RegExp(`\\r?\\n?${markerStart}[\\s\\S]*?${markerEnd}\\r?\\n?`, 'g');
  let text = String(existing || '').replace(markerRe, '\n');
  // Also strip any legacy [mcp_servers.ai-sketch-bridge] or [mcp_servers."ai-sketch-bridge"] sections
  // (e.g. written by older Bridge-Setup.exe without BEGIN/END markers) to prevent TOML duplicate key errors.
  const lines = text.split(/\r?\n/);
  const out = [];
  let skipping = false;
  const targetHeader = new RegExp(`^\\s*\\[mcp_servers\\.(?:"${NAME}"|'${NAME}'|${NAME})\\]\\s*(?:#.*)?$`);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (targetHeader.test(line)) {
      if (out.length > 0 && /^\s*#\s*AI\s+Sketch\s+Bridge/i.test(out[out.length - 1])) {
        out.pop();
      }
      skipping = true;
      continue;
    }
    if (skipping) {
      if (/^\s*\[/.test(line)) {
        skipping = false;
      } else {
        continue;
      }
    }
    out.push(line);
  }
  return out.join('\n').replace(/\n{3,}/g, '\n\n').trimEnd();
}

function upsertCodexToml(configPath, remove, binFile) {
  const dir = path.dirname(configPath);
  if (!fs.existsSync(dir)) {
    return false;
  }
  const existing = fs.existsSync(configPath) ? fs.readFileSync(configPath, 'utf8') : '';
  const markerStart = '# BEGIN AI-SKETCH-BRIDGE';
  const markerEnd = '# END AI-SKETCH-BRIDGE';
  let cleaned = stripCodexMcpSections(existing);
  if (!remove) {
    const escapedCmd = process.execPath.replace(/\\/g, '\\\\');
    const escaped = binFile.replace(/\\/g, '\\\\');
    const block = [
      markerStart,
      `[mcp_servers.${NAME}]`,
      `command = "${escapedCmd}"`,
      `args = ["${escaped}"]`,
      markerEnd,
    ].join('\n');
    cleaned = cleaned ? `${cleaned}\n\n${block}\n` : `${block}\n`;
  } else if (cleaned) {
    cleaned += '\n';
  }
  fs.writeFileSync(configPath, cleaned, 'utf8');
  return true;
}

export async function runInstallFlow(remove = false) {
  const home = getHomeDir();
  const dest = getInstalledNodePaths();
  if (!remove) {
    const thisLib = fileURLToPath(import.meta.url);
    const srcNodeDir = path.resolve(path.dirname(thisLib), '..');
    const srcBin = path.join(srcNodeDir, 'bin', 'ai-sketch-bridge.mjs');
    const srcLib = path.join(srcNodeDir, 'lib', 'gateway.mjs');
    requireCond(fs.existsSync(srcBin) && fs.existsSync(srcLib), 'Missing node gateway source files.');
    fs.mkdirSync(dest.binDir, { recursive: true });
    fs.mkdirSync(dest.libDir, { recursive: true });
    if (path.resolve(srcBin) !== path.resolve(dest.binFile)) fs.copyFileSync(srcBin, dest.binFile);
    if (path.resolve(srcLib) !== path.resolve(dest.libFile)) fs.copyFileSync(srcLib, dest.libFile);
    console.log(`[OK] NODE MCP   /  Installed zero-exe gateway at ${dest.binFile}`);
  }

  const agyPath = path.join(home, '.gemini', 'antigravity', 'mcp_config.json');
  try {
    if (upsertJsonMcpConfig(agyPath, remove, dest.binFile)) {
      console.log(`[OK] ANTIGRAVITY/  ${remove ? 'Removed from' : 'Registered in'} ${agyPath}`);
    }
  } catch (err) {
    console.log(`[WARN] ANTIGRAVITY/  Skipped (${err?.code || err?.message || 'permission denied'}).`);
  }

  const codexPath = path.join(home, '.codex', 'config.toml');
  try {
    if (upsertCodexToml(codexPath, remove, dest.binFile)) {
      console.log(`[OK] CHATGPT    /  ${remove ? 'Removed from' : 'Registered in'} ${codexPath}`);
    }
  } catch (err) {
    console.log(`[WARN] CHATGPT  /  Skipped ${codexPath} (${err?.code || err?.message || 'permission denied'}).`);
  }

  const claudeDir = process.platform === 'win32'
    ? path.join(process.env.APPDATA || path.join(home, 'AppData', 'Roaming'), 'Claude')
    : path.join(home, 'Library', 'Application Support', 'Claude');
  const claudePath = path.join(claudeDir, 'claude_desktop_config.json');
  try {
    if (upsertJsonMcpConfig(claudePath, remove, dest.binFile)) {
      console.log(`[OK] CLAUDE     /  ${remove ? 'Removed from' : 'Registered in'} ${claudePath}`);
    }
  } catch (err) {
    console.log(`[WARN] CLAUDE   /  Skipped (${err?.code || err?.message || 'permission denied'}).`);
  }

  if (remove) {
    try {
      if (fs.existsSync(dest.root)) fs.rmSync(dest.root, { recursive: true, force: true });
    } catch {}
    console.log('[OK] REMOVED    /  AI Sketch Bridge Node.js gateway removed.');
    return 0;
  }

  if (!resolveRemoteConfig() && process.stdin.isTTY) {
    const token = await readTokenFromStdin();
    if (token) {
      await setTokenFlow(token);
    } else {
      console.log('[INFO] REMOTE   /  Skipped API Token. Running in Offline mode (16 local tools).');
    }
  } else {
    await testRemoteConnection();
  }
  return await runStdioSelfTest(true);
}

async function readPlanArguments() {
  if (process.env.ASB_IN_FILE) return fs.readFileSync(process.env.ASB_IN_FILE, 'utf8');
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  return Buffer.concat(chunks).toString('utf8');
}

// Never throws: the plugin shows the error to the user.
export async function planOnce(tool, text, { client = new RemoteClient(), cfg } = {}) {
  try {
    if (cfg === undefined) cfg = resolveRemoteConfig();
    if (!cfg) throw new Error('No API token yet. Enter it in Extensions > AI Sketch Bridge > AI Connection.');
    const args = JSON.parse(text || '{}');
    rejectLocalSecrets(args);
    const res = await client.rpc(cfg, 'tools/call', { name: tool, arguments: args }, 20000);
    const said = (res.content || []).find((c) => c.type === 'text')?.text || '';
    if (res.isError === true) {
      throw new Error(said || 'The planning server refused the request.');
    }
    return { ok: true, result: res.structuredContent ?? JSON.parse(said) };
  } catch (e) {
    const said = String(e?.message || e);
    const missing = /unknown tool|tool .*not found/i.test(said);
    return { ok: false, error: missing ? `The planning server does not offer ${tool} yet: it has to be updated.` : said.slice(0, 1500) };
  }
}

export async function main(args) {
  if (!args || args.length === 0) {
    await serveStdio();
    return 0;
  }
  const cmd = args[0];
  switch (cmd) {
    case '--install':
      requireCond(args.length === 1, 'Invalid arguments.');
      return await runInstallFlow(false);
    case '--remove':
      requireCond(args.length === 1, 'Invalid arguments.');
      return await runInstallFlow(true);
    case '--version':
    case '-v':
      console.log(`${NAME} ${VERSION} (Node.js ${process.version})`);
      return 0;
    case '--token-hint': {
      requireCond(args.length === 1, 'Invalid arguments.');
      const cfg = resolveRemoteConfig();
      if (!cfg) console.log('(not set)');
      else console.log(`${maskTokenHint(cfg.token)} (${cfg.source})`);
      return 0;
    }
    case '--set-token': {
      requireCond(args.length === 1, 'Invalid arguments.');
      const token = await readTokenFromStdin();
      await setTokenFlow(token);
      return 0;
    }
    case '--clear-token': {
      requireCond(args.length === 1, 'Invalid arguments.');
      const { file } = getRemoteConfigPaths();
      removeOwnFile(file);
      console.log('[OK] TOKEN      /  Cleared API Token. Bridge switched to Offline mode (16 local tools).');
      return 0;
    }
    case '--remote-url': {
      requireCond(args.length === 2 || args.length === 3, 'Usage: --remote-url <https://...> [--allow-custom-host]');
      const allowCustom = args.length === 3;
      if (allowCustom) requireCond(args[2] === '--allow-custom-host', `Unknown option: ${args[2]}`);
      const uri = validateRemoteUrl(args[1]);
      console.log(`Remote host     ${uri.hostname}`);
      if (!isDefaultRemoteHost(uri) && !allowCustom) {
        throw new Error(`Custom remote host '${uri.hostname}' requires --allow-custom-host.`);
      }
      const existing = readRemoteConfigFile();
      saveRemoteConfigFile({
        endpoint: uri.toString(),
        tokenDpapi: existing?.token_dpapi,
        tokenPlain: existing?.token,
        approvedCustomHost: !isDefaultRemoteHost(uri) && allowCustom,
      });
      console.log(`[OK] REMOTE URL /  ${uri.toString()}`);
      return 0;
    }
    case '--plan': {
      // For the plugin itself: one planning call, arguments on stdin (or in --in-file), one line of JSON on stdout.
      requireCond(args.length === 2 && /^plan_[a-z][a-z0-9_]{1,58}$/.test(args[1]), 'Usage: --plan <plan_...>');
      console.log(JSON.stringify(await planOnce(args[1], await readPlanArguments())));
      return 0;
    }
    case '--test-stdio':
      requireCond(args.length === 1, 'Invalid arguments.');
      return await runStdioSelfTest(false);
    case '--check':
      requireCond(args.length === 1, 'Invalid arguments.');
      await runStdioSelfTest(true);
      await testRemoteConnection();
      return 0;
    default:
      throw new Error(`Unknown option: ${cmd}`);
  }
}
