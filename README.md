# Codex Roster

Codex Roster manages Codex accounts, quota and session continuity from the macOS menu bar. Existing storage, Keychain and CLI identifiers are retained.

Native macOS account roster, quota monitor, and safe switcher for OpenAI / Codex.

[English](#english) · [Tiếng Việt](#tiếng-việt)

> Codex Roster is a local-first, independent macOS app for managing Codex accounts and quota. It is not affiliated with, endorsed by, or reviewed by OpenAI.

> “Codex”, “ChatGPT”, “OpenAI”, and related marks belong to OpenAI and are used only to describe compatibility. See the [OpenAI brand guidelines](https://openai.com/brand/).

> **Platform:** macOS only. Windows and Linux support has been removed.

## English

### What it does

- Save, label, archive, restore, and safely switch OpenAI / Codex account snapshots.
- Show the active account's quota directly in the macOS menu bar (`5h & Weekly %`, `Primary %`, or icon-only) with a popover switchboard (`⌃⌥R` to toggle, right-click for quick menu, Light & Dark Mode adaptive) and time-progress pace markers on quota bars.
- **Bulk Smart-Paste & Single Add** in isolated Chrome Incognito tabs: paste raw multi-account text drops containing numbered sections (`Tài khoản 1..N`), `phone.cdkfast.com` links, and `email|password|2fa.live` lines to automatically parse Email, Password, TOTP secret, and Phone CDK links, then enroll accounts sequentially without touching your live session. Credentials stay in memory only and are never written to the roster.
- **Add account** offers an explicit choice at add time:
  - **Add only · don’t switch** — signs in under an isolated `CODEX_HOME` via a fresh Chrome private tab, imports `auth.json` into the roster, and leaves live `~/.codex` / ChatGPT Desktop on the current account (no Desktop quit, no web-session clear, no activate, no auto-resume of the new row).
  - **Add & switch** — backs up the live session, runs `codex login` against `~/.codex` in a fresh Chrome private tab (may quit Desktop only when login ports 1455/1457 are busy), and leaves the new credential as the live session.
- Close and relaunch ChatGPT/Codex Desktop after a confirmed account switch.
- Refresh local Codex token statistics, public OpenAI Status, and the public [Codex Reset outlook](https://codex-resets.com/).
- Sync usage to [VibeCafe](https://vibecafe.ai/) via the optional [`@vibe-cafe/vibe-usage`](https://github.com/vibe-cafe/vibe-usage) collector; its token and estimated-cost statistics remain separate from OpenAI quota/banked-reset credits.
- When VibeCafe is configured, Roster automatically syncs every 30 minutes and shows the official 7-day API totals (tokens, estimated cost, sessions, and active time) in Status. The collector is fetched through `npx` from a pinned version (`@vibe-cafe/vibe-usage@0.13.2`); set `CODEX_ROSTER_VIBE_USAGE_BIN` to an absolute path of a pre-installed collector to avoid the runtime download entirely.
- Offer Vietnamese and English; the UI follows the Mac language by default, with an explicit Tiếng Việt / English switch.

### Quota and automatic switching

`GPT Free`, `GPT Plus`, and `GPT Pro` identify the ChatGPT plan. They do not imply a fixed Codex quota. Codex Roster displays the quota/reset windows returned for the signed-in account.

Codex exposes two independent usage windows: `primary_window` is the rolling **5-hour** allowance and `secondary_window` is the **weekly** allowance. Roster labels and displays both instead of collapsing them into one percentage. An account is immediately usable only while every reported window still has quota; a healthy 5-hour window does not override an exhausted weekly limit, and vice versa.

**Auto-switch when quota is exhausted** is opt-in. It refreshes the active Codex account (`~/.codex`), prefers candidate quota cached within about 15 minutes, and revalidates the chosen candidate on apply (`--account-id`). It switches only when the active account is at `0%` and another saved account has usable quota in every reported window. On macOS, it waits while the active ChatGPT session is still writing Codex rollout events; once idle, it closes Desktop, applies the new `~/.codex` session, then relaunches Desktop so the UI matches Roster. If every account is exhausted, it leaves the current session untouched.

A banked rate-limit reset is reported separately from immediately usable quota. Roster identifies the account and reset count instead of silently consuming an irreversible reset or switching to an account that is still at `0%`; redeem the reset explicitly in Codex, then the next background check can use the refreshed quota.

The Overview groups every account into one of five states and leads with the single next action worth taking (switch, redeem a banked reset, sign in again, retry a quota read, or nothing at all):

| State | Meaning |
| --- | --- |
| **Needs action** | Sign-in expired, local recovery required, or a quota read failed. |
| **In use** | The current `~/.codex` session. |
| **Ready** | Session healthy and quota available — switchable right now. |
| **Resting** | Out of quota, waiting to reset. Still switchable when it holds a banked reset to redeem in Codex. |
| **Archived** | Set aside and excluded from auto-switch. |

The sidebar signals, the Overview banner, and the account board all read from the same state, so they can never disagree. Accounts can be sorted by remaining quota, ChatGPT plan (Pro → Plus → Free), soonest reset, display name, or email. The menu-bar popover shows quick-switch candidates using the same sort order.

### Backup and recovery

- **File → Export backup…** creates a password-encrypted `.codexroster` file for transfer or off-device storage. The password is never stored by the app.
- The app automatically retains the latest five full local snapshot backups. They are encrypted with a random key stored in a `0600` file inside the app data directory (`keys/local-snapshot-key-v1.key`, `keys/automatic-backup-key-v1.key`), with a redundant Keychain copy used as a migration source, so they can restore saved sessions on this same Mac.
- **What that protects:** off-device exposure (a copied backup file is useless without the key) and other macOS users. **What it does not protect:** a process already running as your macOS user, which can read the key file and the snapshots. Treat the app data directory as sensitive, and prefer the password-encrypted export for anything that leaves this Mac.
- Use **Automation → Restore saved sessions** after local data loss. This replaces the current roster after confirmation.

#### macOS Keychain prompt

macOS may show a dialog such as:

> `codex-roster` / `Codex Roster` / `codex_roster-<hash>` wants to use your confidential information stored in **"com.codexroster.app"** in your keychain.

That is expected. Codex Roster keeps the local encryption key for saved snapshots and automatic backups in a private key file, and keeps a redundant copy in the Keychain item `com.codexroster.app` (used to migrate keys from older builds). The helper CLI inside the app (and local `cargo test` / `cargo run` binaries, which may appear as `codex_roster-<hash>`) may read that item while migrating. The dialog is from macOS, not a third-party login page.

- Choose **Allow** or **Always Allow** after confirming the Keychain item name is `com.codexroster.app`.
- **Deny** is safe when the key file already exists: the app reads the file first. Deny it and, if a migration is pending, older snapshots stay encrypted until access is granted.
- Codex Roster never asks for your OpenAI password through this dialog; enter your Mac login Keychain password only if macOS requests it.

Never share a snapshot file, password, browser cookie, access token, or refresh token.

### Add account modes (edge cases)

| Mode | Live `~/.codex` | Desktop | New row becomes active? |
| --- | --- | --- | --- |
| **Add only · don’t switch** | Untouched (login uses a temporary `CODEX_HOME`, then `import-json`) | Left running; never quit / never clear web session | No — activate only if you ask later |
| **Add & switch** | Replaced by the new login after backup | May quit briefly if ports 1455/1457 are busy, then relaunch | Yes — new credential stays live |

**Login port conflict (1455 / 1457):** ChatGPT Desktop’s bundled Codex app-server often holds these fixed OAuth callback ports. **Add only** refuses to start when they are busy (it will not quit Desktop). Free the ports by quitting Desktop yourself, or use **Add & switch**, which may quit Desktop after saving the live session. Relogin of an existing row still uses the add-and-switch style path (replace that account’s credentials).

**How add-only completes without becoming live:** `codex login` runs with `CODEX_HOME` pointed at `~/Library/Application Support/Codex Roster/enroll-only-login/<uuid>/`. When that home’s `auth.json` contains tokens, Roster imports it into the snapshot store and deletes the temporary home. Active account identity and Desktop stay on the previous session.

### Install and run

Download the latest macOS ZIP from [Releases](https://github.com/anlvdt/codex-roster/releases), unzip it, and move **CodexRoster.app** to Applications. macOS may require you to approve the first launch because the application is independently distributed.

The menu-bar app checks stable GitHub Releases at launch and every six hours. When an update is available, open the `⋯` menu in the popover and select **Install**; the ZIP's GitHub SHA-256 digest is verified before the app replaces itself and reopens.

Build locally:

```sh
zsh scripts/build-macos-app.sh
open "build/CodexRoster.app"
```

### Platform

macOS 14+ only. Codex Roster is a native macOS app; the shipped bundle is built for Apple Silicon. The release workflow can produce a universal (Apple Silicon + Intel) bundle with `UNIVERSAL=1`, and Windows/Linux support has been removed.

### CLI

The app bundles `codex-roster` and always uses it. For unbundled development runs (e.g. `swift run`), set `CODEX_ROSTER_CLI_PATH` to an absolute path to another build; it is ignored when the bundled binary exists.

Running `codex-roster` with no arguments opens the interactive terminal menu; `q`, Esc or Ctrl-C quits it, and a non-terminal stdin is refused instead of hanging.

```text
codex-roster status [--json]
codex-roster list [--json]
codex-roster save [--json]
codex-roster begin-add-account | save-added-account | cancel-add-account | add-account-status [--json]
codex-roster usage [ACCOUNT_ID] [--json]
codex-roster refresh-usage [--json]
codex-roster activate [ACCOUNT_ID] [--force] [--json]
codex-roster enable-luna-reserve [ACCOUNT_ID] [--json]
codex-roster delete [ACCOUNT_ID] [--json]
codex-roster archive ACCOUNT_ID [--restore] [--json]
codex-roster export OUTPUT.codexroster [--password-stdin] [--json]
codex-roster import INPUT.codexroster [--password-stdin] [--json]
codex-roster import-json INPUT [--json]
codex-roster restore-account-list-backup | restore-full-backup | create-automatic-full-backup [--json]
codex-roster recover-legacy-snapshots [--json]
codex-roster auto-start-usage-windows [--enable|--disable] [--run] [--json]
codex-roster auto-resume-session [--enable|--disable] [--json]
codex-roster auto-switch [--enable|--disable|--status|--apply] [--json]
codex-roster token-usage [--json]
codex-roster quota-history [ACCOUNT_ID] [--json]
codex-roster vibe-usage [init|sync|summary|status]
codex-roster reset-outlook | reset-events | reset-timeline [--json]
codex-roster open-ai-status [--json]
codex-roster set-label ACCOUNT_ID [LABEL] [--json]
codex-roster doctor
codex-roster dead-accounts [--deep] [--stale-days N] [--json] [--json] [--bundle]
codex-roster schema [COMMAND] [--json]
```

`--json` output carries `"contract_version": 1`, view timestamps are RFC3339 strings, and failures print `{"contract_version":1,"error":{"code","message","hint"}}` with a class-specific exit code (2 usage, 3 login/blocked, 4 lock timeout, 5 no account, 6 network, 7 keychain). Run `codex-roster schema <command>` for the fields of one command, and `codex-roster doctor` for local diagnostics (paths, key file modes, lock state, OAuth ports).

### Privacy, status, and credits

Saved account data remains on this Mac. OpenAI Status and Codex Reset outlook requests (`codex-resets.com`) never include account credentials, identifiers, saved sessions, or quota data. The reset outlook mirrors the public schedule/status feed (`codex-resets.com`) and is advisory, not a statistical probability. Authenticated per-account quota returned by Codex remains the source of truth. Read [OpenAI's current ChatGPT and Codex pricing documentation](https://learn.chatgpt.com/docs/pricing) for plan and usage policy.

Codex Roster is MIT licensed. It is maintained by [LE AN (@anlvdt)](https://github.com/anlvdt). See [AUTHORS.md](AUTHORS.md) and [CREDITS.md](CREDITS.md) for original-foundation, research, and license attribution.

### Validation

```sh
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
swift build --package-path macos/NextAccount
swift test --package-path macos/NextAccount
bash scripts/build-macos-app.sh
```

`swift test` requires Xcode installed (with Command Line Tools only, it fails with `no such module 'Testing'`). CI also runs the Swift suite on `macos-latest`.

## Tiếng Việt

### Ứng dụng làm gì

- Lưu, đặt tên, lưu trữ, khôi phục và chuyển an toàn các phiên tài khoản OpenAI / Codex.
- Hiển thị quota tài khoản đang dùng ngay trên thanh menu macOS (`5h & Tuần %`, `Chỉ %`, hoặc chỉ biểu tượng) kèm popover chuyển nhanh (`⌃⌥R` để bật/tắt, chuột phải để mở menu nhanh, tự thích ứng Light/Dark Mode) và vạch đánh dấu tiến độ thời gian trên thanh quota.
- **Thêm nhiều tài khoản thông minh & thêm lẻ** qua tab Chrome riêng tư cô lập: dán nguyên đoạn thông tin tài khoản (`Tài khoản 1..N`, link `phone.cdkfast.com`, `email|password|2fa.live`) để tự phân tích tách Email, Mật khẩu, mã 2fa.live và Phone CDK rồi tự động thêm tuần tự mà không chạm vào phiên đang dùng. Các thông tin này chỉ giữ trong bộ nhớ lúc đăng nhập, không ghi vào roster.
- **Thêm tài khoản** hỏi rõ lựa chọn lúc thêm:
  - **Chỉ thêm · không đổi phiên** — đăng nhập vào `CODEX_HOME` tạm qua tab Chrome riêng tư, import `auth.json` vào roster, giữ nguyên `~/.codex` / ChatGPT Desktop trên tài khoản hiện tại (không tắt Desktop, không xóa web session, không kích hoạt / auto-resume hàng mới).
  - **Thêm & chuyển** — sao lưu phiên live, `codex login` vào `~/.codex` trên tab Chrome riêng tư (có thể đóng Desktop nếu cổng 1455/1457 bận), để credential mới làm phiên đang dùng.
- Đóng rồi mở lại ChatGPT/Codex Desktop sau khi bạn xác nhận chuyển tài khoản.
- Theo dõi token Codex cục bộ, trạng thái công khai OpenAI và [Codex Reset outlook](https://codex-resets.com/).
- Nếu đã cấu hình VibeCafe qua collector tùy chọn [`@vibe-cafe/vibe-usage`](https://github.com/vibe-cafe/vibe-usage) (tải qua `npx` với phiên bản ghim `@vibe-cafe/vibe-usage@0.13.2`; đặt `CODEX_ROSTER_VIBE_USAGE_BIN` tới binary có sẵn để không phải tải lúc chạy), Roster tự đồng bộ mỗi 30 phút và hiển thị thống kê API chính thức trong Status: token, chi phí ước tính, số phiên và thời gian hoạt động trong 7 ngày; các thống kê này tách biệt với quota/banked reset credit của OpenAI.
- Hỗ trợ Tiếng Việt và English; mặc định là Tiếng Việt.

### Quota và tự động chuyển

`GPT Free`, `GPT Plus`, `GPT Pro` là nhãn gói ChatGPT, không phải quota Codex cố định. Codex Roster hiển thị quota/thời điểm reset thực tế được trả về cho tài khoản đang đăng nhập.

Codex trả về hai cửa sổ sử dụng độc lập: `primary_window` là quota cuốn chiếu **5 giờ**, còn `secondary_window` là quota **tuần**. Roster hiển thị và gắn nhãn riêng cho cả hai thay vì gộp thành một phần trăm. Tài khoản chỉ dùng được ngay khi mọi cửa sổ được trả về đều còn quota; quota 5 giờ còn không thể bù cho quota tuần đã hết và ngược lại.

Chế độ **Tự động chuyển khi hết quota** là tùy chọn. App theo dõi phiên Codex tại `~/.codex` (không đọc cookie đăng nhập riêng trong ChatGPT). Khi hết `0%`, app chờ nếu phiên ChatGPT đang ghi hoạt động Codex; sau khi phiên yên, macOS sẽ đóng ChatGPT/Codex nếu cần, chuyển phiên, rồi mở lại Desktop để khớp Roster. Nếu mọi tài khoản đều hết quota, phiên hiện tại không bị thay đổi.

Banked rate-limit reset được tách khỏi quota có thể dùng ngay. Roster sẽ nêu rõ account và số reset thay vì tự tiêu một reset không thể hoàn tác hoặc chuyển sang account vẫn `0%`; sau khi bạn redeem reset trong Codex, lần kiểm tra nền kế tiếp có thể dùng quota vừa được khôi phục.

Màn hình Tổng quan chia mọi tài khoản vào một trong năm trạng thái và nêu sẵn việc nên làm tiếp theo (chuyển tài khoản, redeem banked reset, đăng nhập lại, thử lại quota, hoặc không cần làm gì):

| Trạng thái | Ý nghĩa |
| --- | --- |
| **Cần xử lý** | Phiên hết hạn, cần phục hồi cục bộ, hoặc không đọc được quota. |
| **Đang dùng** | Phiên `~/.codex` hiện tại. |
| **Sẵn sàng** | Phiên khỏe và còn quota — chuyển sang được ngay. |
| **Đang nghỉ** | Hết quota, đang chờ đặt lại. Vẫn chuyển được nếu còn banked reset để redeem trong Codex. |
| **Đã lưu trữ** | Đã cất đi, không tham gia tự động chuyển. |

Tín hiệu ở sidebar, thanh gợi ý và bảng trạng thái đều đọc từ cùng một nguồn nên không thể lệch nhau. Tài khoản có thể sắp xếp theo quota còn lại, gói ChatGPT (Pro → Plus → Free), reset sớm nhất, tên hiển thị hoặc email. Popover trên thanh menu hiển thị các ứng viên chuyển nhanh theo cùng thứ tự sắp xếp.

### Sao lưu và khôi phục

- **Tệp → Xuất bản sao lưu…** tạo file `.codexroster` được mã hóa bằng mật khẩu để chuyển máy hoặc lưu trữ ngoài máy. App không lưu mật khẩu này.
- Ứng dụng tự giữ năm bản sao đầy đủ gần nhất trên máy. Chúng được mã hóa bằng khóa ngẫu nhiên lưu trong **file riêng tư `0600`** trong thư mục dữ liệu ứng dụng (`keys/local-snapshot-key-v1.key`, `keys/automatic-backup-key-v1.key`), kèm một bản sao dự phòng trong Keychain dùng để migrate từ bản cũ, vì vậy có thể khôi phục lại phiên đã lưu trên chính máy đó.
- **Điều được bảo vệ:** file sao lưu bị copy ra ngoài vẫn vô dụng nếu không có khóa, và người dùng macOS khác. **Điều không được bảo vệ:** một tiến trình đang chạy dưới cùng tài khoản macOS của bạn — nó đọc được cả file khóa lẫn snapshot. Hãy coi thư mục dữ liệu ứng dụng là nhạy cảm, và dùng bản export có mật khẩu cho mọi thứ rời khỏi máy này.
- Dùng **Tự động hóa → Khôi phục phiên sao lưu** khi dữ liệu cục bộ gặp lỗi. Thao tác sẽ yêu cầu xác nhận trước khi thay roster hiện tại.

#### Thông báo Keychain trên macOS

macOS có thể hiện hộp thoại kiểu:

> `codex-roster` / `Codex Roster` / `codex_roster-<hash>` muốn dùng thông tin bảo mật trong **"com.codexroster.app"** trên keychain của bạn.

Đây là hành vi bình thường. Codex Roster lưu khóa mã hóa cục bộ cho snapshot và bản sao lưu tự động trong file khóa riêng tư, và giữ một bản sao dự phòng trong mục Keychain `com.codexroster.app` (dùng để migrate khóa từ bản cũ). CLI đi kèm app (và binary `cargo test` / `cargo run` khi phát triển, đôi khi hiện tên `codex_roster-<hash>`) có thể đọc mục đó khi migrate. Hộp thoại do macOS hiện, không phải trang đăng nhập bên thứ ba.

- Chọn **Allow** hoặc **Always Allow** sau khi xác nhận tên mục Keychain là `com.codexroster.app`.
- **Deny** sẽ khiến phiên/bản sao lưu đã mã hóa không đọc được cho đến khi được cấp quyền.
- Codex Roster không hỏi mật khẩu OpenAI qua hộp thoại này; chỉ nhập mật khẩu Keychain đăng nhập của Mac nếu macOS yêu cầu.

Không gửi file snapshot, mật khẩu backup, cookie trình duyệt, access token hay refresh token cho bất kỳ ai.

### Chế độ thêm tài khoản (trường hợp biên)

| Chế độ | `~/.codex` live | Desktop | Hàng mới thành active? |
| --- | --- | --- | --- |
| **Chỉ thêm · không đổi phiên** | Không đụng (login dùng `CODEX_HOME` tạm, rồi `import-json`) | Để chạy; không tắt / không xóa web session | Không — chỉ kích hoạt khi bạn chủ động Đổi |
| **Thêm & chuyển** | Thay bằng login mới sau khi sao lưu | Có thể tắt tạm nếu cổng 1455/1457 bận, rồi mở lại | Có — credential mới ở lại làm phiên live |

**Xung đột cổng login (1455 / 1457):** app-server Codex trong ChatGPT Desktop thường giữ các cổng OAuth cố định này. **Chỉ thêm** từ chối chạy khi cổng bận (không được tắt Desktop). Hãy thoát Desktop thủ công, hoặc dùng **Thêm & chuyển** (có thể tắt Desktop sau khi đã lưu phiên live). Đăng nhập lại một hàng đã có vẫn đi theo kiểu Thêm & chuyển.

**Cách Chỉ thêm hoàn tất mà không thành phiên live:** `codex login` chạy với `CODEX_HOME` trỏ tới `~/Library/Application Support/Codex Roster/enroll-only-login/<uuid>/`. Khi `auth.json` trong thư mục đó có token, Roster import vào kho snapshot rồi xóa thư mục tạm. Tài khoản đang active và Desktop giữ nguyên phiên cũ.

### Cài đặt và chạy

Tải ZIP macOS mới nhất từ [Releases](https://github.com/anlvdt/codex-roster/releases), giải nén rồi kéo **CodexRoster.app** vào Applications. Lần mở đầu, macOS có thể yêu cầu bạn cho phép vì ứng dụng được phát hành độc lập.

Ứng dụng trên thanh menu tự kiểm tra GitHub Releases ổn định khi khởi động và mỗi sáu giờ. Khi có bản mới, mở menu `⋯` trong popover và chọn **Cài bản …**; ứng dụng xác thực SHA-256 do GitHub công bố trước khi tự thay thế và mở lại.

Tự build:

```sh
zsh scripts/build-macos-app.sh
open "build/CodexRoster.app"
```

### Nền tảng

Chỉ macOS. Codex Roster là ứng dụng macOS native; crate build và phát hành cho macOS (Apple Silicon và Intel). Hỗ trợ Windows và Linux đã được gỡ bỏ.

### CLI

App đi kèm `codex-roster` để quản lý tài khoản Codex. Các lệnh `status`, `list`, `save`, `usage`, `activate`, `auto-switch` và `auto-resume-session` chỉ phục vụ Codex.

### Riêng tư, trạng thái và ghi nhận

Dữ liệu tài khoản lưu trên máy Mac. Kiểm tra OpenAI Status và Codex Reset outlook (`codex-resets.com`) không gửi credential, định danh tài khoản, phiên đã lưu hay dữ liệu quota. Bảng reset outlook phản ánh lịch/trạng thái công khai từ `codex-resets.com`, chỉ là tín hiệu tham khảo và không phải xác suất thống kê; quota có xác thực do Codex trả về cho từng tài khoản vẫn là nguồn xác nhận cuối cùng. Xem [tài liệu pricing và usage chính thức của ChatGPT/Codex](https://learn.chatgpt.com/docs/pricing) để biết chính sách gói và quota mới nhất.

Codex Roster dùng giấy phép MIT, được duy trì bởi [LE AN (@anlvdt)](https://github.com/anlvdt). Xem [AUTHORS.md](AUTHORS.md) và [CREDITS.md](CREDITS.md) để biết ghi nhận tác giả, nguồn tham khảo và ranh giới giấy phép.
