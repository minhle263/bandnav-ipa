import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var navManager: NavigationManager

    @State private var searchText = ""
    @State private var showSettings = false

    var body: some View {
        ZStack(alignment: .top) {
            MapRouteView(
                userLocation: navManager.userLocation,
                route: navManager.activeRoute,
                isNavigating: navManager.isNavigating,
                onLongPressCoordinate: { coord in
                    Task {
                        await navManager.selectDestinationOnMap(coordinate: coord)
                    }
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 10) {
                topSearchCard
                feedbackBanners
                Spacer()
                bottomControlSheet
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(navManager: navManager)
        }
    }

    // MARK: - Top Search & Clipboard Bar

    private var topSearchCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)

                TextField("Nhập địa chỉ hoặc link Google Maps...", text: $searchText)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        triggerSearch()
                    }

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                }

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.title3)
                        .foregroundColor(.accentColor)
                }
                .accessibilityLabel("Mở Cài đặt")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack(spacing: 8) {
                Button {
                    pasteAndSearchFromClipboard()
                } label: {
                    Label("Dán link Google Maps", systemImage: "doc.on.clipboard")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                if !searchText.isEmpty {
                    Button {
                        triggerSearch()
                    } label: {
                        Label("Tìm đường", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.accentColor, in: Capsule())
                    }
                }

                Spacer()
            }
        }
    }

    @ViewBuilder
    private var feedbackBanners: some View {
        if let status = navManager.statusMessage {
            bannerPill(text: status, color: .blue)
        }
        if let error = navManager.errorMessage {
            bannerPill(text: error, color: .red)
        }
    }

    private func bannerPill(text: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: color == .red ? "exclamationmark.triangle.fill" : "info.circle.fill")
            Text(text)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.leading)
            Spacer()
        }
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Bottom Route / Live Mi Band 8 Preview Sheet

    @ViewBuilder
    private var bottomControlSheet: some View {
        if navManager.isLoadingRoute {
            HStack(spacing: 12) {
                ProgressView()
                Text("Đang tính tuyến đường...")
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else if let route = navManager.activeRoute {
            VStack(alignment: .leading, spacing: 12) {
                if navManager.isNavigating {
                    activeNavigationView(route: route)
                } else {
                    routePreviewView(route: route)
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        } else {
            Text("Mẹo: Chạm giữ lên bản đồ để chọn điểm đến nhanh")
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private func routePreviewView(route: ActiveRoute) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.destinationName)
                        .font(.headline)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Text(BandFormatter.formatCompactDistance(route.totalDistanceMeters))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.accentColor)
                        Text("•")
                            .foregroundColor(.secondary)
                        Text(BandFormatter.formatDurationMinutes(route.totalDurationSeconds))
                            .font(.subheadline.weight(.semibold))
                        Text("•")
                            .foregroundColor(.secondary)
                        Text(navManager.vehicle.displayName)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Text(providerBadgeTitle(route.providerUsed))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundColor(.accentColor)
            }

            HStack(spacing: 10) {
                Button {
                    navManager.startNavigation()
                } label: {
                    Label("Bắt đầu dẫn đường", systemImage: "location.fill")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    navManager.activeRoute = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .padding(12)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .accessibilityLabel("Hủy tuyến đường")
            }
        }
    }

    private func activeNavigationView(route: ActiveRoute) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Đang dẫn đường → \(route.destinationName)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text("Còn \(BandFormatter.formatCompactDistance(navManager.remainingDistance)) (\(BandFormatter.formatDurationMinutes(navManager.remainingSeconds)))")
                        .font(.subheadline.weight(.bold))
                }

                Spacer()

                Button {
                    navManager.stopNavigation()
                } label: {
                    Text("Dừng")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.red, in: Capsule())
                }
            }

            // Live Mi Band 8 capsule preview showing exact notification text
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("XEM TRƯỚC TRÊN MI BAND 8")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.gray)

                    Text(navManager.previewBody)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.white)
                        .lineSpacing(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(spacing: 8) {
                    Button {
                        navManager.resendCurrentStepToBand()
                    } label: {
                        Label("Gửi Band (5s)", systemImage: "bell.badge.fill")
                            .font(.caption.weight(.semibold))
                            .frame(width: 108)
                            .padding(.vertical, 9)
                            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        Task {
                            await navManager.rerouteNow()
                        }
                    } label: {
                        Label("Tính lại", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .frame(width: 108)
                            .padding(.vertical, 9)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            if navManager.enableMusicWidget && !navManager.previewMusicTitle.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .foregroundColor(.accentColor)
                    Text("Widget Nhạc: \(navManager.previewMusicTitle) • \(navManager.previewMusicArtist)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Actions

    private func triggerSearch() {
        hideKeyboard()
        let query = searchText
        Task {
            await navManager.searchAndPreviewRoute(input: query)
        }
    }

    private func pasteAndSearchFromClipboard() {
        hideKeyboard()
        guard let pasted = UIPasteboard.general.string,
              !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            navManager.errorMessage = "Bộ nhớ tạm chưa có link. Hãy vào Google Maps → Chia sẻ → Sao chép trước."
            return
        }
        searchText = pasted
        Task {
            await navManager.searchAndPreviewRoute(input: pasted)
        }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func providerBadgeTitle(_ provider: RoutingProvider) -> String {
        switch provider {
        case .googleRoutes:
            return "Google"
        case .osrm:
            return "OSRM"
        case .appleMapKit:
            return "Apple"
        }
    }
}
