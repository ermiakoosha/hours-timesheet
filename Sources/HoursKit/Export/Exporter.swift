import Foundation
import SwiftUI
import AppKit

struct ExportResult {
    let folder: URL
    let pngURL: URL
    let xlsxURL: URL
    let pdfURL: URL
    let image: NSImage
    let data: TimesheetData

    var allFiles: [URL] { [pngURL, pdfURL, xlsxURL] }
}

enum ExportError: LocalizedError {
    case renderFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .renderFailed: return "the timesheet image could not be rendered"
        case .encodeFailed: return "the timesheet image could not be encoded as PNG"
        }
    }
}

@MainActor
enum Exporter {

    /// Where periods are written. One folder per period, so re-exporting
    /// overwrites in place rather than piling up files.
    static func folder(for period: PayPeriod) -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return documents
            .appendingPathComponent("Hours", isDirectory: true)
            .appendingPathComponent(Fmt.periodFolderName(period), isDirectory: true)
    }

    static func export(period: PayPeriod,
                       days: [DayEntry],
                       settings: Settings,
                       job: Job,
                       summary: PeriodSummary,
                       into parent: URL? = nil) throws -> ExportResult {

        let data = TimesheetData.build(period: period, days: days, settings: settings,
                                            job: job, summary: summary)

        let dir = parent.map { $0.appendingPathComponent(Fmt.periodFolderName(period), isDirectory: true) }
            ?? folder(for: period)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Image
        let renderer = ImageRenderer(content: TimesheetView(data: data))
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else { throw ExportError.renderFailed }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw ExportError.encodeFailed
        }
        let pngURL = dir.appendingPathComponent("timesheet.png")
        try pngData.write(to: pngURL, options: .atomic)

        let image = NSImage(size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
        image.addRepresentation(rep)

        // PDF, drawn as vectors rather than a picture of the image, so it stays
        // sharp when printed.
        let pdfURL = dir.appendingPathComponent("timesheet.pdf")
        try writePDF(TimesheetView(data: data), to: pdfURL)

        // Spreadsheet
        let xlsxURL = dir.appendingPathComponent("timesheet.xlsx")
        let xlsxData = XLSXWriter.data(for: data.makeSheet(), created: data.generatedAt)
        try xlsxData.write(to: xlsxURL, options: .atomic)

        return ExportResult(folder: dir, pngURL: pngURL, xlsxURL: xlsxURL,
                            pdfURL: pdfURL, image: image, data: data)
    }

    static func writePDF<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        var thrown: Error?

        renderer.render { size, renderInContext in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(url: url as CFURL),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
                thrown = ExportError.renderFailed
                return
            }
            context.beginPDFPage(nil)
            renderInContext(context)
            context.endPDFPage()
            context.closePDF()
        }

        if let thrown { throw thrown }
    }
}
