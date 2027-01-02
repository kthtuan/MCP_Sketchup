# AI Sketch Bridge — SketchUp MCP Server by kthtuan

[![Latest release](https://img.shields.io/github/v/release/kthtuan/MCP_Sketchup?label=release)](https://github.com/kthtuan/MCP_Sketchup/releases/latest)
[![Release asset downloads](https://img.shields.io/github/downloads/kthtuan/MCP_Sketchup/total?label=downloads)](https://github.com/kthtuan/MCP_Sketchup/releases)
[![GitHub stars](https://img.shields.io/github/stars/kthtuan/MCP_Sketchup?style=flat)](https://github.com/kthtuan/MCP_Sketchup/stargazers)
[![CI](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kthtuan/MCP_Sketchup/actions/workflows/ci.yml)

**Tiếng Việt** · [English](README.en.md)

**[Tải bộ cài](https://github.com/kthtuan/MCP_Sketchup/releases/latest)** · [Wiki](https://github.com/kthtuan/MCP_Sketchup/wiki) · [Báo lỗi](https://github.com/kthtuan/MCP_Sketchup/issues/new)

**AI Sketch Bridge** là MCP server và extension cho **SketchUp Desktop**, do [kthtuan](https://github.com/kthtuan) phát triển tại repo chính thức [kthtuan/MCP_Sketchup](https://github.com/kthtuan/MCP_Sketchup). Plugin kết nối SketchUp với ứng dụng AI qua **Model Context Protocol (MCP)** để đọc bản vẽ DXF, dựng mô hình 3D và đo lại kích thước trong mô hình đang mở. Theo mặc định, bạn duyệt các thay đổi ngay trong SketchUp.

Bộ cài hỗ trợ cấu hình MCP cho Codex, Claude Desktop và Antigravity. Hai bảng thư viện cửa và hatch mặt cắt cũng dùng được trực tiếp trong SketchUp, không cần qua AI. Website: [KTS Data](https://ktsdata.com).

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
| ![Load Tag Template](ai_sketch_bridge/ui/icons/tags_24.png) **Load Tag Template** | Nạp bộ tag IFC4 có sẵn hoặc template công ty (`.xlsx`, `.csv`, `.json`), tạo vật liệu `m_*` còn thiếu. |
| ![Section Hatch](ai_sketch_bridge/ui/icons/hatch_24.png) **Section Hatch** | Chọn mẫu hatch, tỷ lệ và màu cho từng vật liệu trên mặt cắt rồi dựng lại các mặt cắt đã chọn. |
| ![2D Technical Look](ai_sketch_bridge/ui/icons/look2d_24.png) **2D Technical Look** | Chuyển scene đang mở sang đen trắng (Hidden Line) mà vẫn giữ hatch và chữ; bấm lần nữa để về màu. Menu có lệnh chuyển mọi scene 2D cùng lúc. |
| ![Doors and Windows](ai_sketch_bridge/ui/icons/doors_24.png) **Doors and Windows** | Mở **Thư viện cửa**: chọn loại cửa rồi bấm vào ô trên tường, hoặc đổi loại cửa đã dựng. Các loại có sẵn cần token máy chủ; cửa `.skp` của công ty thì không. |
| ![2D Plan](ai_sketch_bridge/ui/icons/plan_24.png) **2D Plan** | Mở **Bảng vẽ 2D**: vẽ tường, cột, dầm, sàn, cửa trên mặt bằng, SketchUp hiện 3D theo từng nét (tắt **3D theo nét vẽ** thì bấm **Dựng 3D**). Di chuột thấy ngay khoảng cách tới trục, tường gần nhất, gõ `1000,500` rồi Enter để đặt điểm đầu; **Tab** đổi nét vẽ giữa đường giữa, mép ngoài, mép trong của tường; **R** vẽ bốn tường từ hai góc, gõ `6000,4000` để đúng cỡ. Chọn một tường hoặc cửa rồi bấm vào số đo trên bản vẽ để nhập số mới. Mỗi công cụ có phím tắt ghi bên cạnh, **Ctrl+Y** làm lại. Công cụ nằm cột bên trái, trục X đỏ và Y xanh trùng với SketchUp. **Mặt cắt**: vẽ đường cắt, bấm **Cắt trong SketchUp** để có section tô hatch, **Tạo scene** khi cần đưa sang LayOut. **Khung crop**: khung mặt bằng kéo, co giãn, xoay được, báo sẵn cỡ khung nhìn LayOut theo tỷ lệ in. **Lấy section trong file** đưa section đã đặt sẵn vào bảng để crop và tô hatch. Bảng và 3D theo nhau: dời, kéo dài, đổi dày, chép hoặc xóa tường, cột, dầm, sàn, ô cửa trong 3D thì bảng cập nhật theo và giữ loại; khối bảng chưa vẽ được (tường xoay xiên, đỉnh dốc) thì giữ nguyên và hỏi trước khi dựng. Mở file đã có nhà mà chưa có bản vẽ 2D thì bảng đọc tường, cột, dầm, sàn, cửa từ mô hình để bạn bấm **Nhận**; khối cũ giữ nguyên, không vẽ chồng. Chỉ dựng lại khối đã đổi. **Bản vẽ lót** nhận DXF, DWG, PDF, PNG, JPG: nét vẽ bắt vào nét DXF, DWG, và **Đọc tường, cửa** dựng nháp từ các nét đó. File DXF, DWG có nhiều mặt bằng thì bảng liệt kê từng mặt bằng, điền tầng theo tên và xếp chồng các tầng theo cột, tường. Ô tầng nhận Hầm B1, Trệt, Tầng 2, 5-33, Mái; mặt bằng bị sót thì bấm **Thêm mặt bằng bị sót** rồi khoanh tay. Mặt bằng dùng cho từ 4 tầng liền nhau thành một tầng điển hình, vẽ một lần rồi bấm **Chép 3D lên các tầng còn lại**. |
| ![Start](ai_sketch_bridge/ui/icons/start_24.png) **Start** | Kết nối ứng dụng AI với mô hình đang mở. |
| ![Stop](ai_sketch_bridge/ui/icons/stop_24.png) **Stop** | Ngắt kết nối và tắt tự động duyệt. |
| ![Reload](ai_sketch_bridge/ui/icons/reload_24.png) **Reload** | Khởi động lại kết nối khi AI không nhận được phản hồi. |
| ![Auto-approve](ai_sketch_bridge/ui/icons/auto_24.png) **Auto-approve** | Tự duyệt chỉnh sửa trong 30 phút, 2 giờ hoặc 8 giờ cho file đang mở. Khối do chính lượt đó dựng và chưa ai sửa thì xóa không hỏi; xóa khối khác và phép Boolean vẫn cần xác nhận. |

**Làm việc với AI ở đâu.** Từ bản 1.8.5 plugin **không còn khung chat trong SketchUp**. Hãy trò chuyện với AI trong ChatGPT, Antigravity hoặc Claude (hay ứng dụng AI khác có MCP): các ứng dụng này nhớ cả cuộc trò chuyện, xem được ảnh và gọi đủ công cụ, còn khung chat cũ quên sau mỗi tin nhắn. Khi nâng cấp, plugin xoá API key trực tiếp mà khung chat cũ đã lưu (không còn dùng); token máy chủ giữ nguyên.

**Quyền chỉnh sửa.** Khi làm trên hồ sơ thật, hãy lưu một bản sao và giữ chế độ xác nhận từng lệnh. Tự động duyệt sẽ tắt khi chuyển mô hình, dừng hoặc tải lại bridge.

## Từ mặt bằng DXF đến mô hình 3D

`read_drawing` đọc **DXF dạng ASCII** và **DWG** trên máy, tối đa 64 MB. Máy có AutoCAD thì plugin tự nhờ AutoCAD đọc DWG, giữ được chữ và kích thước. Máy không có thì SketchUp đọc và mất phần chữ; cần tên phòng, tên tầng thì lưu một bản sang DXF ASCII. Công cụ chưa đọc trực tiếp PDF hoặc DXF nhị phân.

1. **Cho công cụ tự nhận diện.** Thay đường dẫn dưới đây bằng đường dẫn thực trên máy.
   > Đọc `C:\DuAn\MatBang.dxf` bằng `read_drawing` ở chế độ `recognize`. Cho tôi xem số tường, cửa đi, cửa sổ, cột, kích thước nhà và mọi mục trong `check`. Chưa dựng.

   Công cụ tìm tường thẳng, cửa đi, cửa sổ, cột và tên phòng từ nét vẽ. Nếu một file có nhiều mặt bằng, công cụ liệt kê từng mặt bằng, đoán tầng theo tên và tính vị trí để các tầng chồng khớp nhau; bạn xác nhận lại. Kết quả là **bản nháp**: chưa đọc tường cong, cầu thang và tường xiên lẻ; chiều cao phải lấy từ mặt cắt hoặc do bạn cho biết.
2. **Duyệt và sửa.** Trả lời các mục chưa chắc, ví dụ khoảng hở không có ký hiệu cửa, hoặc layer nào là tường. Với phần công cụ chưa đọc, dùng `extract` cho vùng cần xem.
3. **Dựng thử một phòng.** Dùng `inspect_entities` đối chiếu kích thước với bảng đã duyệt. Nếu `truncated` là `true`, hãy chia nhỏ vùng đọc hoặc lọc layer trước khi kết luận dữ liệu đã đủ.

<details>
<summary><strong>Ví dụ nâng cao · Mặt đá bo góc R35, tag và kiểm tra va chạm</strong></summary>

- **Mặt đá R35.** Dùng `model_info` lấy `model_token` cho mô hình hiện tại. Gọi `create_extrusions` với `profiles` từ [Mat_da_R35.json](examples/Mat_da_R35.json) (trong gói ZIP, tệp nằm cạnh `Cai-MCP.cmd`). Kết quả dự kiến là mặt đá 2500 × 800 × 45 mm, đáy ở cao độ 705 mm, mặt trên ở 750 mm. Biên dạng mẫu dùng 52 đỉnh để xấp xỉ bốn góc bo.
- **Tag.** Ưu tiên tag có sẵn. Với tệp trống, dùng `setup_tags` với `ifc_bim` (mọi lớp cấu kiện IFC4, xếp theo thư mục bộ môn như `(A) ARCHITECTURAL`, `(S) STRUCTURAL`, `@ MATERIALS`) hoặc `ifc_compact` (chỉ phần nhà). Tên cấu kiện theo lớp của IFC4 (ISO 16739-1), chữ đầu và dấu gạch nối như `A-DOOR` theo US National CAD Standard. Nếu quen cách viết `A. DOOR`, `3. LEVEL 1`, `!grid`, chọn ở ô **Tag names** của **Load Tag Template** hoặc dùng `naming: "dot"`; tag được đổi tên tại chỗ, đổi ngược lại được. Công cụ dựng nhận cả hai cách viết và dùng đúng tag đang có trong tệp. Ví dụ phân cấp từ ngoài vào trong là tầng `LVL-01` → tường `A-WALL` → lớp vật liệu `m_brick#1`.
- **Template văn phòng.** Bấm nút **Load Tag Template** (biểu tượng thẻ tag) trên thanh công cụ AI Sketch Bridge, hoặc vào menu, rồi chọn **Import Company Template** để nạp `.xlsx`, `.csv` hoặc `.json`. Hộp thoại hỏi thêm có tạo vật liệu `m_*` còn thiếu hay không. Với bảng tính, đặt tiêu đề `Tag` hoặc `Name` trong 20 dòng đầu. Có thể thêm `Folder`, `Color`, `Dash` và `IFC`.
- **Va chạm.** Dùng `check_clashes` cho nhóm khối đặc. Nếu kết quả ghi `bounds_only`, hai hộp bao có thể chồng nhau dù hình học không giao nhau. Kiểm tra các cặp nghi vấn bằng `inspect_entities` hoặc `capture_view`. Phép đo giao khối chính xác cần SketchUp Pro có hỗ trợ phép giao solid.

</details>

## Thư viện cửa

Bấm **Doors and Windows** trên thanh công cụ. Bảng có ba tab: **Cửa đi**, **Cửa sổ, vách, lam** (gồm cả gạch kính, gạch bông gió và lam trang trí) và **Cửa công ty**.

- **Đặt cửa mới**: chọn loại, bấm **Bấm vào mô hình**, rồi bấm vào ô cửa. Giữ Shift khi bấm để đặt cho mọi ô cùng kích thước. Bấm lên tường trống thì plugin khoét ô và dựng cửa cùng lúc.
- **Đặt đúng khoảng cách**: khi rê chuột trên tường, hai bên ô hiện khoảng cách tới đầu tường, góc tường hoặc ô bên cạnh. Gõ số rồi Enter để sửa khoảng cách màu đỏ, **Tab** để đo từ đầu kia, gõ `=` để đặt giữa. Bấm chuột hoặc Enter lần nữa để dựng.
- **Đổi hướng cửa**: phím **← →** chọn bên bản lề, **↑ ↓** chọn mặt tường và phía mở; chiều mở hiện ngay trên mặt sàn trước khi bấm. Với cửa đã dựng thì chọn cửa rồi bấm **Đổi bên bản lề** hoặc **Đổi mặt tường** ở cột Thông số.
- **Tường bẻ góc** vẽ thành một khối (chữ L, chữ U, tường có nhánh, tường khép kín) đặt cửa được trên từng đoạn thẳng. Ô không đi qua góc tường; đoạn tường cong chưa dùng được.
- **Đổi cửa đã dựng**: bấm **Chọn cửa trong mô hình** và chọn cửa, kể cả cửa nằm trong nhiều lớp group. Đổi loại hoặc thông số rồi bấm **Áp cho phần đang chọn**.
- **Kích thước lấy theo ô trên tường.** Khung, cánh và tay nắm không bị kéo giãn. Ô có thể là chữ nhật, vòm hoặc tròn.
- **Cửa công ty**: chỉ hiện các mẫu đã chuyển xong, sẵn sàng đặt. Bấm **Nạp từ file .skp…** để mở bảng bên phải và chọn một file bất kỳ; file có nhiều cửa được tách ra từng cửa. Chuyển bằng plugin (**Dùng theo chuẩn** dựng lại bằng loại gần nhất, **Giữ nguyên hình** cắt riêng và làm sạch), hoặc **Nhờ AI xem**: ứng dụng AI đang kết nối xem hình rồi chuyển bằng `cover_doors`. File gốc chỉ được đọc trên máy; chỉ khi bấm Nhờ AI thì hình của các mẫu đó mới gửi cho ứng dụng AI. **Đổi nơi lưu** sang ổ mạng để cả công ty dùng chung mẫu.

Hình cửa trong hai tab đầu do máy chủ tính nên cần token và mạng. Máy chủ chỉ nhận loại cửa, kích thước ô và thông số, không nhận mô hình. Loại nhôm kính là mô phỏng, không phải hệ của một hãng.

Hướng dẫn đầy đủ: [Thư viện cửa](https://github.com/kthtuan/MCP_Sketchup/wiki/Thu-vien-cua).

## Mặt cắt và Section Hatch

Section Fill gốc của SketchUp chỉ tô một màu. Plugin dựng mặt cắt thật và tô hatch theo từng vật liệu, dùng được cho cả section plane bạn tự đặt. Section plane phải nằm ở gốc mô hình; plane nằm trong group chưa tô được.

1. Gắn tag vật liệu `m_*` (ví dụ `m_brick#1`) cho từng lớp nếu muốn mặt cắt tách đúng lớp. Phần chưa có tag `m_*` được gom theo tag cấu kiện và vật liệu SketchUp.
2. Bảo AI chạy `check_model` để tìm khối hở, vì khối hở không dựng được mặt cắt.
3. Đặt section plane, hoặc bảo AI gọi `create_section`.
4. Bấm **Section Hatch**, đánh dấu section cần tô, chọn mẫu, tỷ lệ và màu, rồi bấm **Apply to ticked sections**. Sau khi sửa mô hình, bấm lại hoặc bảo AI gọi `update_section`.

Hatch và chữ ghi chú được gắn cả vào tag `HATCH_…`, nên vẫn hiện khi style là Hidden Line có bật Color by Tag. Nút **2D Technical Look** chuyển scene sang style này. Việc tạo tag có hình chỉ chạy trên Windows; trên macOS hatch chỉ hiện ở style có màu. Mặt cắt của bản cũ được gắn tag ở lần bấm nút đầu tiên.

Trong LayOut, đặt khung nhìn ở chế độ **Hybrid** hoặc **Raster**; chế độ Vector làm mất hatch. Xuất thẳng PDF 2D từ SketchUp cũng chỉ còn nét, nên hãy in hồ sơ qua LayOut. Trích đoạn, nét cắt theo tỷ lệ in, nhiều scene từ một lần cắt và bảng KEY: xem [Mặt cắt và hatch](https://github.com/kthtuan/MCP_Sketchup/wiki/Mat-cat-va-hatch).

## Công cụ MCP

Plugin có **40 công cụ cục bộ** trong [máy chủ Node.js](node/lib/gateway.mjs). Cách dùng và giới hạn của từng công cụ: [Công cụ MCP](https://github.com/kthtuan/MCP_Sketchup/wiki/Cong-cu-MCP).

| Công việc | Công cụ |
| --- | --- |
| Xem thông tin mô hình | `model_info`, `list_materials`, `list_extensions` |
| Tìm, chọn, đo và chụp góc nhìn | `list_entities`, `select_entities`, `inspect_entities`, `capture_view` |
| Đọc bản vẽ và kiểm tra mô hình | `read_drawing`, `check_clashes`, `check_model` |
| Mặt cắt và hồ sơ LayOut | `create_scene_set`, `create_build_scenes`, `annotate_plans`, `create_section`, `update_section`, `create_key_board` |
| Dựng hình | `create_walls`, `create_finishes`, `create_boxes`, `create_extrusions`, `extrude_svg`, `create_curves`, `create_mesh`, `follow_me` |
| Chỉnh sửa | `edit_openings`, `place_doors`, `fit_to_part`, `boolean_solid`, `transform_entities`, `clone_entities`, `delete_entities` |
| Tổ chức mô hình và thư viện | `hide_seams`, `group_entities`, `apply_materials`, `place_component`, `place_entourage`, `setup_tags` |
| Hồ sơ dự án và đọc ảnh | `save_project`, `read_project`, `crop_image` |
| Nội thất, thiết bị từ thư viện của bạn | `find_objects`, `place_objects` |
| Mẫu cửa của công ty | `cover_doors` |
| Bảng vẽ 2D dùng chung với AI | `read_plan2d`, `edit_plan2d` |
| Script Ruby (tắt sẵn) | `run_ruby` |

Các điểm nên biết trước khi giao việc cho AI:

- **Dựng cả nhà bằng `create_walls`.** Toàn bộ tường, cột, dầm và sàn được dựng trong một lệnh, lỗ cửa khoét sẵn. Khi có dầm hoặc sàn, các cấu kiện tự cắt nhau: cột chạy suốt, dầm dừng ở mặt cột, sàn chia thành từng ô nằm giữa các dầm, tường dừng dưới dầm hoặc sàn. Móng, dầm móng, bê tông lót, gạch chân tường và lanh tô cũng là khối riêng; kích thước lấy từ bản kết cấu hoặc từ bạn. Phương án được giữ trong file `.skp`, nên `check_model` luôn so lại được từng cấu kiện và lỗ cửa.
- **Lớp hoàn thiện theo từng phòng bằng `create_finishes`.** Sàn, gạch ốp, trần và đá ngoài là khối riêng, tách khỏi tường, dầm, sàn. AI chỉ cần chỉ một điểm trong phòng, plugin tự tìm đường bao, chừa cửa, lỗ thang và dầm, rồi trả về diện tích từng phòng.
- **Ẩn đường chia khi làm phối cảnh bằng `hide_seams`** (hoặc menu **Hide Seam Lines**). Nét chia giữa cột, dầm, sàn, tường cùng mặt phẳng, cùng màu được chuyển sang tag `A-SEAM` và tắt đi; khối giữ nguyên, bật tag là nét hiện lại.
- **Hoa văn đúng cỡ viên.** `pattern` trong vật liệu vẽ gạch, đá, gỗ, ngói theo đúng kích thước viên, mạch và màu bạn cho, không cần file ảnh. Muốn dùng ảnh sản phẩm thật thì để ảnh vào `~/.ai_sketch_bridge/materials/` và ghi cỡ ảnh.
- **Tạo cả bộ scene bằng `create_scene_set`.** Mặt bằng từng tầng, mái, bốn mặt đứng, các mặt cắt bạn chỉ và góc nhìn bên ngoài. Mỗi mặt cắt có hai scene: một bản phẳng cho hồ sơ và một bản phối cảnh cùng vị trí cắt. Mô hình thay đổi thì gọi lại, scene giữ nguyên và mặt cắt được vẽ lại. Đừng Ctrl+Z ngay sau lệnh này: SketchUp 2025 sẽ không lưu được file nữa. Plugin để sẵn một bản sao có đủ scene cạnh file.
- **Tách nhà theo trình tự thi công bằng `create_build_scenes`.** Mỗi bước một scene, từ bê tông lót, móng, khung từng tầng, tường và lanh tô đến hoàn thiện, cửa, lan can; thêm một bộ scene xem riêng từng loại cấu kiện. Phần kết cấu được tô mỗi loại một màu, tắt bằng menu **Build Step Colors**.
- **Trục, kích thước và tên phòng trên mặt bằng bằng `annotate_plans`.** Plugin tự đặt chuỗi kích thước quanh nhà (lỗ cửa, trục, phủ bì), ghi tên phòng và tự đo diện tích. AI chỉ cần tên trục, tên phòng và vị trí chữ đọc từ bản vẽ. Nét và chữ đúng cỡ ở tỷ lệ in bạn chọn, và chỉ hiện ở scene mặt bằng của tầng đó. Cung mở cửa (cửa đặt bằng `place_doors`), vị trí mặt cắt và cao độ sàn được đọc từ mô hình; hướng lên thang và cửa khác do AI đọc từ bản vẽ.
- **Đặt nội thất, thiết bị từ thư viện của bạn.** Chọn thư mục `.skp` một lần ở menu **Object Library…**. AI tìm mẫu bằng `find_objects` theo loại, kích thước và hình, rồi `place_objects` đặt lưng mẫu vào sát tường bạn chỉ, trên sàn hoàn thiện, và báo khi đồ chắn cửa hoặc chồng nhau. File có ký hiệu 2D thì mặt bằng hiện ký hiệu, các scene khác hiện khối. File gốc chỉ được đọc.
- **Làm tiếp ở cuộc trò chuyện khác bằng hồ sơ dự án.** `save_project` lưu kích thước đã đọc, giả định, câu trả lời của bạn và tiến độ vào file `.skp`. Mở chat mới thì bảo AI gọi `read_project` trước.
- **Tránh dựng trùng khi lệnh quá thời gian.** Thông báo lỗi có mã lệnh; AI gọi `model_info` với `receipt_id` để biết lệnh đã chạy chưa.
- **`run_ruby` tắt sẵn.** Script chạy với toàn bộ quyền của bạn và SketchUp không cô lập được, nên chỉ duyệt code bạn hiểu. Trong 30 phút đầu sau khi bật **Auto-approve**, script chạy mà không hỏi. Chi tiết: [An toàn và hồ sơ dự án](https://github.com/kthtuan/MCP_Sketchup/wiki/An-toan-va-ho-so-du-an).

### Remote MCP và dữ liệu dự án

Các công cụ cục bộ không cần token Remote MCP, trừ `place_doors` với các loại cửa trong thư viện. Nếu cần thư viện cửa hoặc công cụ lập phương án (`plan_*`) từ máy chủ, bấm nút **AI Connection** (hoặc **Extensions → AI Sketch Bridge → AI Connection…**), dán token rồi mở lại ứng dụng AI. Mục **Remote MCP settings…** cũ vẫn dùng được.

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

Từ thư mục gốc của kho, chạy các lệnh sau trong Git Bash, macOS hoặc Linux, với Node.js, Ruby và Python đã cài đặt.

```shell
npm test
node node/bin/ai-sketch-bridge.mjs --test-stdio
for f in tests/test_*.rb; do ruby "$f" || break; done
python package.py
```

[package.py](package.py) kiểm tra phiên bản trong `ai_sketch_bridge.rb`, `ai_sketch_bridge/main.rb` và `package.json` trước khi tạo RBZ và ZIP trong `dist/`. README được đưa vào ZIP dưới tên `HUONG_DAN.md`, bản tiếng Anh là `GUIDE_EN.md`. Huy hiệu **downloads** cộng lượt tải các tệp đính kèm ở bản phát hành công khai. Một người có thể tải nhiều lần. Xem [quy trình CI](.github/workflows/ci.yml) để chạy thêm kiểm thử Python và Windows. Trước khi ký, làm theo [checklist phát hành](docs/release-checklist.md): cổng chất lượng hình học [tests/sketchup_gate.rb](tests/sketchup_gate.rb) chạy trong SketchUp Desktop, sau đó thử tay từng lệnh ghi và Undo.

</details>

Hướng dẫn tiếng Anh: [README.en.md](https://github.com/kthtuan/MCP_Sketchup/blob/main/README.en.md) · [Lịch sử phát hành](https://github.com/kthtuan/MCP_Sketchup/releases)
