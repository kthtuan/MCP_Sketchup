# MCP_Sketchup

Enable your AI agent to think like a senior artist—handling both illustration and the configuration of rendering parameters.

## AI Sketch Bridge 0.2.0

Bản thử cho SketchUp Desktop và MCP client chạy trên cùng máy, cùng tài khoản hệ điều hành. SketchUp nhận ba công cụ. `model_info` đọc mô hình đang mở, `create_boxes` dựng hộp, và `create_extrusions` vẽ biên dạng 2D rồi đùn thành Group. Tọa độ và kích thước tính bằng mm. Mỗi khối là một group. SketchUp hỏi xác nhận trước khi dựng; Undo hoàn tác cả lượt.

## Cài trên Windows

1. Chạy `python package.py` từ thư mục repo. Giải nén ZIP được tạo trong `dist/` vào thư mục cố định, ví dụ `C:\AI-SketchBridge`.
2. SketchUp → Window → Extension Manager → Install Extension → chọn `AI_Sketch_Bridge_0.2.0.rbz`. Đây là bản phát triển chưa ký. SketchUp có thể yêu cầu xác nhận tin cậy hoặc từ chối theo chính sách máy.
3. Mở một file SKP thử. Vào Extensions → AI Sketch Bridge → Start bridge. Chỉ bật bridge ở một cửa sổ SketchUp.
4. Với ChatGPT Desktop trên Windows, có thể thoát hẳn ứng dụng và chạy `Cai-MCP.cmd` từ ZIP đã giải nén. Bộ cài dùng .NET Framework sẵn có. Mở lại ứng dụng, tạo chat cục bộ và kiểm tra `/mcp`.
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

Đăng nhập trong Antigravity. Với Antigravity IDE, mở MCP Servers → Manage MCP Servers → View raw config và thêm mục sau vào `mcpServers` hiện có. Có thể dùng cùng dạng JSON cho Claude Desktop trong file cấu hình MCP của ứng dụng.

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
