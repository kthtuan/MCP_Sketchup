# MCP_Sketchup

Enable your AI agent to think like a senior artist—handling both illustration and the configuration of rendering parameters.

## AI Sketch Bridge 0.5.0

Bản thử cho SketchUp Desktop và MCP client chạy trên cùng máy, cùng tài khoản hệ điều hành. SketchUp hỗ trợ **16 công cụ MCP CAD 3D đầy đủ** (5 công cụ đọc/soi, 11 công cụ dựng/cắt/gộp/chỉnh sửa có xác nhận và Undo 1 lượt):
- **Đọc & soi hình học (5)**: `model_info`, `list_materials`, `list_entities`, `inspect_entities`, `capture_view`.
- **Dựng hình 2D/3D (4)**: `create_boxes`, `create_extrusions`, **`create_mesh`** (mặt nghiêng 3D, mái dốc chữ L / mái Nhật / mái Thái, khối đa diện), **`follow_me`** (chạy mặt cắt phào chỉ, gờ phân tầng, phào cổ mái, viền vòm cửa dọc đường dẫn 3D).
- **Cắt & Gộp Solid Tools (1)**: **`boolean_solid`** (`subtract`, `trim`, `union`, `intersect` — đục lỗ cửa trên tường, cắt vát góc, gộp khối liền mạch).
- **Tổ chức, Biến đổi & Thư viện (6)**: `apply_materials`, `group_entities` (hỗ trợ `as_component: true` & cây phân cấp đa cấp `parent_path`), `transform_entities` (xoay 3D `[rx, ry, rz]`, lật đối xứng `mirror: X/Y/Z`, di chuyển, scale), `clone_entities` (hỗ trợ `linear_array` dựng hàng loạt song lan can/lam/bậc thang), **`delete_entities`**, **`place_component`** (chèn `.skp` từ `~/.ai_sketch_bridge/components/`).
- **Auto Hot-Reload & Cập nhật 1-click**: tự nạp nóng sau ~2 giây khi cập nhật file Ruby, nút **Extensions → AI Sketch Bridge → Check for updates...**, và tự động đóng gói Release trên GitHub khi tăng phiên bản.
- **Chế độ Offline mặc định & tùy chọn Remote MCP (Gateway thống nhất)**:
  - **Chế độ Offline (mặc định)**: khi chưa cấu hình API Token, `Bridge.exe` và `sketchup_mcp_bridge.py` hoạt động 100% cục bộ với đúng **16 công cụ hình học**, **không mở bất kỳ kết nối mạng nào**.
  - **Chế độ Remote MCP (tùy chọn, 1 bước nhập API Token)**: khi người dùng nhập API Token (qua `Cai-MCP.cmd`, menu SketchUp **Extensions → AI Sketch Bridge → Remote MCP settings...**, hoặc lệnh `Bridge.exe --set-token`), token được mã hóa bằng **Windows DPAPI (`DataProtectionScope.CurrentUser`)** và lưu riêng tại `%LOCALAPPDATA%\AI-Sketch-Bridge\remote.json` (tuyệt đối không lưu trong `mcp_config.json`, `config.toml`, file `.skp` hay log).
  - Bridge chỉ chuyển tiếp tham số của 6 công cụ chỉ-đọc (`readOnlyHint: true`) trong danh sách cho phép (`remote_status`, `plan_box`, `plan_hip_roof`, `plan_opening`, `plan_molding`, `check_assembly`) qua HTTPS (TLS 1.2, stateless), từ chối gửi `model_token` hay thông tin phiên cục bộ, và tự động dự phòng về 16 công cụ cục bộ nếu mất mạng/quá hạn. Mọi thao tác dựng hình thực tế vẫn chạy cục bộ trong SketchUp với xác nhận `UI.messagebox` và Undo 1 lượt.
  - Sau khi đặt hoặc xóa token, hãy **khởi động lại AI client** (ChatGPT / Antigravity / Codex / Claude) để nạp danh sách công cụ mới (`listChanged: false`).
  - Lệnh CLI quản lý trên Windows (`Bridge.exe`): `--set-token`, `--clear-token`, `--remote-url <https://...> [--allow-custom-host]`, `--check`, `--test-stdio`. Với `sketchup_mcp_bridge.py` (hoặc CI), hỗ trợ biến môi trường `AI_SKETCH_REMOTE_TOKEN` và `AI_SKETCH_REMOTE_URL` (bắt buộc `https://`).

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

- `ifc_bim`: đầy đủ 9 thư mục (ghi chú, bối cảnh, khu đất, tầng, kiến trúc, nội thất, kết cấu, MEP, vật liệu).
- `ifc_compact`: 5 thư mục cho mô hình kiến trúc và nội thất.

Tên tag theo dạng `BỘMÔN-CẤUKIỆN[-CHITIẾT]`, ví dụ `A-WALL`, `S-SLAB`, `I-CABINET`, `MAT-CONCRETE`. Mỗi tag lưu lớp IFC4 tương ứng trong attribute `ai_sketch_bridge/ifc_class`.

Template riêng của công ty không đóng gói trong plugin. Chọn **Import Company Template** để nạp tệp `.xlsx`, `.csv` hoặc `.json` trên máy. Tệp bảng tính dùng các cột `Name`, `Color`, `Dash` và tùy chọn `IFC`; dòng bắt đầu bằng `<>` là tên thư mục.

## Cập nhật plugin

- `ai_sketch_bridge.rb` khai báo extension và phiên bản. Khi phát hành bản mới, đổi phiên bản ở đây và cập nhật hướng dẫn tương ứng.
- `ai_sketch_bridge/main.rb` thực thi các công cụ trên mô hình đang mở.
- `sketchup_mcp_bridge.py` khai báo công cụ MCP và trao đổi yêu cầu với SketchUp.
- `windows/` chứa máy chủ STDIO và bộ cài cho ChatGPT Desktop trên Windows.
- Chạy lại `python package.py` để tạo RBZ và ZIP. Bản đóng gói được tạo từ mã nguồn trong repo.

Đã kiểm tra giao thức MCP với trình mô phỏng SketchUp và cú pháp Ruby. Cần chạy ca thử mặt đá trong SketchUp Desktop để xác nhận hình học trên máy thật.
