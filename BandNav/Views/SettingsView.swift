import SwiftUI

struct SettingsView: View {
    @ObservedObject var navManager: NavigationManager
    @Environment(\.dismiss) private var dismiss

    @State private var showApiKey = false
    @State private var testFeedbackMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Nguồn dữ liệu", selection: Binding(
                        get: { navManager.provider },
                        set: { navManager.provider = $0 }
                    )) {
                        ForEach(RoutingProvider.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Google Routes API Key")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(navManager.googleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Chưa nhập" : "Đã lưu")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(navManager.googleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .orange : .green)
                        }

                        HStack {
                            if showApiKey {
                                TextField("Dán API Key (AIza...)", text: $navManager.googleApiKey)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.footnote.monospaced())
                            } else {
                                SecureField("Dán API Key (AIza...)", text: $navManager.googleApiKey)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.footnote.monospaced())
                            }

                            Button {
                                showApiKey.toggle()
                            } label: {
                                Image(systemName: showApiKey ? "eye.slash" : "eye")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Picker("Phương tiện", selection: Binding(
                        get: { navManager.vehicle },
                        set: { navManager.vehicle = $0 }
                    )) {
                        ForEach(TravelVehicle.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Toggle("Tự tính lại đường khi đi lạc", isOn: $navManager.enableAutoReroute)
                } header: {
                    Text("Dẫn đường")
                } footer: {
                    Text("Chọn OSRM hoặc Apple MapKit để dùng miễn phí ngay mà không cần Google Cloud Billing hay API Key.")
                }

                Section {
                    Toggle("Đếm mét qua Widget Nhạc", isOn: $navManager.enableMusicWidget)

                    Button {
                        BandNotifier.shared.sendTestNotification(delaySeconds: 5)
                        testFeedbackMessage = "Đã hẹn 5 giây — hãy khóa màn hình iPhone ngay để xem Mi Band 8 rung!"
                    } label: {
                        Label("Test gửi thông báo lên Mi Band 8 (5 giây)", systemImage: "applewatch.radiowaves.left.and.right")
                    }

                    Button {
                        navManager.runHomeDemoSequence()
                        testFeedbackMessage = "Đã hẹn 3 ngã rẽ (5s, 13s, 21s) — khóa màn hình iPhone ngay để xem Mi Band 8 rung liên tiếp!"
                    } label: {
                        Label("Test 3 ngã rẽ liên tiếp (khóa máy xem ở nhà)", systemImage: "repeat.circle")
                    }

                    if let testFeedbackMessage {
                        Text(testFeedbackMessage)
                            .font(.caption)
                            .foregroundColor(.accentColor)
                    }
                } header: {
                    Text("Mi Band 8")
                } footer: {
                    Text("Bật Widget Nhạc sẽ cập nhật khoảng cách liên tục (→ RẼ PHẢI 80m) ở màn hình Nhạc của Band 8 mà không rung spam, nhưng sẽ tạm dừng Spotify/Apple Music trong lúc dẫn đường.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("1. Cài đặt iPhone → Bluetooth → (i) cạnh Smart Band 8 → bật Chia sẻ thông báo hệ thống.", systemImage: "checkmark.circle")
                        Label("2. Cài đặt iPhone → Thông báo → BandNav → Hiển thị bản xem trước: Luôn luôn.", systemImage: "checkmark.circle")
                        Label("3. Cài đặt iPhone → Quyền riêng tư → Định vị → BandNav → Luôn luôn.", systemImage: "checkmark.circle")
                        Label("4. App Mi Fitness → Thiết bị → Thông báo ứng dụng → bật mục Khác (Other).", systemImage: "checkmark.circle")
                        Label("5. Trong Mi Fitness → Thông báo ứng dụng → TẮT \"Chỉ nhận khi màn hình khóa\" nếu muốn Band 8 rung cả khi đang mở khóa iPhone.", systemImage: "checkmark.circle")
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
                } header: {
                    Text("Checklist bật nhận thông báo")
                }
            }
            .navigationTitle("Cài đặt BandNav")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
    }
}
