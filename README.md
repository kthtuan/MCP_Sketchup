# AI Sketch Bridge · SketchUp Desktop

[![Latest release](https://img.shields.io/github/v/release/kthtuan/MCP_Sketchup?label=release)](https://github.com/kthtuan/MCP_Sketchup/releases/latest)
[![Release asset downloads](https://img.shields.io/github/downloads/kthtuan/MCP_Sketchup/total?label=downloads)](https://github.com/kthtuan/MCP_Sketchup/releases)
[![GitHub stars](https://img.shields.io/github/stars/kthtuan/MCP_Sketchup?style=flat)](https://github.com/kthtuan/MCP_Sketchup/stargazers)
[![CI](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml)

**[Tải bộ cài](https://github.com/kthtuan/MCP_Sketchup/releases/latest)** · [Wiki tiếng Việt](https://github.com/kthtuan/MCP_Sketchup/wiki) · [Báo lỗi](https://github.com/kthtuan/MCP_Sketchup/issues/new) · [English quick start](#english-quick-start)

Dùng AI để đọc bản vẽ DXF, dựng hình và đo lại kích thước trong mô hình SketchUp đang mở. AI Sketch Bridge kết nối SketchUp Desktop với ứng dụng AI qua Model Context Protocol (MCP). Theo mặc định, bạn duyệt các thay đổi ngay trong SketchUp.

> **Cài lần đầu trên Windows?** Mở [Releases → Assets](https://github.com/kthtuan/MCP_Sketchup/releases/latest), tải **`AI_Sketch_Bridge_*.zip`** và giải nén toàn bộ. Gói **Source code (zip)** dành cho người phát triển.

## Cài đặt trên Windows

Chạy SketchUp Desktop và ứng dụng AI trên **cùng máy, cùng tài khoản Windows**. Bộ cài dùng Node.js và có thể tải Node.js nếu máy chưa có. Bạn không cần cài Python để dùng gói ZIP.

| Tệp trong Assets | Khi nào cần |
| --- | --- |
| `AI_Sketch_Bridge_*.zip` | Cài lần đầu hoặc cập nhật cả extension và máy chủ MCP. Gói này đã chứa tệp `.rbz`. |
| `AI_Sketch_Bridge_*.rbz` | Chỉ cài hoặc cập nhật extension trong SketchUp. |
| `ai-sketch-bridge-*.tgz` | Dành cho người tự cấu hình máy chủ MCP bằng Node.js. |

1. **Chuẩn bị ứng dụng AI.** Mở ứng dụng bạn dùng ít nhất một lần để tạo thư mục cấu hình. Bộ cài tìm cấu hình của Codex, Claude Desktop và Antigravity.
2. **Cài extension.** Trong SketchUp, mở **Extension Manager → Install Extension** và chọn tệp `.rbz` vừa giải nén.
3. **Bật bridge.** Mở một mô hình trống, chọn **Extensions → AI Sketch Bridge → Start bridge**. Chỉ bật bridge ở một cửa sổ SketchUp.
4. **Đăng ký MCP.** Chạy `Cai-MCP.cmd` bên cạnh thư mục `node` trong gói đã giải nén. Nếu được hỏi token Remote MCP, nhấn **Enter** để bỏ qua khi cài lần đầu.
5. **Mở lại ứng dụng AI.** Kiểm tra danh sách máy chủ MCP có `ai-sketch-bridge` rồi tạo cuộc trò chuyện mới.

## Thử kết nối và dựng một mặt bàn

Gửi yêu cầu chỉ đọc trước để kiểm tra AI đang kết nối đúng cửa sổ.

> Dùng AI Sketch Bridge gọi `model_info`. Báo tên mô hình, phiên bản SketchUp, phiên bản extension và số đối tượng đang chọn. Chưa thay đổi mô hình.

Nếu thông tin khớp, thử dựng một khối trong tệp trống.

> Dùng `create_boxes` tạo một nhóm tên “Mặt bàn thử”, kích thước theo X × Y × Z là 1200 × 600 × 30 mm, góc dưới tại (0, 0, 720) mm. Sau đó dùng `inspect_entities` đo lại kích thước và cao độ mặt trên.

Chọn **Yes** trong SketchUp nếu nội dung đúng. Mặt trên phải ở cao độ **750 mm** (720 + 30). Chọn **Edit → Undo** để bỏ khối thử.

## Điều khiển trong SketchUp

| Nút | Chức năng |
| --- | --- |
| ![AI Connection](ai_sketch_bridge/ui/icons/connect_24.png) **AI Connection** | Cửa sổ **Kết nối AI**: lưu, kiểm tra hoặc xoá token máy chủ (chỉ hiện dạng che), xem cầu nối đang chạy hay tắt, và một nút đăng ký MCP cho Antigravity, ChatGPT (Codex) và Claude. |
| ![Start](ai_sketch_bridge/ui/icons/start_24.png) **Start** | Kết nối ứng dụng AI với mô hình đang mở. |
| ![Stop](ai_sketch_bridge/ui/icons/stop_24.png) **Stop** | Ngắt kết nối và tắt tự động duyệt. |
| ![Reload](ai_sketch_bridge/ui/icons/reload_24.png) **Reload** | Khởi động lại kết nối khi AI không nhận được phản hồi. |
| ![Auto-approve](ai_sketch_bridge/ui/icons/auto_24.png) **Auto-approve** | Tự duyệt chỉnh sửa trong 30 phút, 2 giờ hoặc 8 giờ cho file đang mở. Khối do chính lượt đó dựng và chưa ai sửa thì xóa không hỏi; xóa khối khác và phép Boolean vẫn cần xác nhận. |

**Làm việc với AI ở đâu.** Từ bản 1.8.5 plugin **không còn khung chat trong SketchUp**. Hãy trò chuyện với AI trong ChatGPT, Antigravity hoặc Claude (hay ứng dụng AI khác có MCP): các ứng dụng này nhớ cả cuộc trò chuyện, xem được ảnh và gọi đủ công cụ, còn khung chat cũ quên sau mỗi tin nhắn. Khi nâng cấp, plugin xoá API key trực tiếp mà khung chat cũ đã lưu (không còn dùng); token máy chủ giữ nguyên.

**Quyền chỉnh sửa.** Khi làm trên hồ sơ thật, hãy lưu một bản sao và giữ chế độ xác nhận từng lệnh. Tự động duyệt sẽ tắt khi chuyển mô hình, dừng hoặc tải lại bridge.

## Từ mặt bằng DXF đến mô hình 3D

`read_drawing` đọc **DXF dạng ASCII** trên máy, tối đa 64 MB. Với DWG, hãy lưu một bản sao sang DXF ASCII. Công cụ chưa đọc trực tiếp PDF hoặc DXF nhị phân.

1. **Cho công cụ tự nhận diện.** Thay đường dẫn dưới đây bằng đường dẫn thực trên máy.
   > Đọc `C:\DuAn\MatBang.dxf` bằng `read_drawing` ở chế độ `recognize`. Cho tôi xem số tường, cửa đi, cửa sổ, cột, kích thước nhà và mọi mục trong `check`. Chưa dựng.

   Công cụ tìm tường thẳng, cửa đi, cửa sổ, cột và tên phòng từ nét vẽ. Nếu một file có nhiều mặt bằng, công cụ liệt kê từng mặt bằng để bạn chọn. Kết quả là **bản nháp**: chưa đọc tường cong, cầu thang và tường xiên lẻ; chiều cao phải lấy từ mặt cắt hoặc do bạn cho biết.
2. **Duyệt và sửa.** Trả lời các mục chưa chắc, ví dụ khoảng hở không có ký hiệu cửa, hoặc layer nào là tường. Với phần công cụ chưa đọc, dùng `extract` cho vùng cần xem.
3. **Dựng thử một phòng.** Dùng `inspect_entities` đối chiếu kích thước với bảng đã duyệt. Nếu `truncated` là `true`, hãy chia nhỏ vùng đọc hoặc lọc layer trước khi kết luận dữ liệu đã đủ.

<details>
<summary><strong>Ví dụ nâng cao · Mặt đá bo góc R35, tag và kiểm tra va chạm</strong></summary>

- **Mặt đá R35.** Dùng `model_info` lấy `model_token` cho mô hình hiện tại. Gọi `create_extrusions` với `profiles` từ [Mat_da_R35.json](examples/Mat_da_R35.json) (trong gói ZIP, tệp nằm cạnh `Cai-MCP.cmd`). Kết quả dự kiến là mặt đá 2500 × 800 × 45 mm, đáy ở cao độ 705 mm, mặt trên ở 750 mm. Biên dạng mẫu dùng 52 đỉnh để xấp xỉ bốn góc bo.
- **Tag.** Ưu tiên tag có sẵn. Với tệp trống, dùng `setup_tags` với `ifc_compact` hoặc `ifc_bim`. Ví dụ phân cấp từ ngoài vào trong là tầng `LVL-01` → tường `A-WALL` → lớp vật liệu `m_brick#1`.
- **Template văn phòng.** Bấm nút **Load Tag Template** (biểu tượng thẻ tag) trên thanh công cụ AI Sketch Bridge, hoặc vào menu, rồi chọn **Import Company Template** để nạp `.xlsx`, `.csv` hoặc `.json`. Hộp thoại hỏi thêm có tạo vật liệu `m_*` còn thiếu hay không. Với bảng tính, đặt tiêu đề `Tag` hoặc `Name` trong 20 dòng đầu. Có thể thêm `Folder`, `Color`, `Dash` và `IFC`.
- **Va chạm.** Dùng `check_clashes` cho nhóm khối đặc. Nếu kết quả ghi `bounds_only`, hai hộp bao có thể chồng nhau dù hình học không giao nhau. Kiểm tra các cặp nghi vấn bằng `inspect_entities` hoặc `capture_view`. Phép đo giao khối chính xác cần SketchUp Pro có hỗ trợ phép giao solid.

</details>

## Mặt cắt và bảng KEY

Section Fill gốc của SketchUp chỉ tô một màu. Bộ công cụ này dựng mặt cắt thật để hồ sơ LayOut có hatch theo vật liệu.

- **Chuẩn bị**: mỗi vật liệu nằm trong một group gắn tag `m_*` (ví dụ `m_brick#1`), group này nằm trong group cấu kiện (`A-WALL`) và group tầng (`LVL-01`). Vật liệu hatch đặt tên trùng tag, lấy từ template văn phòng. `setup_tags` với `materials: true` tạo vật liệu cho các tag `m_*` còn thiếu: ưu tiên file `<tag>.skm`, rồi ảnh `<tag>.jpg/.png` trong thư mục vật liệu, cuối cùng là màu của tag. Vật liệu đã có trong template không bị đổi.
- **`check_model`**: chạy trước để tìm khối hở (không dựng được mặt cắt), mặt quay ngược, khối chưa gắn tag và cạnh thừa trên mặt phẳng. Nó còn đo mối nối trên mặt thật (sai số 5 mm, mỗi dòng ghi khoảng hở đo được): con tiện không chạm tay vịn hoặc không đứng trên bậc, sàn; hai cấu kiện kề nhau hở 5–50 mm; cấu kiện lơ lửng (không có gì bên dưới hay bên cạnh trong 300 mm); đất, nước không chạm đủ các mặt bồn; lan can không có sàn bên dưới. Cửa, cây cảnh không nằm trong phần đo này; nhà lớn thì phần đo tự dừng sau 12 giây và báo `joints.stopped_early`.
- **`create_section`**: `kind: "plan"` cắt ngang ở `elevation_mm + cut_height_mm` (mặc định 1200) và nhìn xuống; `kind: "section"` cắt đứng theo `line_mm` (hai điểm trên mặt bằng), nhìn sang trái hoặc phải. Mỗi lần tạo một section plane, một scene cùng tên và mặt cắt tô theo vật liệu của từng tag `m_*`, đặt trên tag `SF-<tên>` chỉ hiện trong scene đó. Hatch chỉ hiện ở style có texture, nên khi style đang dùng không hiện được thì scene mới nhận style riêng, style cũ của bạn giữ nguyên. Trong LayOut, đặt khung nhìn ở chế độ **Hybrid** hoặc **Raster**; Vector làm mất hatch. Một lần Undo.
  - **Trích đoạn**: `crop_mm` là hai góc của vùng cần trích (`[x, y]` trên mặt bằng, `[khoảng cách dọc line_mm, cao độ]` trên mặt cắt). Scene tự canh vào vùng đó.
  - **Theo tỷ lệ in**: `scale: 75` là 1/75. Nét cắt được dựng thành dải đen rộng `cut_line_mm` trên giấy (mặc định 0,3; lớp mỏng tự giảm nét), đường nối giữa các phần cùng vật liệu được ẩn, cỡ hatch chỉnh theo tỷ lệ.
  - **Nhiều bản vẽ từ một lần cắt**: `extra_scenes` tạo thêm scene trên cùng mặt cắt, mỗi scene ẩn các tag riêng (bố trí, kích thước, cửa, lát gạch).
- **`update_section`**: sau khi sửa mô hình, dựng lại mặt cắt của một section (theo tên hoặc id), xóa sạch mặt cắt cũ. Dùng được cả với section plane vẽ tay. Scene đang hiện mặt cắt thì vẫn hiện, dù tên khác tên section; `show_in_scenes` chọn rõ các scene được hiện.
- **`create_key_board`**: dựng bảng KEY gồm ô mẫu và tên cho mỗi tag `m_*`, `face_*`, `edge_*` đang dùng, đặt cạnh mô hình. Chạy lại thì bảng được thay tại chỗ, không trùng lặp.
- Plugin không tự vẽ mẫu hatch: hatch lấy từ vật liệu trong template của bạn.

## Công cụ MCP

Plugin có **36 công cụ cục bộ** trong [máy chủ Node.js](node/lib/gateway.mjs).

| Công việc | Công cụ |
| --- | --- |
| Xem thông tin mô hình | `model_info`, `list_materials`, `list_extensions` |
| Tìm, chọn, đo và chụp góc nhìn | `list_entities`, `select_entities`, `inspect_entities`, `capture_view` |
| Đọc bản vẽ và kiểm tra mô hình | `read_drawing`, `check_clashes`, `check_model` |
| Mặt cắt và hồ sơ LayOut | `create_section`, `update_section`, `create_key_board` |
| Dựng hình | `create_walls`, `create_boxes`, `create_extrusions`, `extrude_svg`, `create_curves`, `create_mesh`, `follow_me` |
| Chỉnh sửa | `edit_openings`, `place_doors`, `fit_to_part`, `boolean_solid`, `transform_entities`, `clone_entities`, `delete_entities` |
| Tổ chức mô hình và thư viện | `group_entities`, `apply_materials`, `place_component`, `place_entourage`, `setup_tags` |
| Hồ sơ dự án và đọc ảnh | `save_project`, `read_project`, `crop_image` |
| Script Ruby (tắt sẵn) | `run_ruby` |

`create_section` và `update_section` tô mặt cắt bằng **hatch kiểu CAD** theo tag vật liệu `m_*` (mặc định `fill: "hatch"`): gạch ANSI31, bê tông có hạt cốt liệu, gạch block đan chéo, vữa trát chấm, cách nhiệt zigzag, gỗ vân, thép, đất, đá, kính; nền là màu vật liệu nhạt. `fill: "material"` dùng màu phẳng như trước, `"white"`/`"black"` tô trắng hoặc đen toàn bộ. Lựa chọn được nhớ trên mặt cắt; ảnh hatch lưu ở `~/.ai_sketch_bridge/hatches/`. Muốn chỉnh từng vật liệu, bấm nút **Section Hatch** trên toolbar (hoặc **Extensions → AI Sketch Bridge → Section Hatch…**): bảng liệt kê mọi phần bị cắt: theo tag `m_*` nếu có, còn phần chưa gắn `m_*` thì gom theo tag cấu kiện và vật liệu SketchUp (vd. `A-WALL · Concrete`), kèm số mặt cắt tìm thấy; mỗi dòng chọn được mẫu (ANSI31/32/33/37, AR-CONC, EARTH, INSUL, gỗ, vữa, kính, màng, solid), tỉ lệ, màu nền, màu nét, kiểu tô, hoặc ảnh riêng; bảng liệt kê cả section plane bạn tự đặt; đánh dấu section cần tô, nhập tỷ lệ in riêng của từng section nếu muốn nét cắt theo tỷ lệ, rồi **Apply** lưu vào file .skp và dựng mặt cắt cho các section đã chọn (một lần Ctrl+Z; riêng style mới gán cho scene thì SketchUp không hoàn tác). AI chỉnh cùng các cài đặt đó qua tham số `hatch_overrides` của `update_section`. Tường dựng nhiều lớp (trát, gạch, cách nhiệt) sẽ hiện đúng từng lớp.

`save_project` lưu **hồ sơ dự án** ngay trong file .skp: một bảng JSON do AI ghi (kích thước đọc từ bản vẽ, cao độ các tầng, bảng kiểm, giá trị giả định, câu trả lời của bạn, tiến độ dựng), tối đa 64 KB, plugin giữ nguyên không đọc nội dung. Kèm theo được tối đa 8 ảnh tham khảo do bạn chọn (png, jpg, webp, pdf): nếu file .skp đã lưu, ảnh được chép vào thư mục `<tên file>_AI_Sketch_Bridge` cạnh file, không ghi đè file khác cùng tên. Mỗi lần lưu tăng số `revision`; AI phải gửi đúng revision vừa đọc nên hai cuộc chat không ghi đè lẫn nhau. `read_project` đọc lại hồ sơ, kèm trạng thái từng ảnh (còn hay mất, có bị sửa không). Mở chat mới hoặc đổi ứng dụng AI, chỉ cần bảo AI gọi `read_project` trước là làm tiếp được. Hồ sơ không được gửi lên máy chủ remote.

**Kích thước đã chốt**: `save_project` nhận thêm `locked_sizes`, danh sách tối đa 64 kích thước bạn đã duyệt (tên hoặc persistent id cấu kiện, trục x/y/z theo trục riêng của cấu kiện, giá trị mm, sai số cho phép, nguồn: bản vẽ, ghi kích thước, bạn nói). `read_project` và `check_model` đo lại từng kích thước trên mô hình và trả `pass`, `fail` hoặc `unverified` (không tìm thấy cấu kiện, hoặc nhiều cấu kiện trùng tên: khi đó nên chốt bằng persistent id).

**Biên nhận lệnh sửa**: mỗi lệnh sửa mô hình mang một mã `request_id`. Plugin ghi sổ biên nhận (bắt đầu, đã xong kèm id cấu kiện tạo ra, hoặc đã hoàn tác) trong thư mục phiên của bridge, không ghi vào file .skp nên không làm file đổi trạng thái và không thêm bước Undo. Khi lệnh sửa quá thời gian, lỗi báo mã lệnh và bảo AI gọi `model_info` với `receipt_id` để xem lệnh đã chạy chưa, thay vì gửi lại (dễ dựng trùng). Gửi lại với cùng `request_id` thì plugin trả biên nhận cũ, không dựng lần hai. Sổ giữ 200 lệnh gần nhất và mất khi dừng hoặc nạp lại bridge.

`crop_image` cắt một vùng của file ảnh trên máy ở độ phân giải gốc (vùng tính theo tỉ lệ 0–1 từ góc trên trái, kết quả tối đa 2000 px mỗi chiều) và lưu vào `~/.ai_sketch_bridge/captures/`. Ứng dụng AI thường chỉ thấy ảnh bản vẽ đã thu nhỏ; cắt từng dãy kích thước giúp AI đọc đúng chữ số nhỏ thay vì đoán.

`place_entourage` đặt cây, người, xe từ `~/.ai_sketch_bridge/components/`: ảnh `.png` nền trong suốt thành hình face-me (luôn quay về camera) theo chiều cao `height_mm`, file `.skp` được co giãn đều theo chiều cao. Chép các cây hay dùng từ thư viện vào thư mục này.

`run_ruby` cho AI chạy một đoạn Ruby khi các công cụ khác dựng không tốt (lam, ốp tấm, mảng lặp, vật liệu texture). Mặc định tắt; bật ở **Extensions → AI Sketch Bridge → Allow AI to run Ruby code**. Mỗi lần chạy, SketchUp hiện toàn bộ đoạn code để bạn duyệt; trong 30 phút đầu sau khi bật **Auto-approve AI edits** thì script chạy luôn không hỏi, cả đoạn là một lần Undo và tự hoàn tác nếu lỗi; code được lưu ở `~/.ai_sketch_bridge/run_ruby/`. Ruby trong SketchUp không thể cô lập: đoạn code chạy với quyền của bạn, nên chỉ duyệt code bạn hiểu.

`create_walls` dựng **toàn bộ tường và cột của nhà trong một lệnh**, lỗ cửa khoét sẵn, các tầng chồng đúng cao độ: AI đưa thẳng danh sách bộ phận mà `read_drawing` (chế độ `recognize`) đọc được từ bản vẽ, kèm cao độ từng tầng và chiều cao cửa đã được bạn duyệt. Tường nhận được đỉnh giật cấp hoặc dốc. Mọi thứ được kiểm trước khi vẽ: sai ở đâu thì báo hết một lượt và chưa vẽ gì. Cả lệnh là một lần hỏi, một lần Ctrl+Z. Phương án đã dựng được giữ trong file .skp: từ đó `check_model` và `read_project` luôn so lại từng tường, cột, lỗ cửa với phương án, báo phần nào lệch bao nhiêu, thiếu hay thừa, kể cả khi mở chat mới. Sửa bằng `edit_openings` thì phương án được cập nhật theo; dời cả nhà thì vẫn tính là khớp và báo khoảng dời.

`edit_openings` sửa, thêm, bỏ cửa đi và cửa sổ trên **tường đã dựng**, không phải dựng lại tường: giữ nguyên id, tên, tag và vật liệu. AI gọi `inspect_entities` trước để lấy danh sách lỗ (vị trí dọc tường, bậu, đỉnh, tính từ chân tường), rồi chỉ gửi số cần đổi. Dùng được cho mọi tường thẳng đứng, kể cả tường bạn tự vẽ thành một group. Lỗ có thể là chữ nhật, vòm (`arch_rise_mm` là chiều cao phần vòm, bằng nửa bề rộng là bán nguyệt) hoặc tròn (`round`). Bộ cửa đang đứng trong lỗ không tự dời theo.

`place_doors` đặt **cửa đi, cửa sổ theo thư viện loại cửa** vào ô cửa của tường. Bạn dùng trực tiếp bằng nút **Doors and Windows** trên toolbar: chọn loại trong bảng hình, bấm vào ô cửa trên mô hình (Shift+bấm: mọi ô cùng kích thước), bấm lên tường trống để khoét ô và dựng cửa cùng lúc, hoặc chọn tường, chọn cửa rồi bấm Áp. AI dùng cùng thư viện đó qua lệnh này.

Mở bảng khi chưa chọn gì thì plugin vào chế độ **Chọn cửa trong mô hình**: đưa chuột vào một cửa đã dựng, nằm trong bao nhiêu lớp group cũng được, bấm một lần là chọn (Shift+bấm để chọn thêm), rồi đổi loại hoặc thông số và bấm Áp.

Ngoài cửa, thư viện có **gạch kính, gạch bông gió và lam trang trí** (tab Cửa sổ, vách, lam). Viên gạch giữ đúng cỡ thật: mạch vữa co giãn từ 5 đến 15 mm để vừa ô, phần còn dư thành viền trát quanh ô. Có thể nhập cỡ viên, khoảng cách, bề dày, góc xoay của lam và chiều sâu.

Tab **Cửa công ty** nạp một thư mục file .skp trên máy hoặc trên ổ mạng chung. Bấm **Chọn file .skp trong thư mục cửa** và chọn một file bất kỳ, cả thư mục chứa nó sẽ hiện ra; hoặc dán đường dẫn thư mục rồi nhấn Enter. Nút **Lên một cấp** dùng khi mỗi mẫu nằm trong một thư mục riêng. Thư mục lẫn đồ nội thất thì chỉ hiện file có tên hoặc thư mục giống cửa, phần còn lại xem bằng **Hiện tất cả**. File chỉ được đọc tại máy, không gửi đi đâu. Cỡ ô được đo theo khung cửa trong file, không tính cánh đang mở, nẹp và ký hiệu mặt bằng; nếu chưa đúng thì nhập lại một lần. Cỡ đã nhập và các mẫu thông số đã lưu nằm trong `ai_sketch_doors.json` của chính thư mục đó, nên máy khác trỏ vào là dùng chung. Mặc định ô trên tường đổi theo cỡ mẫu để cửa không bị kéo giãn.
- Kích thước lấy từ chính ô cửa, nên nhiều ô khác cỡ làm một lượt được. Ô bằng nhau dùng chung component và mã (D1, W1); khung, cánh, tay nắm không bị kéo giãn.
- Cửa nhớ loại và thông số của nó. Chọn cửa rồi đổi loại, bản lề, màu, bề rộng khung là cửa được dựng lại tại chỗ. Nhập *Rộng ô, Cao ô, Bậu* thì ô trên tường và cửa cùng đổi. Nếu bạn tự sửa ô trên tường thì áp lại để cửa theo ô mới.
- Ô vòm và ô tròn đọc được từ tường: khung, cánh, kính và nẹp dựng theo đúng cung của ô. Mục *Dạng ô* (AI: `opening_shape`) đổi ô chữ nhật thành bán nguyệt, vòm thấp hoặc tròn rồi mới đặt cửa, và đổi ngược lại được. Đổi cỡ ô thì cung được tính lại; bán nguyệt vẫn là bán nguyệt.
- Tag lấy theo template của file: chọn một lần trong mục *Tag theo template của công ty* (AI: `tag_map`), file sẽ nhớ. **Lưu mẫu** giữ các bộ thông số hay dùng trên máy bạn.
- Hình cửa do máy chủ tính nên cần token và mạng. Máy chủ chỉ nhận loại cửa, kích thước ô và thông số, không nhận mô hình. Loại nhôm kính là mô phỏng, không phải hệ của một hãng.

`fit_to_part` cắt hoặc kéo dài **đầu cấu kiện cho khít mặt của khối nó chạm vào**, kể cả mặt cong, dốc hay giật cấp: đố ngang dưới vòm, dầm vào cột tròn, thanh giàn vào nút, tường dưới bản thang hoặc mái dốc. Giữ nguyên id, tên, tag, vật liệu; khối bên cạnh không đổi; một lần Undo trả lại tất cả. `check_model` tự tìm các đầu còn hở (`bar_end_open`, `wall_top_open`).

`capture_view` chụp được tối đa 8 góc trong một lệnh (`views`): góc có sẵn như mặt trước, mặt bên, từ trên, bốn góc phối cảnh, hoặc camera tự đặt; mỗi góc có thể ẩn vài tag, ví dụ ẩn tường để thấy cầu thang. Camera và tag của bạn được trả lại như cũ.

`clone_entities` chép một cấu kiện từ 4 bản trở lên (con tiện, lam) thì các bản sao dùng chung một component, nên file nhẹ hơn nhiều; sửa một bản là sửa tất cả. Cụm có nhiều phần bên trong, như cả một tầng, vẫn chép thành group riêng.

`extrude_svg` dựng cấu kiện từ nét vector: AI vẽ lại mặt đứng (hoặc mặt bằng của khối gấp, khối đua) dưới dạng path SVG theo tỉ lệ thật, mỗi path kín là một cấu kiện, rồi đùn vào trong theo `depth_mm` (mặt đứng) hoặc đùn lên theo `height_mm` (mặt bằng). Cạnh vát, cung, chữ L/U giữ đúng như nét vẽ, path con bên trong thành lỗ. Khi dựng từ ảnh, AI nên cho bạn xem bản SVG và bảng cấu kiện (hình dạng mặt bằng, độ đua, vật liệu) để duyệt trước khi dựng. `check_model` có thêm mục `shapes`: nếu gần như toàn bộ cấu kiện là hộp chữ nhật, nó nhắc AI so lại với ảnh và dựng lại các khối gấp, vát, cong.

Vật liệu m_* chỉ có màu có thể được thêm texture: **Load Tag Template** có thêm lựa chọn *Add textures to colour-only m_\* materials* (AI gọi `setup_tags` với `textures: true`). Ưu tiên file `<tag>.skm` hoặc ảnh `<tag>.jpg/.png` trong thư mục materials, nếu không có thì dùng vật liệu texture có sẵn của SketchUp theo nhóm (gạch, đá marble, bê tông, gỗ, kim loại, gạch ốp, vữa, mái, đất). Vật liệu đã có texture không bị thay; kính giữ màu trong suốt.

`create_mesh` nhận thêm `smooth_edges`: danh sách cặp chỉ số đỉnh của các cạnh cần làm mịn (tối đa 1024). Chỉ các cạnh này được làm mịn, nên mặt đáy thang cong liền mà mép bậc vẫn sắc. Không có `smooth_edges` thì vẫn dùng `smooth_angle_deg` như trước.

### Remote MCP và dữ liệu dự án

Các công cụ cục bộ không cần token Remote MCP. Nếu cần công cụ lập phương án từ máy chủ, bấm nút **AI Connection** (hoặc **Extensions → AI Sketch Bridge → AI Connection…**), dán token rồi mở lại ứng dụng AI. Mục **Remote MCP settings…** cũ vẫn dùng được.

- Gateway chuyển tham số của các công cụ từ xa được phép qua HTTPS. Các công cụ này phải khai báo `readOnlyHint: true`. Thay đổi hình học diễn ra trong SketchUp.
- Tệp DXF được đọc trên máy. Kết quả đọc, thông tin mô hình hoặc ảnh chụp có thể được ứng dụng AI gửi đến nhà cung cấp. Kiểm tra quyền chia sẻ hồ sơ trước khi dùng dữ liệu khách hàng.
- Không đăng token, API key, tệp cấu hình cá nhân hoặc bản vẽ mật lên Issues.

## Cập nhật và xử lý sự cố

Chọn **Extensions → AI Sketch Bridge → Check for updates…** để mở trang tải khi có phiên bản mới. Cài `.rbz` qua **Extension Manager**, lưu công việc rồi **thoát hẳn và mở lại SketchUp**. Từ bản 1.8.2, lần đầu bấm **Start bridge** sau khi cài, plugin tự cập nhật máy chủ MCP Node.js mà ứng dụng AI đang dùng (bản do `Cai-MCP.cmd` cài vào `%LOCALAPPDATA%\AI-Sketch-Bridge\node`) cho khớp phiên bản. Plugin sẽ báo khi đã cập nhật; lúc đó **mở lại ứng dụng AI** để thấy đủ công cụ. Với bản cũ hơn, giải nén gói ZIP cùng phiên bản, chạy lại `Cai-MCP.cmd` rồi mở lại ứng dụng AI.

| Hiện tượng | Cách kiểm tra |
| --- | --- |
| Không thấy `ai-sketch-bridge` | Kiểm tra đã giải nén đủ thư mục `node`, mở ứng dụng AI ít nhất một lần, chạy lại bộ cài và xem dòng đăng ký riêng của ứng dụng. |
| Có `[OK] MCP STDIO` nhưng chưa có `[OK] SKETCHUP` | Máy chủ MCP đã trả về danh sách công cụ. Kiểm tra **Start** hoặc **Reload**, sau đó gọi lại `model_info` để xác nhận kết nối với SketchUp. |
| AI báo hết thời gian sau lệnh dựng | Xem hộp thoại xác nhận và kiểm tra mô hình trước khi gửi lại để tránh tạo đối tượng trùng. |
| `The active model changed` | Gọi lại `model_info`, xác nhận đúng tệp rồi mới tiếp tục. |
| Còn thấy phiên bản cũ | Thoát mọi cửa sổ SketchUp và mở lại. **Reload** chỉ khởi động lại kết nối. |
| AI thiếu công cụ (ví dụ `create_section`) hoặc `model_info` có `gateway_warning` | Máy chủ MCP của ứng dụng AI cũ hơn plugin. Bấm **Start bridge** một lần trong SketchUp (1.8.2 trở lên) hoặc chạy lại `Cai-MCP.cmd`, rồi mở lại ứng dụng AI. |
| AI chỉ thấy `remote_status`, thiếu các `plan_*` | Worker trả lời chậm lúc ứng dụng AI vừa mở. Từ 1.8.3 gateway tự thử lại và báo ứng dụng AI nạp lại danh sách; nếu ứng dụng không tự nạp, bấm refresh MCP server hoặc mở lại ứng dụng AI. `remote_status` cho biết số planner đang hiển thị. |
| `More than one active bridge (…)` | Nhiều cửa sổ SketchUp cùng bật bridge; thông báo liệt kê phiên bản của từng cửa sổ. Bấm **Stop** ở các cửa sổ thừa hoặc đóng chúng, chỉ giữ một. |

Khi [báo lỗi](https://github.com/kthtuan/MCP_Sketchup/issues/new), hãy ghi hệ điều hành, phiên bản SketchUp và extension, ứng dụng AI, các bước tái hiện, kết quả mong đợi và thông báo lỗi đã ẩn dữ liệu riêng tư.

<details>
<summary><strong>Cấu hình MCP thủ công và kiểm tra kết nối</strong></summary>

Với Node.js từ 18.17 trở lên, mở terminal tại thư mục đã giải nén. Dùng `--test-stdio` để kiểm tra giao thức và danh sách công cụ. Dùng `--check` khi đã mở mô hình và bật bridge, sau đó tìm dòng `[OK] SKETCHUP`.

```shell
node node/bin/ai-sketch-bridge.mjs --test-stdio
node node/bin/ai-sketch-bridge.mjs --check
```

Nếu ứng dụng hỗ trợ cấu hình JSON dạng `mcpServers`, thêm mục `ai-sketch-bridge` vào cấu hình hiện có. Thay đường dẫn mẫu bằng đường dẫn tuyệt đối trên máy. Dùng đường dẫn đầy đủ đến Node.js nếu ứng dụng không tìm thấy `node`.

```json
{
  "mcpServers": {
    "ai-sketch-bridge": {
      "command": "node",
      "args": ["C:/AI-SketchBridge/node/bin/ai-sketch-bridge.mjs"]
    }
  }
}
```

Trên macOS, cài `.rbz`, dùng Node.js và thay đường dẫn Windows bằng đường dẫn tuyệt đối đến tệp `.mjs` đã giải nén. Tệp `Cai-MCP.cmd` chỉ dành cho Windows.

Nếu đang dùng [máy chủ Python](sketchup_mcp_bridge.py), có thể chạy bằng `uv` từ thư mục chứa tệp. Chỉ đăng ký một máy chủ cho cùng tên `ai-sketch-bridge`.

```shell
uv run --with "mcp>=1.20,<2" sketchup_mcp_bridge.py
```

</details>

<details>
<summary><strong>Phát triển, kiểm thử và đóng gói</strong></summary>

[Extension Ruby](ai_sketch_bridge/main.rb) thực thi lệnh trong SketchUp. [Gateway Node.js](node/lib/gateway.mjs) cung cấp công cụ MCP. [Bộ cài Windows](windows/Cai-MCP.cmd) chạy gateway với `--install`.

Từ thư mục gốc của kho, chạy các lệnh sau với Node.js, Ruby và Python đã cài đặt.

```shell
npm test
node node/bin/ai-sketch-bridge.mjs --test-stdio
ruby tests/test_drawing.rb
ruby tests/test_curves.rb
ruby tests/test_toolbar.rb
ruby tests/test_updates.rb
ruby tests/test_joint_checks.rb
ruby tests/test_reload.rb
ruby tests/test_receipts.rb
ruby tests/test_locked_sizes.rb
python package.py
```

[package.py](package.py) kiểm tra phiên bản trong `ai_sketch_bridge.rb`, `ai_sketch_bridge/main.rb` và `package.json` trước khi tạo RBZ và ZIP trong `dist/`. README được đưa vào ZIP dưới tên `HUONG_DAN.md`. Huy hiệu **downloads** cộng lượt tải các tệp đính kèm ở bản phát hành công khai. Một người có thể tải nhiều lần. Xem [quy trình CI](.github/workflows/ci.yml) để chạy thêm kiểm thử Python và Windows. Trước khi ký, làm theo [checklist phát hành](docs/release-checklist.md): cổng chất lượng hình học [tests/sketchup_gate.rb](tests/sketchup_gate.rb) chạy trong SketchUp Desktop, sau đó thử tay từng lệnh ghi và Undo.

</details>

## English quick start

AI Sketch Bridge connects an MCP client to SketchUp Desktop on the same computer and OS account. It can read ASCII DXF drawings, create geometry and inspect the result.

1. On Windows, download the **AI_Sketch_Bridge** ZIP from [Release assets](https://github.com/kthtuan/MCP_Sketchup/releases/latest) and extract the entire archive.
2. Install the included `.rbz` in **Extension Manager**. Open a blank model and choose **Extensions → AI Sketch Bridge → Start bridge**.
3. Run `Cai-MCP.cmd`. Skip the optional Remote MCP token for local tools. Restart your AI client.
4. Ask your AI client to call `model_info` and report the active model title before making any edits. Review edit requests in SketchUp. Your AI provider may receive tool results.

[Report an issue](https://github.com/kthtuan/MCP_Sketchup/issues/new) · [Release history](https://github.com/kthtuan/MCP_Sketchup/releases)
