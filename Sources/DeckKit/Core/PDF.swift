//
//  PDF.swift
//  DeckKit
//
//  The deck as a PDF — rendered from the file, not from the model.
//

import Foundation
import PDFTools

/// A PDF twin of a `.pptx`, rendered by macOS itself.
///
/// From the written file, so it shows what a reader gets — the same test
/// the previews pass, through the same renderer. Quick Look's full preview
/// of a `.pptx` (`qlmanage -p`, not the `-t` thumbnail) is one HTML page
/// holding **every** slide, with pictures and native charts beside it as
/// attachments; WebKit prints it a slide to a page. Nothing to install, and
/// the text stays text.
///
/// It inherits Quick Look's limits: a native pie is one undivided circle,
/// as it is in the previews. `[chart pie drawn]` is the way round.
public enum PDF {

    /// Renders `pptx` to `destination`, replacing it. Returns the size.
    @MainActor
    @discardableResult
    public static func render(_ pptx: URL, to destination: URL) async throws -> Int {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try quickLook(pptx, into: work)

        /// qlmanage names its output `<input>.qlpreview`, inside `-o`.
        let preview = work.appendingPathComponent(pptx.lastPathComponent + ".qlpreview")
            .appendingPathComponent("Preview.html")
        guard let html = try? String(contentsOf: preview, encoding: .utf8) else {
            throw DeckError.pdfFailed("Quick Look produced no preview of \(pptx.lastPathComponent)")
        }
        guard let size = slideSize(in: html) else {
            throw DeckError.pdfFailed("Quick Look's preview did not say how big a slide is")
        }
        do { try paged(html, size: size).write(to: preview, atomically: true, encoding: .utf8) }
        catch { throw DeckError.pdfFailed("could not prepare the preview: \(error.localizedDescription)") }

        let data: Data
        do {
            data = try await PDFTools.renderHTML(preview, options: .init(pageSize: size, margin: 0, settle: 0.3))
        } catch {
            throw DeckError.pdfFailed(error.localizedDescription)
        }
        do { try data.write(to: destination, options: .atomic) }
        catch { throw DeckError.cannotWrite(destination.path) }
        return data.count
    }

    /// The slide's size in points, as the preview's own stylesheet gives it
    /// — `div.slide, div.loading-slide { width: 960; height: 540;}` — so a
    /// 4:3 deck comes out 720 × 540 without being told.
    static func slideSize(in html: String) -> CGSize? {
        guard let rule = html.range(of: #"div\.slide, div\.loading-slide\s*\{\s*width:\s*(\d+(?:\.\d+)?);\s*height:\s*(\d+(?:\.\d+)?)"#,
                                    options: .regularExpression) else { return nil }
        let numbers = html[rule].split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard numbers.count == 2, numbers[0] > 0, numbers[1] > 0 else { return nil }
        return CGSize(width: numbers[0], height: numbers[1])
    }

    /// The preview, made to print a slide to a page.
    ///
    /// Quick Look lays the slides out for a screen: stacked, five points
    /// apart, on a grey ground. Its print styles drop the grey and the
    /// shadows, but not the gaps or the body's margin. And without `exact`
    /// colour WebKit prints no backgrounds at all — measured: every ground
    /// came out white and white type was darkened to grey to stay legible.
    static func paged(_ html: String, size: CGSize) -> String {
        let css = """
            <style type="text/css">
            @page { size: \(Int(size.width))px \(Int(size.height))px; margin: 0 }
            * { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important }
            html, body { margin: 0 !important; padding: 0 !important; background: none !important }
            div.slide { margin: 0 !important; -webkit-box-shadow: none !important; box-shadow: none !important;
                        break-after: page }
            div.loading-slide { display: none !important }
            </style>
            """
        guard let end = html.range(of: "</head>", options: .caseInsensitive) else { return css + html }
        return html.replacingCharacters(in: end.lowerBound..<end.lowerBound, with: css)
    }

    private static func quickLook(_ file: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        process.arguments = ["-p", "-o", directory.path, file.path]
        /// Silenced: qlmanage is chatty on stdout and writes plugin warnings
        /// to stderr even when it succeeds.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw DeckError.pdfFailed("could not start qlmanage: \(error.localizedDescription)") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DeckError.pdfFailed("qlmanage exited \(process.terminationStatus)")
        }
    }
}
