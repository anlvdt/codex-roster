# Audit toàn diện & Đối chiếu Upstream — Codex Roster (2026-12-13)

## 1. Phạm vi kiểm toán

- **Rust CLI / Core (`src/`)**: kiểm tra an toàn ghi file, cache token usage, giới hạn đọc session rollout, khóa lock và trạng thái test (`cargo fmt`, `cargo clippy -- -D warnings`, `cargo test`).
- **macOS SwiftUI / AppKit (`macos/NextAccount/`)**: chuyển đổi toàn bộ bề mặt điều khiển từ notch sang thanh menu macOS chuẩn (`NSStatusItem` + `NSPopover`), kiểm tra Light/Dark mode, sắp xếp tài khoản, tự động hóa Chrome DevTools riêng tư, và xử lý đa tài khoản cùng lúc.
- **Tài liệu & Bảo mật (`docs/`, `CREDITS.md`, `README.md`)**: rà soát thông tin nhạy cảm rò rỉ trong báo cáo cũ và đồng bộ tài liệu theo sản phẩm thực tế.

---

## 2. Các phát hiện và sửa lỗi trực tiếp

| Hạng mục | Phát hiện | Khắc phục |
|---|---|---|
| `src/token_usage.rs` | `save_cache` luôn ghi đè file `.codex-roster-token-usage-v1.json` qua `.tmp` cố định ngay cả khi không có file rollout nào thay đổi, và bỏ qua thư mục symlink. | Theo dõi cờ `cache_dirty` để **chỉ ghi cache khi có thay đổi**, chuyển `save_cache` sang `file_store::atomic_write(..., 0o600)`, và duyệt thư mục symlink có kiểm soát vòng lặp qua `fs::canonicalize` + `HashSet`. |
| `src/session_resume.rs` | `parse_user_session_meta` giới hạn theo số dòng (`MAX_META_LINES = 8`) nhưng chưa chặn số byte của dòng đơn quá lớn. | Bọc `File` bằng `file.take(MAX_META_BYTES)` (`256 KiB`) và thêm test đơn vị `parse_user_session_meta_caps_oversized_single_line`. |
| `docs/audit-2026-10-18/` | Còn sót một số địa chỉ email cá nhân thật trong `IMPLEMENTATION-STATUS.md` và `VERIFICATION.md`. | Ẩn danh hóa toàn bộ về định dạng `@example.invalid`. |
| `AccountStore.swift` | `AccountSortMode` khai báo `planThenQuota` và `quotaThenPlan` nhưng `sortedAccounts` chạy cùng một nhánh; `saveEnrollOnlyAccount` không hiện toast xác nhận khi thêm xong. | Thêm `AccountSortMode.sortAccounts(_:mode:)` xử lý đúng từng chế độ (thêm `soonestReset`), và bổ sung `showToast` ở đường enroll-only. |
| `ChromePrivateLogin.swift` | `--remote-allow-origins=*`, thiếu timeout ở `webSocket.receive()`, chưa throttle JS submit dẫn đến có thể bấm lặp mỗi 700ms, và chưa có cảnh báo Challenge/CAPTCHA hay hỗ trợ Phone CDK. | Siết `--remote-allow-origins=http://127.0.0.1:<port>`, đặt quyền `0700`/`0600`, thêm `receiveWithTimeout` (3s), throttle submit theo trang, điền gộp `email+password` khi cùng xuất hiện, phát hiện trang `manual-challenge` (dừng click để người dùng giải thủ công), và tự mở tab Phone CDK khi OpenAI yêu cầu SMS/điện thoại. |
| Dead code | `AccountToolbar.swift`, `PrismArcGauge`, `PrismFilamentBar`, cùng các file notch sau khi bỏ tai thỏ (`NotchWindow.swift`, `NotchGeometry.swift`, `NotchHoverIntent.swift`, `PrismFilamentView.swift`). | Xóa bỏ hoàn toàn và di chuyển `PrismBankedResetCountBadge` sang `PrismGauges.swift`. |

---

## 3. Đối chiếu mã nguồn mở tham khảo (Upstream Review — 12/2026)

Kiểm tra các bản phát hành mới nhất trên GitHub tại thời điểm `2026-12-13` (không sao chép mã nguồn hay tài sản trực quan; triển khai lại độc lập):

| Dự án | Phiên bản mới nhất | Học hỏi & áp dụng vào Codex Roster |
|---|---|---|
| `steipete/CodexBar` | `v0.86.0` (2026-12-09) | Trải nghiệm thanh menu bản địa (icon + % gọn + tooltip đa dòng + tùy chọn hiển thị), sắp xếp theo **Reset sớm nhất**, bỏ qua ghi cache khi dữ liệu không đổi, và duyệt symlink an toàn. |
| `farion1231/cc-switch` | `v4.0.53` (2026-12-12) | Thanh đánh dấu **tiến độ thời gian (pace marker)** trên thanh quota để biết tốc độ đốt quota nhanh hay chậm so với thời gian còn lại tới lúc reset. |
| `Ducksss/codex-profiles` | `v1.5.0` (2026-12-10) | Menu bar gọn theo nhóm, tách biệt trạng thái profile và thao tác xóa/cất an toàn. |
| `getagentseal/codeburn` | `v0.9.28` (2026-11-08) | Củng cố thông tin dự báo thời điểm cạn quota trong popover. |
| `jlcodes99/cockpit-tools` | `v1.5.10` (2026-12-09) | Phân tách rõ bảng cấu hình thêm tài khoản và thông báo lỗi từng bước rõ ràng. |

---

## 4. Kiến trúc mới: Thanh Menu + Smart Multi-Account Parser

1. **Thanh menu macOS chuẩn (`MenuBarPopoverController.swift`)**:
   - `NSStatusItem` biến thiên độ rộng hiển thị icon trạng thái + `%` (`5h & Tuần %` / `Chỉ %` / `Chỉ biểu tượng`), tooltip chi tiết.
   - Chuột trái / `⌃⌥R`: mở `NSPopover` (hỗ trợ Light & Dark Mode, 1 cột `480pt` hoặc mở rộng 2 cột `780pt`, ghim mở liên tục `⌘P`, tự ghim khi đang switch).
   - Chuột phải: menu ngữ cảnh nhanh (Mở bảng điều khiển, Thêm tài khoản…, Làm mới tất cả quota, Vận hành, Cài đặt, Giới thiệu, Thoát).
   - `RosterWindowManager` mở các cửa sổ `Bảng điều khiển`, `Thêm tài khoản`, `Đăng nhập lại`, `Sửa tài khoản` bằng `NSWindow` AppKit độc lập, tránh lỗi `@Environment(\.openWindow)` trong app `.accessory`.
2. **Nhận diện & Thêm nhiều tài khoản (`BulkAccountParser.swift`, `BulkAccountEnrollment.swift`, `AddAccountsView.swift`)**:
   - Tự phân tích văn bản dán vào (hỗ trợ tiêu đề `Tài khoản 1..N`, link `phone.cdkfast.com/cdk/...`, các dòng `1. email|password|2fa.live`, tab/semicolon/colon, và khối key-value song ngữ).
   - Bảo toàn mật khẩu chứa ký tự đặc biệt (`@`, `&`, `!`, `#`, `*`, `^`, `%`) không bị nhận nhầm thành email; ghép link Phone CDK theo chỉ số hoặc thứ tự; phát hiện trùng lặp trong lô và với roster hiện có.
   - Chạy đăng nhập tuần tự từng tài khoản qua tab Chrome Incognito cô lập (`CODEX_HOME` tạm, không đụng `~/.codex` live), hiển thị mã TOTP 2FA live và tự mở tab Phone CDK khi OpenAI hỏi SMS.
