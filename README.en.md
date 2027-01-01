# AI Sketch Bridge — SketchUp MCP Server by kthtuan

[![Latest release](https://img.shields.io/github/v/release/kthtuan/MCP_Sketchup?label=release)](https://github.com/kthtuan/MCP_Sketchup/releases/latest)
[![Release asset downloads](https://img.shields.io/github/downloads/kthtuan/MCP_Sketchup/total?label=downloads)](https://github.com/kthtuan/MCP_Sketchup/releases)
[![CI](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml)

[Tiếng Việt](README.md) · **English**

**[Download](https://github.com/kthtuan/MCP_Sketchup/releases/latest)** · [Wiki](https://github.com/kthtuan/MCP_Sketchup/wiki/Home-EN) · [Report an issue](https://github.com/kthtuan/MCP_Sketchup/issues/new)

**AI Sketch Bridge** is an MCP server and extension for **SketchUp Desktop**, developed by [kthtuan](https://github.com/kthtuan) in the official [kthtuan/MCP_Sketchup](https://github.com/kthtuan/MCP_Sketchup) repository. It connects SketchUp to AI apps through the **Model Context Protocol (MCP)** to read DXF drawings, create 3D models and inspect geometry in the model you have open. By default you approve each change in SketchUp.

The installer supports MCP configuration for Codex, Claude Desktop and Antigravity. Two toolbar panels also work directly in SketchUp without an AI app: the door library and section hatching. Website: [KTS Data](https://ktsdata.com).

The **Doors and Windows** and **AI Connection** windows are in Vietnamese. This guide gives the Vietnamese label next to its meaning.

## Install on Windows

Run SketchUp Desktop and the AI app on the **same computer, under the same Windows account**. The installer uses Node.js and can download it if it is missing. The ZIP package does not need Python.

| File in Assets | When you need it |
| --- | --- |
| `AI_Sketch_Bridge_*.zip` | First install, or updating both the extension and the MCP server. Includes the `.rbz`. |
| `AI_Sketch_Bridge_*.rbz` | Installing or updating only the SketchUp extension. |
| `ai-sketch-bridge-*.tgz` | Setting up the MCP server yourself with Node.js. |

The **Source code (zip)** package is for developers.

1. **Prepare the AI app.** Open Codex, Claude Desktop or Antigravity at least once so that it creates its configuration folder.
2. **Extract the whole ZIP.**
3. **Install the extension.** In SketchUp, open **Extension Manager → Install Extension** and choose the `.rbz`.
4. **Start the bridge.** Open a blank model and choose **Extensions → AI Sketch Bridge → Start bridge**. Start it in one SketchUp window only.
5. **Register the MCP server.** Run `Cai-MCP.cmd`, next to the `node` folder. If it asks for a Remote MCP token, press **Enter** to skip.
6. **Restart the AI app**, check that `ai-sketch-bridge` is in its list of MCP servers, and start a new chat.

On macOS, see [Installation](https://github.com/kthtuan/MCP_Sketchup/wiki/Installation#macos).

## Try the connection

Start with a read-only request.

> Use AI Sketch Bridge to call `model_info`. Report the model name, SketchUp version, extension version and number of selected objects. Do not change the model.

If the details match, build a test block in a blank file.

> Use `create_boxes` to make a group named "Test tabletop", 1200 × 600 × 30 mm in X × Y × Z, with its lower corner at (0, 0, 720) mm. Then measure its size and top level with `inspect_entities`.

Choose **Yes** in SketchUp. The top must be at **750 mm**. Use **Edit → Undo** to remove the block.

## Toolbar

| Button | What it does |
| --- | --- |
| ![](ai_sketch_bridge/ui/icons/connect_24.png) **AI Connection** | Registers the MCP server with AI apps, stores or clears the server token, and shows whether the bridge is running. |
| ![](ai_sketch_bridge/ui/icons/tags_24.png) **Load Tag Template** | Loads the built-in IFC4 tags (for a house, compact, or with every element class) or your office template (`.xlsx`, `.csv`, `.json`) and creates missing `m_*` materials. Tags are named `A-DOOR`, as in the US National CAD Standard, or `A. DOOR`; the same window turns one into the other. The building tools look for `A-DOOR`, so switch to dots when the model is done. |
| ![](ai_sketch_bridge/ui/icons/hatch_24.png) **Section Hatch** | Sets the hatch pattern, scale and colours of each material in section cuts. |
| ![](ai_sketch_bridge/ui/icons/doors_24.png) **Doors and Windows** | Places a door or window in a wall opening, or changes one that is already there. Type the distance to the end of the wall, and turn the door with the arrow keys before you click. Built-in types need a server token; your own `.skp` doors do not. |
| ![](ai_sketch_bridge/ui/icons/start_24.png) **Start bridge** | Lets AI apps reach this SketchUp window. |
| ![](ai_sketch_bridge/ui/icons/stop_24.png) **Stop bridge** | Disconnects AI apps and turns auto-approve off. |
| ![](ai_sketch_bridge/ui/icons/reload_24.png) **Reload bridge** | Restarts the connection when the AI gets no answer. |
| ![](ai_sketch_bridge/ui/icons/auto_24.png) **Auto-approve AI edits** | Runs edits without asking for 30 minutes, 2 hours or 8 hours, in the open file only. Solid Boolean, and deleting anything the current run did not make or that has changed since, still ask. |

Chat with the AI in ChatGPT, Claude, Antigravity or another MCP app. Since version 1.8.5 there is no chat window inside SketchUp.

When you work on a real project, save a copy and keep the confirmation for each edit.

## Main features

- **DXF to walls.** `read_drawing` reads ASCII DXF and DWG files up to 64 MB (with AutoCAD on the computer a DWG keeps its texts and dimensions; without it they are lost) and returns a draft of straight walls, doors, windows, columns and room names. You check the draft, then `create_walls` builds the walls and columns in one step. A file with several floor plans is listed plan by plan, with the storey each one seems to be and the position that lays the floors over one another. It does not read PDF or binary DXF. [Guide](https://github.com/kthtuan/MCP_Sketchup/wiki/DXF-to-model)
- **Door library.** Wood, aluminium, glass and steel doors, windows, arched and round openings, glass blocks, breeze blocks and decorative fins, sized to the wall opening. You can also load your own `.skp` doors: a file with many doors is split, and each becomes a sample, kept as drawn or rebuilt from the closest type in the library, by the plugin or by your AI app. [Guide](https://github.com/kthtuan/MCP_Sketchup/wiki/Door-library)
- **Your own furniture library.** Choose a folder of `.skp` files in **Object Library…**. The AI finds a piece by kind, size and picture, stands it against the wall you name on the finished floor, and warns when it blocks a door or window. Files are only read.
- **Hatched sections.** Real cut faces with a hatch for each material, for scenes and LayOut. Set LayOut viewports to **Hybrid** or **Raster**; Vector loses the hatch. [Guide](https://github.com/kthtuan/MCP_Sketchup/wiki/Sections-and-hatching)
- **Model checks.** `check_model` finds open solids, missing tags, open joints and differences from the plan that was built. `check_clashes` finds parts that run into each other.
- **Project record.** `save_project` keeps dimensions, assumptions, your answers and progress inside the `.skp`, so another chat can continue with `read_project`. [Guide](https://github.com/kthtuan/MCP_Sketchup/wiki/Safety-and-project-record)

## MCP tools

The extension has **40 local tools** in the [Node.js server](node/lib/gateway.mjs). What each one does: [MCP tools](https://github.com/kthtuan/MCP_Sketchup/wiki/MCP-tools).

| Task | Tools |
| --- | --- |
| Model information | `model_info`, `list_materials`, `list_extensions` |
| Find, select, measure, capture views | `list_entities`, `select_entities`, `inspect_entities`, `capture_view` |
| Read drawings and check the model | `read_drawing`, `check_clashes`, `check_model` |
| Sections and LayOut | `create_scene_set`, `create_build_scenes`, `annotate_plans`, `create_section`, `update_section`, `create_key_board` |
| Build | `create_walls`, `create_finishes`, `create_boxes`, `create_extrusions`, `extrude_svg`, `create_curves`, `create_mesh`, `follow_me` |
| Edit | `edit_openings`, `place_doors`, `fit_to_part`, `boolean_solid`, `transform_entities`, `clone_entities`, `delete_entities` |
| Organise the model | `hide_seams`, `group_entities`, `apply_materials`, `place_component`, `place_entourage`, `setup_tags` |
| Project record and images | `save_project`, `read_project`, `crop_image` |
| Furniture and fixtures from your own library | `find_objects`, `place_objects` |
| Company door samples | `cover_doors` |
| 2D plan shared with AI | `read_plan2d`, `edit_plan2d` |
| Ruby scripts (off by default) | `run_ruby` |

`run_ruby` runs with all of your own permissions, and SketchUp cannot isolate it. Approve only code you understand. If you have allowed it, scripts run without asking for the first 30 minutes of **Auto-approve**.

## Server token and project data

Local tools need no token, except `place_doors` with a built-in door type. The built-in door types and the `plan_*` planning tools run on a server and need a token and an internet connection. Paste the token in **AI Connection**, then restart the AI app.

- DXF files and your own `.skp` doors are read on your computer. Pictures of doors reach your AI app only when you ask it to look at them.
- The door server receives the door type, opening size and settings, not the model.
- Your AI app may send tool results, model information and captured views to its provider. Check that you may share client data before you use it.
- Do not post tokens, API keys, personal configuration files or confidential drawings in Issues.

## Update

Choose **Extensions → AI Sketch Bridge → Check for updates…**, install the new `.rbz` in **Extension Manager**, then **quit every SketchUp window and open SketchUp again**. Click **Start bridge**. Since version 1.8.2 this also updates the MCP server that `Cai-MCP.cmd` installed. When SketchUp says it was updated, restart the AI app.

If something does not work, see [Troubleshooting](https://github.com/kthtuan/MCP_Sketchup/wiki/Troubleshooting).

<details>
<summary><strong>Development, tests and packaging</strong></summary>

The [Ruby extension](ai_sketch_bridge/main.rb) runs commands in SketchUp, and the [Node.js gateway](node/lib/gateway.mjs) serves the MCP tools. From the repository root, in Git Bash, macOS or Linux, with Node.js, Ruby and Python installed:

```shell
npm test
node node/bin/ai-sketch-bridge.mjs --test-stdio
for f in tests/test_*.rb; do ruby "$f" || break; done
python package.py
```

[package.py](package.py) writes the RBZ and ZIP to `dist/`. Before signing a release, follow the [release checklist](docs/release-checklist.md) (in Vietnamese).

</details>
