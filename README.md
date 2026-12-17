# BandNav — App Chỉ Đường iOS Cho Xiaomi Smart Band 8

Ứng dụng iOS (SwiftUI) dẫn đường trực tuyến dùng **Google Routes API** (hỗ trợ chế độ xe máy `TWO_WHEELER`, tự động chuyển sang Apple MapKit nếu chưa nhập Key) và định dạng thông báo mũi tên khối tối ưu riêng cho màn hình dọc `192×490` của **Mi Band 8**.

---

## 1. Tạo file `.ipa` từ Windows (không cần máy Mac)

1. Tạo một repository mới trên [GitHub](https://github.com/new) (để **Private** hoặc **Public** đều được).
2. Tải toàn bộ thư mục `bandnav-ios` này lên GitHub (nhánh `main`):
   ```powershell
   cd bandnav-ios
   git init
   git add .
   git commit -m "Initial BandNav iOS project"
   git branch -M main
   git remote add origin https://github.com/<ten-tai-khoan>/bandnav-ios.git
   git push -u origin main
   ```
3. Vào tab **Actions** trên GitHub → đợi workflow **Build BandNav Unsigned IPA** chạy xong (~3–5 phút).
4. Cuộn xuống mục **Artifacts** → tải file **`BandNav-Unsigned-IPA.zip`** về máy Windows và giải nén để lấy **`BandNav-Unsigned.ipa`**.

---

## 2. Cài file `.ipa` lên iPhone (Sideloadly hoặc SideStore)

- **Cách đơn giản trên Windows — Sideloadly:**
  1. Cài [Sideloadly](https://sideloadly.io/) và iTunes (bản tải trực tiếp từ Apple, không phải Microsoft Store) trên Windows.
  2. Cắm cáp iPhone vào máy tính → mở Sideloadly → kéo file `BandNav-Unsigned.ipa` vào → nhập Apple ID miễn phí → bấm **Start**.
- **Trên iPhone sau khi cài xong:**
  1. Vào **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển (Developer Mode)** → bật lên và khởi động lại máy nếu chưa bật.
  2. Vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → chọn tài khoản Apple ID của bạn → bấm **Tin cậy (Trust)**.

*(Với Apple ID miễn phí, app có hiệu lực 7 ngày rồi ký lại — dùng **SideStore** sẽ tự gia hạn trực tiếp qua Wi-Fi trên iPhone không cần cắm cáp mỗi tuần.)*

---

## 3. Lấy Google Routes API Key (tùy chọn để có dẫn đường xe máy VN)

1. Truy cập [Google Cloud Console](https://console.cloud.google.com/) → tạo Project mới.
2. Vào **APIs & Services → Library** → tìm và bật **Routes API**.
3. Vào **APIs & Services → Credentials → Create Credentials → API key** để sao chép Key (`AIza...`).
4. Mở app **BandNav** trên iPhone → bấm biểu tượng bánh răng **Cài đặt** → dán Key vào ô **Google Routes API Key**.

*(Nếu chưa tạo Google Key, cứ mở app và tìm đường bình thường — app sẽ tự dùng Apple MapKit miễn phí để bạn test trước.)*

---

## 4. Checklist cấu hình iPhone + Mi Fitness để Mi Band 8 nhận chuẩn

1. **Cài đặt iPhone → Bluetooth → bấm chữ `(i)` cạnh Xiaomi Smart Band 8 → bật Chia sẻ thông báo hệ thống**.
2. **Cài đặt iPhone → Thông báo → BandNav → Hiển thị bản xem trước: Luôn luôn** *(nếu để Khi được mở khóa, lúc bỏ điện thoại vào túi Mi Band 8 sẽ không hiện nội dung)*.
3. **Cài đặt iPhone → Quyền riêng tư & Bảo mật → Dịch vụ định vị → BandNav → Luôn luôn**.
4. **App Mi Fitness → Thiết bị → Thông báo ứng dụng → bật mục Khác (Other)**.
5. Vào **Cài đặt trong app BandNav → bấm "Test gửi thông báo lên Mi Band 8 (5 giây)"** rồi bấm nút nguồn khóa màn hình iPhone ngay để kiểm tra trực tiếp trên vòng.
