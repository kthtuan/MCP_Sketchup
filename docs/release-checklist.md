# Checklist trước khi ký bản phát hành

Test thuần Ruby có thể đạt trong khi lệnh ghi thật vẫn lỗi (bài học từ 1.3.0). Vì vậy trước khi ký RBZ, mỗi bản phát hành phải qua đủ ba bước dưới đây.

## 1. Kiểm thử tự động

Dùng Git Bash, macOS hoặc Linux. Chạy từ thư mục gốc của kho (CI cũng chạy các lệnh này):

```shell
npm test
node node/bin/ai-sketch-bridge.mjs --test-stdio
for f in tests/test_*.rb; do ruby "$f" || break; done
```

Trên Windows, biên dịch thêm bridge C# và chạy `Bridge-Setup.exe --test-stdio` (xem `.github/workflows/ci.yml`).

## 2. Cổng chất lượng hình học trong SketchUp

[tests/sketchup_gate.rb](../tests/sketchup_gate.rb) dựng bộ mẫu tổng hợp bằng chính các lệnh ghi của plugin trong kho. Bộ mẫu không dùng bản vẽ khách hàng.

| Mẫu | Lệnh ghi | Kiểm tra |
| --- | --- | --- |
| Tường có cửa vòm (lỗ, cung bán kính 500) | `create_extrusions` | Khối kín, 0 cạnh hở, 0 cạnh thừa trên mặt phẳng, sai số dây cung ≤ 0,5 mm, chân vòm tiếp tuyến được làm mịn, góc vuông giữ cứng |
| Thân thang quay 90°, đáy xoắn | `create_mesh` + `smooth_edges` | Khối kín, 0 cạnh hở, đáy làm mịn đúng cạnh, mép bậc giữ cứng |
| Gờ chỉ tiết diện cung, tuyến có góc vuông và cung | `follow_me` | Khối kín, 0 cạnh hở, 0 cạnh thừa |
| Khối hộp bị khoét | `create_boxes` + `boolean_solid` | Kết quả là solid, khối cắt đã bị dùng hết |
| Đường cong hàn | `create_curves` | Tạo được |
| Mặt cắt qua tường vòm | `create_section` | Tạo được section và mặt cắt; `scene: true` thì có thêm scene |
| Ba tường có cửa đi và cửa sổ | `create_walls` | Khối kín, đúng cỡ, khớp phương án, cả sau khi dời và xoay nhà |
| Cả bộ | `check_clashes` | 0 va chạm, đo bằng giao solid |

Cách chạy:

1. Lưu một file `.skp` trống (ví dụ `gate.skp`). Không chạy trên file dự án: cổng chỉ dựng vào model trống, trừ khi đặt `GATE_CLEAR=1`. Chạy thêm một lượt với `GATE_DOTS=1` khi sửa chỗ nào tìm tag theo tên: cả cổng dựng trong file viết tag kiểu `A. DOOR`.
2. Chạy:
   ```powershell
   & "C:\Program Files\SketchUp\SketchUp 2025\SketchUp\SketchUp.exe" -RubyStartup "$PWD\tests\sketchup_gate.rb" "C:\duong-dan\gate.skp"
   ```
3. Đọc kết quả trong `%TEMP%\ai_sketch_bridge_gate.json`. `"passed": true` nghĩa là mọi mục đạt. Mục nào trượt sẽ có `detail` kèm theo. Cổng không lưu model.

## 3. Thử tay trong SketchUp thật

Cài RBZ vừa đóng gói (chưa ký cũng được), mở lại SketchUp và đánh dấu từng mục:

- [ ] Bấm **Start bridge**: nếu máy đã cài máy chủ MCP bằng `Cai-MCP.cmd`, plugin báo đã cập nhật máy chủ đó. Mở lại ứng dụng AI và xác nhận danh sách công cụ đủ (40 công cụ cục bộ), `model_info` không có `gateway_warning`.
- [ ] Chỉ một cửa sổ SketchUp bật bridge. Mở thêm cửa sổ thứ hai và bấm Start: plugin phải cảnh báo kèm phiên bản của cửa sổ kia.
- [ ] Thanh công cụ đủ nút, icon hiển thị rõ. AI Connection, Load Tag Template, Section Hatch, Doors and Windows, Start, Stop, Reload, Auto-approve đều bấm được; cửa sổ Kết nối AI mở, lưu/kiểm tra/xoá token chạy (thử với token giả trong hồ sơ máy riêng).
- [ ] Gọi từ ứng dụng AI ít nhất một lệnh ghi cho mỗi công cụ dựng hình: `create_boxes`, `create_extrusions`, `create_curves`, `create_mesh`, `follow_me`, `boolean_solid`.
- [ ] Mỗi lệnh ghi là đúng một bước Undo. Undo xong mô hình trở về như cũ.
- [ ] `create_section` và `update_section` cho mặt cắt tô đúng vật liệu, không trùng lặp. `create_key_board` thay bảng tại chỗ.
- [ ] `check_clashes` và `check_model` chạy xong mà tiêu đề file không hiện dấu `*`.
- [ ] Planner từ xa (nếu bản này đi kèm worker mới): dựng thử một recipe, kiểm tra khối kín và làm mịn.

Ghi số bản, ngày và người kiểm vào mô tả bản phát hành rồi mới ký.
