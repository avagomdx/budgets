import UIKit
import Vision

/// Reads the total from a photo of a receipt, on your iPhone itself.
enum ReceiptScanner {
    static func total(in image: UIImage) async -> Decimal? {
        guard let picture = image.cgImage else { return nil }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        return await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["nl-NL", "en-US", "de-DE"]
            let handler = VNImageRequestHandler(cgImage: picture, orientation: orientation)
            try? handler.perform([request])
            let pieces = (request.results ?? []).compactMap { item -> Piece? in
                item.topCandidates(1).first.map { Piece(text: $0.string, box: item.boundingBox) }
            }
            return ReceiptText.total(in: rows(pieces))
        }.value
    }

    struct Piece {
        let text: String
        /// From 0 to 1, with the origin at the bottom left.
        let box: CGRect
    }

    /// "TOTAAL" on the left and "12,50" on the right are found separately; this puts them on one line.
    static func rows(_ pieces: [Piece]) -> [String] {
        var rows: [(y: CGFloat, height: CGFloat, pieces: [Piece])] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.indices.last, abs(rows[last].y - piece.box.midY) < max(rows[last].height, piece.box.height) * 0.6 {
                rows[last].pieces.append(piece)
            } else {
                rows.append((piece.box.midY, piece.box.height, [piece]))
            }
        }
        return rows.map { row in
            row.pieces.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }
}

enum ReceiptText {
    private static let totals = ["te betalen", "totaal", "total", "amount due", "summe", "gesamt", "zu zahlen", "bedrag"]
    private static let notTotals = ["subtotaal", "sub totaal", "subtotal", "sub total", "btw", "vat", "mwst", "korting",
                                    "discount", "voordeel", "bespaard", "aantal", "items"]
    private static let cash = ["contant", "cash", "wisselgeld", "terug", "change", "gegeben"]

    /// The amount on the line that says it's the total, or else the highest amount.
    static func total(in lines: [String]) -> Decimal? {
        func contains(_ line: String, _ words: [String]) -> Bool {
            let lower = line.lowercased()
            return words.contains { lower.contains($0) }
        }
        for word in totals {
            let found = lines
                .filter { contains($0, [word]) && !contains($0, notTotals) }
                .compactMap { amounts(in: $0).last }
            if let highest = found.max(), highest > 0 { return highest }
        }
        return lines.filter { !contains($0, notTotals + cash) }.flatMap(amounts).max()
    }

    /// Amounts with two decimals: "12,50", "1.234,56" and "12.50".
    static func amounts(in line: String) -> [Decimal] {
        guard let pattern = try? NSRegularExpression(pattern: #"(?<![\d.,])(\d{1,3}(?:[. ]\d{3})+|\d+)\s?[.,]\s?(\d{2})(?![\d%]|[.,]\d)"#) else { return [] }
        let range = NSRange(line.startIndex..., in: line)
        return pattern.matches(in: line, range: range).compactMap { match in
            guard let whole = Range(match.range(at: 1), in: line), let cents = Range(match.range(at: 2), in: line) else { return nil }
            return Decimal(string: line[whole].filter(\.isNumber) + "." + line[cents], locale: Locale(identifier: "en_US_POSIX"))
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
