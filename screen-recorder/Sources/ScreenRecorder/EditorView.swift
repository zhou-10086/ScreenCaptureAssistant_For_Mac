import AppKit
import AVFoundation
import SwiftUI

// MARK: - 视频条目

struct VideoItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var thumbnail: NSImage?
    var duration: Double = 0
    var size: Int64 = 0
    var createdAt: Date?

    var name: String { url.lastPathComponent }
    var dateText: String {
        guard let d = createdAt else { return "" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
    var sizeText: String {
        let b = Double(size)
        if b >= 1_073_741_824 { return String(format: "%.2f GB", b / 1_073_741_824) }
        if b >= 1_048_576 { return String(format: "%.1f MB", b / 1_048_576) }
        return String(format: "%.0f KB", b / 1024)
    }
}

// MARK: - 编辑器

struct EditorView: View {
    var initialSelectionURL: URL? = nil

    @State private var items: [VideoItem] = []
    @State private var selection: VideoItem?
    @State private var startT: Double = 0
    @State private var endT: Double = 0
    @State private var isExporting = false
    @State private var statusText = ""
    @State private var previewImage: NSImage?
    @State private var filmstrip: [NSImage] = []
    @State private var showRename = false
    @State private var renameText = ""

    var body: some View {
        HSplitView {
            // 左侧：视频列表
            VStack(alignment: .leading, spacing: 8) {
                Text("我的录制").font(.headline).padding(.top, 12)
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("还没有录制视频\n点击菜单栏图标开始录制吧")
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(items) { item in
                                row(item)
                                    .contentShape(Rectangle())
                                    .background(selection == item ? Color.accentColor.opacity(0.15) : Color.clear)
                                    .cornerRadius(6)
                                    .onTapGesture { selection = item }
                            }
                        }
                        .padding(6)
                    }
                }
                Button {
                    refresh()
                } label: {
                    Label("刷新列表", systemImage: "arrow.clockwise")
                }
                .padding(.bottom, 10)
            }
            .frame(minWidth: 260, idealWidth: 300, maxWidth: 340)

            // 右侧：预览与编辑
            Group {
                if let sel = selection {
                    detail(sel)
                } else {
                    Text("从左侧选择要编辑的视频")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Color(red: 0.0, green: 0.85, blue: 1.0))
        .frame(minWidth: 960, minHeight: 600)
        .onAppear {
            refresh()
            if let url = initialSelectionURL, let found = items.first(where: { $0.url == url }) {
                selection = found
            }
        }
        .onChange(of: selection) { _, newValue in
            loadPlayer(newValue)
        }
        .onChange(of: endT) { _, newVal in
            if let item = selection {
                loadPreviewFrame(at: newVal, item: item)
            }
        }
        .alert("重命名视频", isPresented: $showRename) {
            TextField("文件名", text: $renameText)
            Button("取消", role: .cancel) { }
            Button("确定") {
                if let sel = selection {
                    rename(sel, to: renameText)
                }
            }
        }
    }

    // MARK: 列表行

    private func row(_ item: VideoItem) -> some View {
        HStack(spacing: 10) {
            if let thumb = item.thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black.opacity(0.12), lineWidth: 1))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.08))
                    Image(systemName: "video")
                        .font(.system(size: 18))
                        .foregroundColor(.secondary)
                }
                .frame(width: 96, height: 54)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .lineLimit(1)
                    .font(.system(size: 12, weight: .medium))
                Text("\(item.dateText) · 时长 \(formatTime(item.duration)) · \(item.sizeText)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    // MARK: 详情

    private func detail(_ item: VideoItem) -> some View {
        let safeDuration = max(0.1, item.duration.isFinite ? item.duration : 0)
        return VStack(alignment: .leading, spacing: 10) {
            // 预览区：显示与进度条（结束时间）同步的画面帧
            ZStack {
                if let preview = previewImage {
                    Image(nsImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else if let thumb = item.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(Color.black.opacity(0.85))
                }
                VStack {
                    Spacer()
                    HStack {
                        Button {
                            NSWorkspace.shared.open(item.url)
                        } label: {
                            Label("播放视频", systemImage: "play.fill")
                        }
                        .controlSize(.large)
                        Spacer()
                    }
                    .padding(12)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 240)
            .background(Color.black.opacity(0.2))
            .cornerRadius(8)

            HStack {
                Text(item.name).font(.headline).lineLimit(1)
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                }
                Button {
                    renameText = item.name
                    showRename = true
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    delete(item)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }

            // 修剪
            VStack(alignment: .leading, spacing: 6) {
                Text("画面修剪（导出选中的片段）").font(.subheadline).bold()
                HStack {
                    Text("开始 \(formatTime(startT))").font(.caption).frame(width: 90, alignment: .leading)
                    Text("结束 \(formatTime(endT))").font(.caption).frame(width: 90, alignment: .trailing)
                }
                FilmstripView(frames: filmstrip, duration: safeDuration, currentTime: $startT, accent: .blue)
                    .frame(height: 40)
                FilmstripView(frames: filmstrip, duration: safeDuration, currentTime: $endT, accent: .red)
                    .frame(height: 40)
                HStack {
                    Text("片段时长 \(formatTime(endT - startT))").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    if isExporting {
                        ProgressView().controlSize(.small)
                        Text("正在导出…").font(.caption).foregroundColor(.secondary)
                    } else {
                        Button {
                            exportTrim(item)
                        } label: {
                            Label("导出修剪版", systemImage: "square.and.arrow.up")
                        }
                        .disabled(endT - startT < 0.1)
                    }
                }
                if !statusText.isEmpty {
                    Text(statusText).font(.caption).foregroundColor(.secondary)
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.06))
            .cornerRadius(8)

            Spacer()
        }
        .padding(14)
    }

    // MARK: 逻辑

    private func refresh() {
        let dir = videoFolderURL()
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        let mp4s = files.filter { $0.pathExtension.lowercased() == "mp4" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        items = mp4s.map { url in
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return VideoItem(url: url,
                             duration: Self.duration(of: url),
                             size: Int64(vals?.fileSize ?? 0),
                             createdAt: vals?.contentModificationDate)
        }
        loadThumbnails()
        if selection == nil { selection = items.first }
    }

    private func loadThumbnails() {
        let current = items
        for (i, item) in current.enumerated() {
            DispatchQueue.global(qos: .utility).async {
                let thumb = Self.thumbnail(of: item.url)
                DispatchQueue.main.async {
                    if i < items.count {
                        items[i].thumbnail = thumb
                    }
                }
            }
        }
    }

    private func loadPlayer(_ item: VideoItem?) {
        guard let item = item else { return }
        startT = 0
        endT = item.duration
        statusText = ""
        previewImage = item.thumbnail
        loadPreviewFrame(at: 0, item: item)
        loadFilmstrip(item: item)
    }

    private func loadFilmstrip(item: VideoItem) {
        DispatchQueue.global(qos: .userInitiated).async {
            let frames = Self.filmstripFrames(of: item.url, duration: item.duration, count: 24)
            DispatchQueue.main.async {
                if self.selection?.url == item.url {
                    self.filmstrip = frames
                }
            }
        }
    }

    static func filmstripFrames(of url: URL, duration: Double, count: Int) -> [NSImage] {
        guard duration > 0.1, count > 1 else { return [] }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 90)
        var frames: [NSImage] = []
        for i in 0..<count {
            let t = Double(i) * duration / Double(count)
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                frames.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        return frames
    }

    private func loadPreviewFrame(at time: Double, item: VideoItem) {
        DispatchQueue.global(qos: .userInitiated).async {
            let img = Self.frame(at: time, of: item.url)
            DispatchQueue.main.async {
                if self.selection?.url == item.url {
                    self.previewImage = img
                }
            }
        }
    }

    static func frame(at time: Double, of url: URL) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 720, height: 405)
        let t = CMTime(seconds: max(0, time), preferredTimescale: 600)
        guard let cg = try? gen.copyCGImage(at: t, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func exportTrim(_ item: VideoItem) {
        let trimStart = min(startT, endT)
        let trimEnd = max(startT, endT)
        guard trimEnd > trimStart + 0.1 else { return }
        isExporting = true
        statusText = ""
        let asset = AVURLAsset(url: item.url)
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: CMTime(seconds: trimStart, preferredTimescale: 600),
                                duration: CMTime(seconds: trimEnd - trimStart, preferredTimescale: 600))
        guard let srcVideo = asset.tracks(withMediaType: .video).first,
              let vt = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            isExporting = false
            statusText = "导出失败：无法读取视频轨道"
            return
        }
        do {
            try vt.insertTimeRange(range, of: srcVideo, at: .zero)
            vt.preferredTransform = srcVideo.preferredTransform
        } catch {
            isExporting = false
            statusText = "导出失败：\(error.localizedDescription)"
            return
        }
        if let srcAudio = asset.tracks(withMediaType: .audio).first,
           let at = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? at.insertTimeRange(range, of: srcAudio, at: .zero)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            isExporting = false
            statusText = "导出失败：无法创建导出器"
            return
        }
        let base = item.url.deletingPathExtension().lastPathComponent
        let outURL = item.url.deletingLastPathComponent().appendingPathComponent("\(base)_修剪.mp4")
        exporter.outputURL = outURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = false
        exporter.exportAsynchronously {
            DispatchQueue.main.async {
                self.isExporting = false
                if exporter.status == .completed {
                    self.statusText = "已导出：\(outURL.lastPathComponent)"
                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                } else {
                    self.statusText = "导出失败：\(exporter.error?.localizedDescription ?? "未知错误")"
                }
            }
        }
    }

    private func delete(_ item: VideoItem) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "删除这个视频？"
        a.informativeText = item.name
        a.addButton(withTitle: "删除")
        a.addButton(withTitle: "取消")
        if a.runModal() == .alertFirstButtonReturn {
            try? FileManager.default.removeItem(at: item.url)
            if selection?.url == item.url { selection = nil }
            refresh()
        }
    }

    /// 重命名文件
    private func rename(_ item: VideoItem, to name: String) {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !trimmed.lowercased().hasSuffix(".mp4") { trimmed += ".mp4" }
        let newURL = item.url.deletingLastPathComponent().appendingPathComponent(trimmed)
        guard newURL != item.url else { return }
        guard !FileManager.default.fileExists(atPath: newURL.path) else {
            statusText = "重命名失败：已存在同名文件"
            return
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: newURL)
            statusText = "已重命名为 \(trimmed)"
            refresh()
            if let found = items.first(where: { $0.url == newURL }) {
                selection = found
            }
        } catch {
            statusText = "重命名失败：\(error.localizedDescription)"
        }
    }

    // MARK: 静态辅助

    static func duration(of url: URL) -> Double {
        let asset = AVURLAsset(url: url)
        let d = CMTimeGetSeconds(asset.duration)
        return (d.isFinite && d > 0) ? d : 0
    }

    static func thumbnail(of url: URL) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 180)
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        guard let cg = try? gen.copyCGImage(at: time, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - 胶片式进度条（逐帧画面展示，拖动定位）

struct FilmstripView: View {
    let frames: [NSImage]
    let duration: Double
    @Binding var currentTime: Double
    var accent: Color = .blue

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if frames.isEmpty {
                    Rectangle()
                        .fill(Color.gray.opacity(0.15))
                } else {
                    HStack(spacing: 1) {
                        ForEach(0..<frames.count, id: \.self) { i in
                            Image(nsImage: frames[i])
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: itemWidth(geo.size.width), height: geo.size.height)
                                .clipped()
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    .clipped()
                }
                // 当前位置指示线
                Rectangle()
                    .fill(accent)
                    .frame(width: 2.5, height: geo.size.height)
                    .offset(x: progress * geo.size.width - 1.25)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        currentTime = frac * duration
                    }
            )
        }
        .frame(height: 40)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func itemWidth(_ total: CGFloat) -> CGFloat {
        let n = CGFloat(max(frames.count, 1))
        return max((total - CGFloat(n - 1)) / n, 1)
    }
}
