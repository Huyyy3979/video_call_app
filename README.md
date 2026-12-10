# Ứng Dụng Video Call (Flutter + WebRTC)

Ứng dụng gọi Video Call trực tiếp dùng **WebRTC Mesh** (không cần API key trả phí), hỗ trợ:
- **Gọi nhóm 2–6 người (mượt nhất 3–4 người)** khác mạng / cùng mạng bằng mã phòng 6 ký tự + Mã QR (hoạt động giữa Laptop Windows, iPhone Safari và Android)
- **Giao diện thích ứng tự động (Responsive)** theo số người và màn hình:
  - **3 người**: Điện thoại dọc hiển thị 3 khung xếp dọc bo góc; Laptop/PC tự bố trí 2 khung trên + 1 khung căn giữa phía dưới (hoặc 3 cột ngang trên màn hình siêu rộng)
  - **4 người**: Điện thoại dọc hiển thị lưới 2×2 tràn viền; Laptop/PC hiển thị lưới 2×2 bo góc cân đối
  - **5–6 người**: Điện thoại dọc 2×3; Laptop/PC 3×2
- **Tối ưu gọi xa (khác mạng)**: 5 máy chủ STUN + Trickle ICE + chọn chất lượng video (`480p / 720p / 360p`) + hiển thị Ping trực tiếp + hỗ trợ cài đặt TURN dự phòng
- **Quét mã QR bằng Camera điện thoại** để mở link tự động vào thẳng phòng (`?room=XXXXXX`)
- **Gọi LAN nội bộ** giữa 2 máy Android cùng Wi-Fi (`IP:8765`)
- **Chế độ thử gọi 1 máy** (kiểm tra Camera, Micro, Chat và bấm chuyển nhanh xem thử bố cục `1 máy | 2 người | 3 người | 4 người`)

## Cách mở và chạy trên VS Code (máy mới)

1. Giải nén thư mục `video_call_app` vào ổ đĩa (ví dụ `D:\` hoặc `F:\`, tránh đường dẫn có dấu tiếng Việt).
2. Mở thư mục `video_call_app` bằng **VS Code** → bấm **Trust** nếu có thanh `Restricted Mode`.
3. Mở Terminal trong VS Code (`` Ctrl + ` ``) và tải thư viện:
   ```powershell
   flutter pub get
   ```
4. Mở file `lib/main.dart`, chọn thiết bị ở góc **dưới cùng bên phải** VS Code:
   - **`Chrome (web)`** để chạy nhanh trên trình duyệt laptop, hoặc
   - **Máy ảo / điện thoại Android** để chạy bản Android.
5. Nhấn **`F5`** (hoặc **`Ctrl + F5`**) để chạy ứng dụng!
