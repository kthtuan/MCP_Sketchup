# MCP_Sketchup

Enable your AI agent to think like a senior artist—handling both illustration and the configuration of rendering parameters.

## AI Sketch Bridge 1.6.0

Dành cho SketchUp Desktop và MCP client chạy trên cùng máy, cùng tài khoản hệ điều hành. Có **26 công cụ cục bộ**. Mọi lệnh ghi đều hỏi xác nhận trong SketchUp và hoàn tác được bằng một lần Undo. Muốn khỏi bấm Yes liên tục, bật **Extensions → AI Sketch Bridge → Auto-approve AI edits (30 min)** hoặc nút dấu tích trên thanh công cụ: các lệnh ghi chạy luôn trong 30 phút (tự tắt khi mở/tạo file khác hoặc dừng bridge), riêng `delete_entities` và `boolean_solid` vẫn hỏi. Thanh công cụ còn có nút **Start**, **Stop** và **Reload**: nút mờ đi cho biết bridge đang chạy hay đang dừng; bấm Reload để nối lại khi AI không nhận được trả lời.
- **Cập nhật**: menu **Extensions → AI Sketch Bridge → Check for updates...** hỏi GitHub bản phát hành mới nhất; mỗi ngày tự kiểm một lần khi mở SketchUp (tắt bằng mục **Check for updates daily**). Có bản mới thì báo và mở trang tải bản ký, không tự cài. Cài bản mới qua Extension Manager rồi **tắt hẳn SketchUp và mở lại**: bản cũ vẫn chạy trong bộ nhớ cho tới lúc đó, và plugin sẽ nhắc điều này ngay sau khi cài đè.
- **Đọc & soi (7)**: `model_info`, `list_materials`, `list_entities`, `inspect_entities`, `capture_view`, `list_extensions`, `select_entities`.
- **Đọc bản vẽ (1)**: `read_drawing` đọc file DXF trên máy (chỉ đọc, không gửi file lên máy chủ). Xem mục [Đọc bản vẽ DXF](#đọc-bản-vẽ-dxf).
- **Kiểm tra (2)**: `check_clashes` (va chạm giữa các khối), `check_model` (khối hở, mặt ngược, chưa gắn tag, cạnh thừa). Cả hai chỉ đọc.
- **Mặt cắt & hồ sơ (3)**: `create_section`, `update_section`, `create_key_board`. Xem mục [Mặt cắt và bảng KEY](#mặt-cắt-và-bảng-key).
- **Dựng hình (5)**: `create_boxes`, `create_extrusions`, `create_mesh`, `create_curves`, `follow_me`.
- **Solid, tổ chức & thư viện (8)**: `boolean_solid`, `apply_materials`, `group_entities`, `transform_entities`, `clone_entities`, `delete_entities`, `place_component`, `setup_tags`.
- **Bộ tag mẫu**: preset `ifc_bim` / `ifc_compact` theo IFC4, hoặc nạp template riêng của công ty. Xem mục [Bộ tag mẫu](#bộ-tag-mẫu).
- **Chế độ Offline (mặc định)**: khi chưa có API Token, bridge chỉ chạy 26 công cụ cục bộ và không mở kết nối mạng.
- **Remote MCP (tùy chọn)**: nhập API Token qua `Cai-MCP.cmd`, menu **Extensions → AI Sketch Bridge → Remote MCP settings...** hoặc `Bridge.exe --set-token`. Token được mã hóa bằng Windows DPAPI và lưu tại `%LOCALAPPDATA%\AI-Sketch-Bridge\remote.json`.
  - Chỉ chuyển tiếp các công cụ chỉ đọc mà máy chủ công bố với `readOnlyHint: true`: `remote_status`, `plan_box`, `plan_hip_roof`, `plan_opening`, `plan_molding`, `plan_stair`, `plan_lathe`, `plan_loft`, `check_assembly`. Với host mặc định, nhận thêm công cụ `plan_*` mới; tối đa 32 công cụ remote.
  - Không bao giờ gửi `model_token` hay thông tin phiên cục bộ. Mất mạng thì tự quay về 26 công cụ cục bộ.
  - Sau khi đặt hoặc xóa token, khởi động lại AI client để nạp lại danh sách công cụ.
  - CLI trên Windows (`Bridge.exe`): `--set-token`, `--clear-token`, `--remote-url <https://...> [--allow-custom-host]`, `--check`, `--test-stdio`. Với `sketchup_mcp_bridge.py`, dùng biến môi trường `AI_SKETCH_REMOTE_TOKEN` và `AI_SKETCH_REMOTE_URL` (bắt buộc `https://`).

## Mặt cắt và bảng KEY

Section Fill gốc của SketchUp chỉ tô một màu. Bộ công cụ này dựng mặt cắt thật để hồ sơ LayOut có hatch theo vật liệu.

- **Chuẩn bị**: mỗi vật liệu nằm trong một group gắn tag `m_*` (ví dụ `m_brick#1`), group này nằm trong group cấu kiện (`A-WALL`) và group tầng (`LVL-01`). Vật liệu hatch đặt tên trùng tag, lấy từ template văn phòng. `setup_tags` với `materials: true` tạo vật liệu cho các tag `m_*` còn thiếu: ưu tiên file `<tag>.skm`, rồi ảnh `<tag>.jpg/.png` trong thư mục vật liệu, cuối cùng là màu của tag. Vật liệu đã có trong template không bị đổi.
- **`check_model`**: chạy trước để tìm khối hở (không dựng được mặt cắt), mặt quay ngược, khối chưa gắn tag và cạnh thừa trên mặt phẳng.
- **`create_section`**: `kind: "plan"` cắt ngang ở `elevation_mm + cut_height_mm` (mặc định 1200) và nhìn xuống; `kind: "section"` cắt đứng theo `line_mm` (hai điểm trên mặt bằng), nhìn sang trái hoặc phải. Mỗi lần tạo một section plane, một scene cùng tên và mặt cắt tô theo vật liệu của từng tag `m_*`, đặt trên tag `SF-<tên>` chỉ hiện trong scene đó. Một lần Undo.
- **`update_section`**: sau khi sửa mô hình, dựng lại mặt cắt của một section (theo tên hoặc id), xóa sạch mặt cắt cũ. Dùng được cả với section plane vẽ tay.
- **`create_key_board`**: dựng bảng KEY gồm ô mẫu và tên cho mỗi tag `m_*`, `face_*`, `edge_*` đang dùng, đặt cạnh mô hình. Chạy lại thì bảng được thay tại chỗ, không trùng lặp.
- Plugin không tự vẽ mẫu hatch: hatch lấy từ vật liệu trong template của bạn.

## Đọc bản vẽ DXF

`read_drawing` giúp AI lấy kích thước từ bản vẽ CAD thay vì đoán qua ảnh. Công cụ chỉ đọc, chạy trong SketchUp trên máy bạn và không sửa file gốc. Lưu ý: số liệu AI đọc được vẫn đi tới nhà cung cấp AI mà bạn đang dùng.

- **Định dạng**: DXF dạng ASCII (mọi phiên bản AutoCAD, có tiếng Việt UTF-8 và Windows-1258). DWG phải lưu sang DXF trước. PDF chưa hỗ trợ.
- **`mode: "summary"`**: đơn vị, phạm vi bản vẽ, danh sách layer kèm số đối tượng, block kèm kích thước, chữ và thuộc tính block (tên bản vẽ, cao độ, số trục) kèm vị trí.
- **`mode: "extract"`**: lấy đường, polyline, đường tròn, cung, chữ, đường kích thước (`value_mm` là số đo thật), block (khung bao `bbox_mm`, thuộc tính) và hatch trong một vùng `region`, lọc theo `layers` và `types`, đổi về mm và tính từ gốc `origin_mm` (nên chọn giao hai trục). `expand_blocks` lấy hình bên trong block, ví dụ block lưới trục.
- **Không tự hiểu layer**: mỗi văn phòng đặt tên layer khác nhau, nên AI phải hỏi bạn layer nào là tường, cửa, trục khi tên chưa rõ.
- **Quy trình nên dùng**: `summary` → `extract` từng mặt bằng/mặt cắt → AI lập bảng kích thước → bạn duyệt → mới dựng hình → đo lại bằng `inspect_entities`.
- Giới hạn: file tối đa 64 MB, mỗi lần trả tối đa 2000 đối tượng (`truncated` cho biết còn thiếu).

## Cài trên Windows

1. Chạy `python package.py` từ thư mục repo. Giải nén ZIP được tạo trong `dist/` vào thư mục cố định, ví dụ `C:\AI-SketchBridge`.
2. SketchUp → Window → Extension Manager → Install Extension → chọn `AI_Sketch_Bridge_0.5.0.rbz`. Đây là bản phát triển chưa ký. SketchUp có thể yêu cầu xác nhận tin cậy hoặc từ chối theo chính sách máy.
3. Mở một file SKP thử. Vào Extensions → AI Sketch Bridge → Start bridge. Chỉ bật bridge ở một cửa sổ SketchUp. Khi repo có bản phát hành mới, bấm **Extensions → AI Sketch Bridge → Check for updates...** để tự tải/cài `.rbz` mới nhất và tự nạp nóng (không cần tắt SketchUp).
4. Với ChatGPT Desktop và Google Antigravity trên Windows, có thể chạy `Cai-MCP.cmd` từ ZIP đã giải nén. Bộ cài dùng .NET Framework sẵn có, hỗ trợ cập nhật an toàn kể cả khi `Bridge.exe` đang chạy, và tự đăng ký cho cả Codex (`~/.codex/config.toml`) lẫn Antigravity (`~/.gemini/config/mcp_config.json` nếu đã cài). Mở lại ứng dụng (hoặc tải lại MCP) để nhận bản mới.
5. Nếu dùng máy chủ Python, cài [uv](https://docs.astral.sh/uv/getting-started/installation/) và đăng nhập trong MCP client đã chọn. Các mục dưới **Open official sign-in guides** mở hướng dẫn trong trình duyệt mặc định. Luồng đăng nhập thực tế do client chính thức khởi chạy. Plugin không đọc cookie hay token tài khoản.
6. Đăng ký MCP trong PowerShell cùng tài khoản với SketchUp. Đổi đường dẫn nếu giải nén ở nơi khác.

### Codex CLI — tài khoản ChatGPT

Chạy `codex login` rồi hoàn tất đăng nhập theo hướng dẫn của Codex.

```powershell
codex mcp add ai-sketch-bridge -- uv run --with mcp==1.29.0 "C:/AI-SketchBridge/sketchup_mcp_bridge.py"
```

### Claude Code — tài khoản Claude

Đăng nhập bên trong Claude Code theo luồng chính thức, sau đó chạy:

```powershell
claude mcp add --transport stdio --scope user ai-sketch-bridge -- uv run --with mcp==1.29.0 "C:/AI-SketchBridge/sketchup_mcp_bridge.py"
```

Claude Code dùng tài khoản của anh và gọi MCP server như một công cụ. Plugin không cung cấp đăng nhập Claude.ai trong SketchUp.

### Antigravity — tài khoản Google

Cách nhanh nhất trên Windows là chạy `Cai-MCP.cmd` (dùng `Bridge.exe` offline, không cần cài Python/`uv`) — bộ cài sẽ tự thêm mục sau vào `~/.gemini/config/mcp_config.json`:

```json
{
  "mcpServers": {
    "ai-sketch-bridge": {
      "command": "C:/Users/<TenTaiKhoan>/AppData/Local/AI-Sketch-Bridge/1.0/Bridge.exe",
      "args": []
    }
  }
}
```

Hoặc nếu dùng máy chủ Python (`uv`), mở MCP Servers → Manage MCP Servers → View raw config (hoặc chỉnh `~/.gemini/config/mcp_config.json`) và thêm mục sau vào `mcpServers` hiện có. Có thể dùng cùng dạng JSON cho Claude Desktop trong file cấu hình MCP của ứng dụng.

```json
{
  "mcpServers": {
    "ai-sketch-bridge": {
      "command": "uv",
      "args": [
        "run", "--with", "mcp==1.29.0",
        "C:/AI-SketchBridge/sketchup_mcp_bridge.py"
      ]
    }
  }
}
```

Nếu client không tìm được uv, dùng đường dẫn tuyệt đối của `uv.exe` trong config hoặc lệnh đăng ký. Lần chạy đầu cần mạng để tải dependency Python.

## Chạy thử

Mở phiên AI mới sau khi thêm MCP. Gửi:

> Dùng công cụ AI Sketch Bridge đọc model SketchUp. Sau đó tạo 2 thanh hộp 400 × 15 × 15 mm theo X. Góc dưới lần lượt ở (0, 0, 0) và (0, 185, 0). Đặt tên Thanh A và Thanh B.

Trong vòng 45 giây sau khi yêu cầu dựng được gửi, chọn Yes trong hộp thoại SketchUp. Nếu client báo hết thời gian, kiểm tra mô hình trước khi gửi lại. Thử Undo để bỏ cả hai khối.

Các client chạy trên máy khác, trong cloud hoặc trong WSL không phải mục tiêu của bản này. Không có cửa sổ chat tích hợp hay lệnh chỉnh sửa hình học hiện có. Bridge trao đổi JSON qua thư mục riêng của tài khoản giữa Python và Ruby. Chọn Stop bridge khi muốn ngắt phiên.

### Thử dựng mặt đá bo góc qua MCP

Dùng `model_info` lấy token, sau đó dùng `create_extrusions` với `profiles` trong [Mat_da_R35.json](examples/Mat_da_R35.json) và token vừa đọc. Trong ZIP, tệp JSON nằm cùng bộ cài. Ca thử dựng mặt đá 2.500 × 800 × 45 mm ở cao độ 705 mm, góc bao X = 1.400 mm và Y = 0. Biên dạng có 52 đỉnh để xấp xỉ bốn góc R35.

Chọn **Yes** trong SketchUp rồi kiểm tra Group mới. Một lần Undo hoàn tác cả lượt. Mỗi lượt nhận 1–12 biên dạng, mỗi biên dạng có 3–96 đỉnh. Gửi mỗi đỉnh một lần. Mặt phẳng XY đùn theo +Z, XZ theo +Y và YZ theo +X. Bản này hỗ trợ đa giác kín đơn và tùy chọn màu RGB.

## Bộ tag mẫu

`setup_tags` và menu **Load Tag Template** có hai preset do AI Sketch Bridge tự soạn, dựa trên cấu trúc không gian mở của IFC4 (ISO 16739-1): Site > Building > Storey > cấu kiện.

- `ifc_bim`: đầy đủ 10 thư mục, 138 tag (ghi chú, hiện trạng/phá dỡ, bối cảnh, khu đất, 14 tầng, kiến trúc, nội thất, kết cấu, MEP, 31 tag vật liệu `m_*`, nét `edge_*` và mặt hoàn thiện `face_*` (gạch ốp lát, sàn gỗ, cỏ, đá, nước, kính)).
- `ifc_compact`: 6 thư mục, 91 tag cho mô hình kiến trúc và nội thất (có đủ tag vật liệu).

Tên tag theo dạng `BỘMÔN-CẤUKIỆN[-CHITIẾT]`, ví dụ `A-WALL`, `S-SLAB`, `I-CABINET`, `LVL-01`. Tag vật liệu, nét và mặt dùng tiền tố thông dụng `m_*` / `edge_*` / `face_*` (ví dụ `m_brick#1`, `m_concrete#1`, `edge_dash`, `face_tile_300x300a`), trùng với các template hatch mặt cắt đang dùng phổ biến. Mỗi tag lưu lớp IFC4 tương ứng trong attribute `ai_sketch_bridge/ifc_class`.

Để plugin cắt mặt cắt tự hatch, gán vật liệu mặt cắt cho từng tag `m_*` một lần trong plugin đó rồi lưu file làm template.

Template riêng của công ty không đóng gói trong plugin. Chọn **Import Company Template** để nạp tệp `.xlsx`, `.csv` hoặc `.json` trên máy. Plugin tự tìm dòng tiêu đề trong 20 dòng đầu và tìm sheet đầu tiên có tiêu đề hợp lệ (bỏ qua sheet hướng dẫn). Cột tên tag: `Name`, `Tag`, `Tag Name`, `Layer` hoặc `Tag trong SketchUp`; cột thư mục: `Tag Folder` hoặc `Folder`; tùy chọn `Color`, `Dash`, `IFC` / `Ifc Entity`. Nếu không có cột thư mục, dòng bắt đầu bằng `<>` là tên thư mục. Dòng `Untagged` được bỏ qua.

## Cập nhật plugin

- `ai_sketch_bridge.rb` khai báo extension và phiên bản. Khi phát hành bản mới, đổi phiên bản ở đây và cập nhật hướng dẫn tương ứng.
- `ai_sketch_bridge/main.rb` thực thi các công cụ trên mô hình đang mở.
- `sketchup_mcp_bridge.py` khai báo công cụ MCP và trao đổi yêu cầu với SketchUp.
- `windows/` chứa máy chủ STDIO và bộ cài cho ChatGPT Desktop trên Windows.
- Chạy lại `python package.py` để tạo RBZ và ZIP. Bản đóng gói được tạo từ mã nguồn trong repo.

Đã kiểm tra giao thức MCP với trình mô phỏng SketchUp và cú pháp Ruby. Cần chạy ca thử mặt đá trong SketchUp Desktop để xác nhận hình học trên máy thật.
