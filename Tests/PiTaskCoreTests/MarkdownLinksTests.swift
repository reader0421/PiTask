import Foundation
import Testing
@testable import PiTaskDesignSystem

@MainActor
@Suite("Markdown link resolution and extraction")
struct MarkdownLinksTests {
    @Test("Resolves unencoded CJK file:// URLs, angle-bracket destinations, and line numbers")
    func resolvesLocalPathsWithCJKAndLines() {
        let cjk = StreamingMarkdownView.resolveLocalPath(
            "file:///Users/reader/PiTask/tasks/T-108/artifacts/作品牛正式合批-20261225.md",
            baseDirectory: nil
        )
        #expect(cjk?.path == "/Users/reader/PiTask/tasks/T-108/artifacts/作品牛正式合批-20261225.md")
        #expect(cjk?.line == nil)

        let angle = StreamingMarkdownView.resolveLocalPath(
            "</Users/reader/PiTask/tasks/T-108/artifacts/作品牛正式合批-20261225.md#L42>",
            baseDirectory: nil
        )
        #expect(angle?.path == "/Users/reader/PiTask/tasks/T-108/artifacts/作品牛正式合批-20261225.md")
        #expect(angle?.line == 42)

        let rel = StreamingMarkdownView.resolveLocalPath("artifacts/spec.md:18", baseDirectory: "/tmp/t-1")
        #expect(rel?.path == "/tmp/t-1/artifacts/spec.md")
        #expect(rel?.line == 18)

        #expect(StreamingMarkdownView.resolveLocalPath("https://example.com", baseDirectory: "/tmp") == nil)
        #expect(StreamingMarkdownView.resolveLocalPath("pitask://task/T-1", baseDirectory: "/tmp") == nil)
    }

    @Test("Extracts markdown links, directories, web URLs, and skips code blocks/inline code")
    func extractsLinksWithoutCodeNoise() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-md-links-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdFile = dir.appendingPathComponent("作品牛正式合批-20261225.md")
        try "# hi".write(to: mdFile, atomically: true, encoding: .utf8)

        let sample = """
        1. 查看 [正式合批说明](<\(mdFile.path)>) 和 [重复引用](\(mdFile.path))。
        2. 目录：[\(dir.lastPathComponent)](\(dir.path))
        3. 文档 https://example.com/docs。
        4. 行内代码 `https://ignored.example.com` 和 `/Users/ignored/file.md` 不应提取。

        ```
        [代码块内](https://ignored-fence.example.com)
        ```
        """

        let links = StreamingMarkdownView.extractLinks(from: sample, baseDirectory: dir.path)
        #expect(links.count == 3)
        if case let .localFile(path, line) = links[0].kind {
            #expect(path == mdFile.standardizedFileURL.path)
            #expect(line == nil)
            #expect(links[0].exists == true)
            #expect(links[0].displayTitle == "正式合批说明")
        } else {
            Issue.record("Expected localFile first, got \(links[0].kind)")
        }
        if case let .localDirectory(path) = links[1].kind {
            #expect(path == dir.standardizedFileURL.path)
            #expect(links[1].exists == true)
        } else {
            Issue.record("Expected localDirectory second, got \(links[1].kind)")
        }
        if case let .webURL(url) = links[2].kind {
            #expect(url.absoluteString == "https://example.com/docs")
        } else {
            Issue.record("Expected webURL third, got \(links[2].kind)")
        }
    }

    @Test("Parses multi-image lines, streaming incomplete trailing images, and mixed inline images")
    func parsesMultiImageLinesAndStreamingGracefully() {
        let twoOnOneLine = "![样片 1](./434-thumb.jpg) ![样片 2](./435-thumb.jpg)"
        let blocks = StreamingMarkdownView.parseBlocks(twoOnOneLine, isStreaming: false)
        #expect(blocks == [
            .imageGallery([
                .init(alt: "样片 1", source: "./434-thumb.jpg"),
                .init(alt: "样片 2", source: "./435-thumb.jpg"),
            ]),
        ])

        // While the second image on the same line is still streaming, keep the first image rendered without flicker
        let midStream = "![样片 1](./434-thumb.jpg) ![样片 2](./435-th"
        let streamingBlocks = StreamingMarkdownView.parseBlocks(midStream, isStreaming: true)
        #expect(streamingBlocks == [
            .image(alt: "样片 1", source: "./434-thumb.jpg"),
        ])

        // <br>-separated images on one line also form a gallery
        let brLine = "![A](<./a (1).png>)<br/>![B](./b.png \"Title\")"
        #expect(StreamingMarkdownView.parseBlocks(brLine) == [
            .imageGallery([
                .init(alt: "A", source: "./a (1).png"),
                .init(alt: "B", source: "./b.png"),
            ]),
        ])
    }
}
