import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Pasteboard & Image Decoding Helpers

enum PiTaskMediaHelper {
    static func decodeNSImage(from imageContent: PiImageContent) -> NSImage? {
        if let path = imageContent.filePath,
           FileManager.default.fileExists(atPath: path),
           let img = NSImage(contentsOfFile: path)
        {
            return img
        }
        guard let raw = Data(base64Encoded: imageContent.data, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return NSImage(data: raw)
    }

    static func copyImageToPasteboard(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        var wrote = false
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:])
        {
            pb.declareTypes([.png, .tiff], owner: nil)
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)
            wrote = true
        }
        if !wrote {
            pb.writeObjects([image])
        }
    }

    static func pixelSizeLabel(for image: NSImage) -> String {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return "\(rep.pixelsWide) × \(rep.pixelsHigh)"
        }
        let w = Int(image.size.width)
        let h = Int(image.size.height)
        return w > 0 && h > 0 ? "\(w) × \(h)" : ""
    }

    static func formattedFileSize(at path: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let bytes = attrs[.size] as? NSNumber
        else { return "" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes.int64Value)
    }

    static func fileIconAndColor(for path: String) -> (icon: String, color: Color) {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "pdf":
            return ("doc.richtext.fill", PiTaskTheme.errorColor)
        case "md", "markdown", "txt", "rtf":
            return ("doc.text.fill", PiTaskTheme.infoColor)
        case "json", "yaml", "yml", "toml", "xml", "plist":
            return ("curlybraces", PiTaskTheme.warnColor)
        case "swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "php", "sh", "sql", "html", "css":
            return ("chevron.left.forwardslash.chevron.right", PiTaskModuleAccent.code.color)
        case "zip", "tar", "gz", "tgz", "7z", "rar":
            return ("doc.zipper", PiTaskModuleAccent.secret.color)
        case "csv", "xls", "xlsx":
            return ("tablecells.fill", PiTaskTheme.okColor)
        case "mp4", "mov", "webm", "mkv":
            return ("film.fill", PiTaskModuleAccent.task.color)
        case "mp3", "wav", "m4a", "aac":
            return ("waveform", PiTaskModuleAccent.scheduler.color)
        default:
            return ("doc.fill", .secondary)
        }
    }
}

struct MediaPreviewItem: Identifiable {
    let id = UUID()
    let title: String
    let image: NSImage
    let filePath: String?
}

// MARK: - Composer Rich Attachment Strip

struct ComposerAttachmentStrip: View {
    let paths: [String]
    let onPreviewImage: (MediaPreviewItem) -> Void
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(paths, id: \.self) { path in
                    if PiTaskAppState.isImageFile(path: path), let img = NSImage(contentsOfFile: path) {
                        ComposerImageThumbnailCard(
                            path: path,
                            image: img,
                            onPreview: {
                                onPreviewImage(MediaPreviewItem(
                                    title: URL(fileURLWithPath: path).lastPathComponent,
                                    image: img,
                                    filePath: path
                                ))
                            },
                            onRemove: { onRemove(path) }
                        )
                    } else {
                        ComposerFileChipCard(
                            path: path,
                            onRemove: { onRemove(path) }
                        )
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct ComposerImageThumbnailCard: View {
    let path: String
    let image: NSImage
    let onPreview: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false
    @State private var copied = false

    private var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPreview) {
                ZStack(alignment: .bottomLeading) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 64)
                        .clipped()

                    if isHovered {
                        LinearGradient(
                            colors: [Color.black.opacity(0.65), Color.clear],
                            startPoint: .bottom,
                            endPoint: .center
                        )
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 9, weight: .bold))
                            Text(L10n.t("预览", "View"))
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.bottom, 4)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isHovered ? PiTaskTheme.accent.opacity(0.75) : PiTaskTheme.subtleBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(L10n.t("点击放大预览 \(fileName)", "Click to preview \(fileName)"))

            if isHovered || copied {
                HStack(spacing: 3) {
                    Button {
                        PiTaskMediaHelper.copyImageToPasteboard(image)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(copied ? PiTaskTheme.okColor : Color.black.opacity(0.72), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("复制图片", "Copy image"))

                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.black.opacity(0.72), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("移除附件", "Remove attachment"))
                }
                .padding(3)
            }
        }
        .contextMenu {
            Button { onPreview() } label: {
                Label(L10n.t("预览大图", "Preview Image"), systemImage: "eye")
            }
            Button { PiTaskMediaHelper.copyImageToPasteboard(image) } label: {
                Label(L10n.t("复制图片", "Copy Image"), systemImage: "doc.on.doc")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
            }
            Divider()
            Button(role: .destructive) { onRemove() } label: {
                Label(L10n.t("移除", "Remove"), systemImage: "trash")
            }
        }
        .onHover { isHovered = $0 }
    }
}

private struct ComposerFileChipCard: View {
    let path: String
    let onRemove: () -> Void

    @State private var isHovered = false

    private var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private var sizeLabel: String {
        PiTaskMediaHelper.formattedFileSize(at: path)
    }

    var body: some View {
        let meta = PiTaskMediaHelper.fileIconAndColor(for: path)
        HStack(spacing: 8) {
            Image(systemName: meta.icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(meta.color)
                .frame(width: 28, height: 28)
                .background(meta.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(fileName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !sizeLabel.isEmpty {
                    Text(sizeLabel)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 136, alignment: .leading)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(isHovered ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.t("移除附件", "Remove attachment"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 48)
        .background(PiTaskTheme.surfaceElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isHovered ? PiTaskTheme.strongBorder : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
        .onTapGesture {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
        .contextMenu {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            } label: {
                Label(L10n.t("打开文件", "Open File"), systemImage: "arrow.up.forward.app")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
            }
            Divider()
            Button(role: .destructive) { onRemove() } label: {
                Label(L10n.t("移除", "Remove"), systemImage: "trash")
            }
        }
        .onHover { isHovered = $0 }
    }
}

// MARK: - Message Bubble Images Grid

struct MessageImagesGridView: View {
    let images: [PiImageContent]
    let onPreviewImage: (MediaPreviewItem) -> Void

    var body: some View {
        let single = images.count == 1
        HStack(spacing: 8) {
            ForEach(images) { item in
                MessageImageTile(item: item, isSingle: single, onPreviewImage: onPreviewImage)
            }
        }
    }
}

private struct MessageImageTile: View {
    let item: PiImageContent
    let isSingle: Bool
    let onPreviewImage: (MediaPreviewItem) -> Void

    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        if let nsImage = PiTaskMediaHelper.decodeNSImage(from: item) {
            let title = item.fileName ?? L10n.t("图片附件", "Image Attachment")
            ZStack(alignment: .topTrailing) {
                Button {
                    onPreviewImage(MediaPreviewItem(title: title, image: nsImage, filePath: item.filePath))
                } label: {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: isSingle ? .fit : .fill)
                        .frame(
                            minWidth: isSingle ? 100 : 108,
                            maxWidth: isSingle ? 280 : 128,
                            minHeight: isSingle ? 72 : 108,
                            maxHeight: isSingle ? 200 : 128
                        )
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(isHovered ? PiTaskTheme.accent.opacity(0.7) : PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击预览大图", "Click to preview full image"))

                if isHovered || copied {
                    Button {
                        PiTaskMediaHelper.copyImageToPasteboard(nsImage)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { copied = false }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(copied ? L10n.t("已复制", "Copied") : L10n.t("复制图片", "Copy"))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(copied ? PiTaskTheme.okColor : Color.black.opacity(0.72), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .transition(.opacity)
                }
            }
            .contextMenu {
                Button {
                    onPreviewImage(MediaPreviewItem(title: title, image: nsImage, filePath: item.filePath))
                } label: {
                    Label(L10n.t("预览大图", "Preview Image"), systemImage: "eye")
                }
                Button {
                    PiTaskMediaHelper.copyImageToPasteboard(nsImage)
                } label: {
                    Label(L10n.t("复制图片", "Copy Image"), systemImage: "doc.on.doc")
                }
                if let filePath = item.filePath, FileManager.default.fileExists(atPath: filePath) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
                    } label: {
                        Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
                    }
                }
            }
            .onHover { isHovered = $0 }
        }
    }
}

// MARK: - Full-Size Image Lightbox Sheet

struct ImageLightboxSheet: View {
    let item: MediaPreviewItem
    @Environment(\.dismiss) private var dismiss

    @State private var copied = false
    @State private var actualSize = false

    var body: some View {
        let sizeText = PiTaskMediaHelper.pixelSizeLabel(for: item.image)

        VStack(spacing: 0) {
            // Header bar
            HStack(spacing: 10) {
                Image(systemName: "photo")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.accent)
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !sizeText.isEmpty {
                    PiTaskStatusBadge(sizeText, tone: .neutral)
                }

                Spacer()

                Button {
                    actualSize.toggle()
                } label: {
                    Label(
                        actualSize ? L10n.t("适应窗口", "Fit") : L10n.t("原始尺寸", "1:1"),
                        systemImage: actualSize ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                    )
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button {
                    PiTaskMediaHelper.copyImageToPasteboard(item.image)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(
                        copied ? L10n.t("已复制图片", "Copied") : L10n.t("复制图片", "Copy Image"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: copied ? PiTaskTheme.okColor : PiTaskTheme.accent))

                if let filePath = item.filePath, FileManager.default.fileExists(atPath: filePath) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("在访达中显示", "Reveal in Finder"))
                }

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            // Image viewport
            Group {
                if actualSize {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: item.image)
                            .padding(20)
                    }
                } else {
                    Image(nsImage: item.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(PiTaskTheme.canvasBackground)
        }
        .frame(minWidth: 680, idealWidth: 860, maxWidth: 1120, minHeight: 500, idealHeight: 640, maxHeight: 820)
        .background(PiTaskTheme.canvasBackground)
    }
}

// MARK: - In-Window Local File Preview Sheet (Zero Context-Switch Fallback)

struct LocalFilePreviewItem: Identifiable {
    let id = UUID()
    let path: String
    let line: Int?
}

struct LocalFilePreviewSheet: View {
    let item: LocalFilePreviewItem
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var fileURL: URL { URL(fileURLWithPath: item.path) }
    private var fileName: String { fileURL.lastPathComponent }
    private var fileExt: String { fileURL.pathExtension.lowercased() }

    private var fileText: String? {
        guard let data = try? Data(contentsOf: fileURL), data.count <= 2_000_000 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                let meta = PiTaskMediaHelper.fileIconAndColor(for: item.path)
                Image(systemName: meta.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(meta.color)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(fileName)
                            .font(.system(size: 13, weight: .semibold))
                        if let line = item.line {
                            PiTaskStatusBadge("L\(line)", tone: .info)
                        }
                    }
                    Text(item.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if let text = fileText {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { copied = false }
                    } label: {
                        Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制内容", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("在访达中显示", "Reveal in Finder"))

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let text = fileText {
                ScrollView([.vertical, .horizontal]) {
                    if fileExt == "md" || fileExt == "markdown" {
                        StreamingMarkdownView(text, baseDirectory: fileURL.deletingLastPathComponent().path)
                            .padding(18)
                    } else {
                        Text(NativeSyntaxHighlighter.highlight(code: text, language: fileExt))
                            .font(.system(size: 12.5, design: .monospaced))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(PiTaskTheme.canvasBackground)
            } else {
                PiTaskEmptyState(
                    icon: "doc.questionmark",
                    title: L10n.t("无法作为文本预览", "Cannot Preview as Text"),
                    subtitle: item.path
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 680, idealWidth: 860, maxWidth: 1120, minHeight: 500, idealHeight: 640, maxHeight: 820)
        .background(PiTaskTheme.canvasBackground)
    }
}
