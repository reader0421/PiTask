import AppKit
import AVKit
import PiTaskDesignSystem
import SwiftUI

enum CodeMediaKind: Equatable {
    case image
    case video(nativePlayable: Bool)

    static func detect(path: String) -> CodeMediaKind? {
        let ext = (path.split(separator: ".").last.map(String.init) ?? "").lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "icns", "svg":
            return .image
        case "mp4", "mov", "m4v":
            return .video(nativePlayable: true)
        case "webm", "mkv", "avi":
            return .video(nativePlayable: false)
        default:
            return nil
        }
    }
}

struct CodeMediaPreviewPayload {
    let kind: CodeMediaKind
    let fileURL: URL?
    let image: NSImage?
    let fileSize: Int64
    let revisionLabel: String?
    let notice: String?
}

struct CodeMediaPreviewView: View {
    let payload: CodeMediaPreviewPayload
    let path: String

    @State private var zoomScale: CGFloat = 1.0
    @State private var fitToWindow = true
    @State private var copiedImage = false
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            mediaToolbar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let notice = payload.notice {
                PiTaskEmptyState(icon: "film", title: notice, accent: PiTaskModuleAccent.code.color)
            } else {
                switch payload.kind {
                case .image:
                    imageStage
                case let .video(nativePlayable):
                    videoStage(nativePlayable: nativePlayable)
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            configurePlayerIfNeeded()
        }
        .onChange(of: payload.fileURL) { _, _ in
            teardownPlayer()
            configurePlayerIfNeeded()
        }
        .onDisappear {
            teardownPlayer()
        }
    }

    private var mediaToolbar: some View {
        HStack(spacing: 8) {
            if case .image = payload.kind, let img = payload.image {
                let px = pixelDimensions(of: img)
                PiTaskStatusBadge("\(px.width) × \(px.height)", tone: .neutral)
            }
            if payload.fileSize > 0 {
                PiTaskStatusBadge(
                    ByteCountFormatter.string(fromByteCount: payload.fileSize, countStyle: .file),
                    tone: .neutral
                )
            }

            Spacer()

            if case .image = payload.kind, payload.image != nil {
                Button(fitToWindow ? L10n.t("适应窗口", "Fit") : "\(Int(zoomScale * 100))%") {
                    fitToWindow.toggle()
                    if !fitToWindow { zoomScale = 1.0 }
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button("−") {
                    fitToWindow = false
                    zoomScale = max(0.25, zoomScale - 0.25)
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button("+") {
                    fitToWindow = false
                    zoomScale = min(4.0, zoomScale + 0.25)
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button {
                    if let img = payload.image {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([img])
                        copiedImage = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedImage = false }
                    }
                } label: {
                    Label(
                        copiedImage ? L10n.t("已复制", "Copied") : L10n.t("复制图片", "Copy Image"),
                        systemImage: copiedImage ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }

            if let url = payload.fileURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(L10n.t("默认应用打开", "Open Externally"), systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label(L10n.t("在 Finder 中定位", "Reveal in Finder"), systemImage: "folder")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(PiTaskTheme.sidebarBackground)
    }

    @ViewBuilder
    private var imageStage: some View {
        if let image = payload.image {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    let displaySize: CGSize = {
                        if fitToWindow {
                            let maxW = max(geo.size.width - 48, 120)
                            let maxH = max(geo.size.height - 48, 120)
                            let ratio = min(maxW / max(image.size.width, 1), maxH / max(image.size.height, 1), 1.0)
                            return CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
                        }
                        return CGSize(width: image.size.width * zoomScale, height: image.size.height * zoomScale)
                    }()

                    ZStack {
                        CheckerboardBackground()
                            .frame(width: displaySize.width, height: displaySize.height)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: displaySize.width, height: displaySize.height)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                    }
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .frame(
                        minWidth: max(geo.size.width, displaySize.width + 48),
                        minHeight: max(geo.size.height, displaySize.height + 48)
                    )
                }
            }
        } else {
            PiTaskEmptyState(
                icon: "photo",
                title: L10n.t("无法解码该图片文件", "Unable to decode image file"),
                accent: PiTaskModuleAccent.code.color
            )
        }
    }

    @ViewBuilder
    private func videoStage(nativePlayable: Bool) -> some View {
        if nativePlayable, let player {
            VideoPlayer(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
        } else if let url = payload.fileURL {
            VStack(spacing: 12) {
                Image(systemName: "film")
                    .font(.system(size: 36))
                    .foregroundStyle(PiTaskModuleAccent.code.color)
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                Text(L10n.t(
                    "macOS 原生播放器不直接支持该视频容器格式，请使用外部播放器打开。",
                    "This video container is not natively playable in AVPlayer. Open it in an external player."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(L10n.t("在默认播放器打开", "Open in Default Player"), systemImage: "play.rectangle")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            PiTaskEmptyState(
                icon: "film",
                title: L10n.t("历史提交中的视频暂不支持内联播放，请切换到工作区版本查看。", "Historical commit videos cannot be streamed inline. Switch to working copy to play."),
                accent: PiTaskModuleAccent.code.color
            )
        }
    }

    private func configurePlayerIfNeeded() {
        guard case .video(nativePlayable: true) = payload.kind,
              let url = payload.fileURL
        else { return }
        player = AVPlayer(url: url)
    }

    private func teardownPlayer() {
        player?.pause()
        player = nil
    }

    private func pixelDimensions(of image: NSImage) -> (width: Int, height: Int) {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return (rep.pixelsWide, rep.pixelsHigh)
        }
        return (Int(image.size.width), Int(image.size.height))
    }
}

private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { ctx, size in
            let tile: CGFloat = 10
            let light = Color.gray.opacity(0.14)
            let dark = Color.gray.opacity(0.05)
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)
                    ctx.fill(Path(rect), with: .color((r + c).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
