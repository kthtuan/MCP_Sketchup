# MCP_Sketchup

Enable your AI agent to think like a senior artist—handling both illustration and the configuration of rendering parameters.

## AI Sketch Bridge 0.3.0

Bản thử cho SketchUp Desktop và MCP client chạy trên cùng máy, cùng tài khoản hệ điều hành. SketchUp hỗ trợ 6 công cụ MCP: `model_info`, `list_materials`, `create_boxes`, `create_extrusions`, `apply_materials`, và `group_entities`. Tọa độ và kích thước tính bằng mm. SketchUp hỏi xác nhận trước khi dựng/chỉnh sửa; Undo hoàn tác cả lượt.

Từ bản **0.3.0**, plugin hỗ trợ:
- **Group tổng & Tag (Layer)**: truyền `parent_group` và `tag` trực tiếp khi dựng (`create_boxes` / `create_extrusions`), hoặc gom các khối có sẵn bằng `group_entities`.
- **Vật liệu & Texture Map (`material`, `list_materials`, `apply_materials`)**: tái sử dụng vật liệu PBR (V-Ray / Enscape / D5) có sẵn trong file `.skp`, hoặc gắn ảnh map (`.png`, `.jpg`, `.webp`, ...) từ `~/.ai_sketch_bridge/materials/` kèm đúng kích thước thực tế `size_mm` (AI có thể tự sinh ảnh map seamless lưu vào thư mục này rồi gắn thẳng lên SketchUp).
- **Cập nhật 1-click trong SketchUp + Auto Hot-Reload**:
  - Tự động nạp lại nóng (Auto Hot-Reload) mỗi ~2 giây khi tệp Ruby thay đổi, kèm mục **Extensions → AI Sketch Bridge → Reload bridge**.
  - Thêm mục **Extensions → AI Sketch Bridge → Check for updates...** kiểm tra bản phát hành mới nhất từ GitHub Releases, tải và cài đè `.rbz` trực tiếp trong SketchUp.
- **Bắt tay kiểm tra phiên bản (`meta.json` & `protocol_version`)** và **cập nhật an toàn `Bridge.exe`** cho cả **ChatGPT Desktop / Codex** lẫn **Google Antigravity**.

## Cài trên Windows

1. Chạy `python package.py` từ thư mục repo. Giải nén ZIP được tạo trong `dist/` vào thư mục cố định, ví dụ `C:\AI-SketchBridge`.
2. SketchUp → Window → Extension Manager → Install Extension → chọn `AI_Sketch_Bridge_0.3.0.rbz`. Đây là bản phát triển chưa ký. SketchUp có thể yêu cầu xác nhận tin cậy hoặc từ chối theo chính sách máy.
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

## Cập nhật plugin

- `ai_sketch_bridge.rb` khai báo extension và phiên bản. Khi phát hành bản mới, đổi phiên bản ở đây và cập nhật hướng dẫn tương ứng.
- `ai_sketch_bridge/main.rb` thực thi các công cụ trên mô hình đang mở.
- `sketchup_mcp_bridge.py` khai báo công cụ MCP và trao đổi yêu cầu với SketchUp.
- `windows/` chứa máy chủ STDIO và bộ cài cho ChatGPT Desktop trên Windows.
- Chạy lại `python package.py` để tạo RBZ và ZIP. Bản đóng gói được tạo từ mã nguồn trong repo.

Đã kiểm tra giao thức MCP với trình mô phỏng SketchUp và cú pháp Ruby. Cần chạy ca thử mặt đá trong SketchUp Desktop để xác nhận hình học trên máy thật.
