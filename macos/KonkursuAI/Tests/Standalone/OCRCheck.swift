import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit

extension Bundle {
    static var module: Bundle { .main }
}

@main
struct OCRCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 2, TesseractOCR.isAvailable else {
            throw TenderError.invalidInput("Nurodykite testų aplanką ir įtraukite OCR išteklius.")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let width = 2200
        let height = 1500
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw TenderError.unreadable("Nepavyko sukurti OCR testinio vaizdo.")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 62, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        let lines = [
            "LIETUVOS VIEŠASIS PIRKIMAS",
            "Pirkimo numeris ABC123",
            "Ąžuolas ir įrenginių priežiūra",
            "Kiekis 25 vienetai",
            "Pasiūlymų pateikimo terminas",
            "Tiekėjų techninė specifikacija",
            "Darbų kokybės reikalavimai",
            "Žalių medžiagų pristatymas",
            "Įmonės pavadinimas ir adresas",
            "Užsakovo kontaktiniai duomenys",
            "Garantinių įsipareigojimų aprašymas",
            "Pateikti reikalingus dokumentus"
        ]
        for (index, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 80, y: height - 110 - index * 110)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        guard let image = context.makeImage() else {
            throw TenderError.unreadable("Nepavyko sukurti OCR testinio vaizdo.")
        }
        func check(_ pages: [SourcePage], expectedLocation: String) throws {
            let text = pages.map(\.text).joined(separator: " ")
            guard text.contains("ABC123"),
                  text.localizedCaseInsensitiveContains("Ąžuolas"),
                  text.localizedCaseInsensitiveContains("įrenginių"),
                  pages.allSatisfy({ $0.location.contains(expectedLocation) }) else {
                throw TenderError.unreadable("OCR testo rezultatas neatitiko lietuviško teksto ar šaltinio vietos: \(text)")
            }
        }
        guard let shortContext = CGContext(data: nil, width: 2000, height: 220, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw TenderError.unreadable("Nepavyko sukurti trumpo OCR testo.")
        }
        shortContext.setFillColor(CGColor(gray: 1, alpha: 1))
        shortContext.fill(CGRect(x: 0, y: 0, width: 2000, height: 220))
        let shortFont = CTFontCreateWithName("Helvetica" as CFString, 76, nil)
        let shortAttributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): shortFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        shortContext.textPosition = CGPoint(x: 40, y: 75)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "KONKURSAS ABC42 ĄŽUOLAS", attributes: shortAttributes)), shortContext)
        guard let shortImage = shortContext.makeImage() else {
            throw TenderError.unreadable("Nepavyko sukurti trumpo OCR vaizdo.")
        }
        let shortText = try TesseractOCR.recognize(shortImage, location: "Trumpas OCR testas")
            .map(\.text).joined(separator: " ").uppercased()
        guard shortText.contains("KONKURSAS"), shortText.contains("ĄŽUOLAS") else {
            throw TenderError.unreadable("Trumpas OCR testas neaptiko lietuviško teksto: \(shortText)")
        }
        try check(TesseractOCR.recognize(image, location: "Nuotrauka"), expectedLocation: "Nuotrauka")
        let pdfURL = directory.appendingPathComponent("Skenuotas_konkursas.pdf")
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let pdf = CGContext(pdfURL as CFURL, mediaBox: &rect, nil) else {
            throw TenderError.unreadable("Nepavyko sukurti skenuoto PDF.")
        }
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: rect)
        pdf.endPDFPage()
        pdf.closePDF()
        try check(DocumentProcessor.read(pdfURL), expectedLocation: "Puslapis 1")
        guard let formContext = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw TenderError.unreadable("Nepavyko sukurti skenuotos formos.")
        }
        formContext.setFillColor(CGColor(gray: 1, alpha: 1))
        formContext.fill(rect)
        for (index, line) in lines.prefix(8).enumerated() {
            formContext.textPosition = CGPoint(x: 80, y: height - 110 - index * 110)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), formContext)
        }
        formContext.textPosition = CGPoint(x: 80, y: 430)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Įmonės pavadinimas:", attributes: attributes)), formContext)
        formContext.textPosition = CGPoint(x: 80, y: 300)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Deklaracija:", attributes: attributes)), formContext)
        formContext.textPosition = CGPoint(x: 80, y: 175)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Įmonės kodas:", attributes: attributes)), formContext)
        formContext.textPosition = CGPoint(x: 1000, y: 175)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "123456789", attributes: attributes)), formContext)
        formContext.setStrokeColor(CGColor(gray: 0, alpha: 1))
        formContext.setLineWidth(4)
        formContext.move(to: CGPoint(x: 850, y: 420))
        formContext.addLine(to: CGPoint(x: 1850, y: 420))
        formContext.move(to: CGPoint(x: 850, y: 290))
        formContext.addLine(to: CGPoint(x: 1850, y: 290))
        formContext.move(to: CGPoint(x: 850, y: 165))
        formContext.addLine(to: CGPoint(x: 1850, y: 165))
        formContext.strokePath()
        guard let formImage = formContext.makeImage() else {
            throw TenderError.unreadable("Nepavyko sukurti skenuotos formos vaizdo.")
        }
        let formURL = directory.appendingPathComponent("Skenuota_forma.pdf")
        guard let formPDF = CGContext(formURL as CFURL, mediaBox: &rect, nil) else {
            throw TenderError.unreadable("Nepavyko sukurti skenuotos PDF formos.")
        }
        formPDF.beginPDFPage(nil)
        formPDF.draw(formImage, in: rect)
        formPDF.endPDFPage()
        formPDF.closePDF()
        let scan = try DocumentFiller.suggestPDFPositions(at: formURL)
        guard scan.issues.isEmpty, scan.suggestions.count == 1, let suggestion = scan.suggestions.first,
              suggestion.suggestedKey == "company_name", suggestion.page == 1,
              (800...900).contains(suggestion.bounds.minX), (410...450).contains(suggestion.bounds.minY),
              suggestion.bounds.width > 850 else {
            throw TenderError.unreadable("OCR PDF vietos atpažintos neteisingai: \(scan.suggestions.map { "\($0.label): \($0.bounds)" }); \(scan.issues)")
        }
        let filledFormURL = directory.appendingPathComponent("Skenuota_forma_uzpildyta.pdf")
        _ = try DocumentFiller.fillPDF(source: formURL, destination: filledFormURL, values: [:],
                                       positioned: [PDFPositionedText(page: 1, bounds: suggestion.bounds, value: "UAB Ąžuolas")])
        guard let filled = PDFDocument(url: filledFormURL),
              filled.page(at: 0)?.annotations.contains(where: { $0.contents == "UAB Ąžuolas" }) == true,
              PDFDocument(url: formURL)?.page(at: 0)?.annotations.isEmpty == true else {
            throw TenderError.unreadable("Skenuotos formos kopija nebuvo užpildyta arba pakeistas originalas.")
        }
        let croppedURL = directory.appendingPathComponent("Apkirpta_forma.pdf")
        guard let cropped = PDFDocument(url: formURL), let croppedPage = cropped.page(at: 0) else {
            throw TenderError.unreadable("Nepavyko atidaryti PDF apkirpimo testui.")
        }
        croppedPage.setBounds(CGRect(x: 30, y: 50, width: 2100, height: 1400), for: .cropBox)
        guard cropped.write(to: croppedURL) else { throw TenderError.unreadable("Nepavyko išsaugoti apkirptos formos.") }
        let croppedScan = try DocumentFiller.suggestPDFPositions(at: croppedURL)
        guard croppedScan.issues.isEmpty, croppedScan.suggestions.count == 1,
              let croppedSuggestion = croppedScan.suggestions.first,
              (800...900).contains(croppedSuggestion.bounds.minX), (410...450).contains(croppedSuggestion.bounds.minY) else {
            throw TenderError.unreadable("Apkirptos PDF formos koordinatės netikslios: \(croppedScan.suggestions.map(\.bounds)); \(croppedScan.issues)")
        }
        let rotatedPDFURL = directory.appendingPathComponent("Pasukta_forma.pdf")
        guard let rotatedPDF = PDFDocument(url: formURL), let rotatedPage = rotatedPDF.page(at: 0) else {
            throw TenderError.unreadable("Nepavyko atidaryti PDF pasukimo testui.")
        }
        rotatedPage.rotation = 90
        guard rotatedPDF.write(to: rotatedPDFURL) else { throw TenderError.unreadable("Nepavyko išsaugoti pasuktos formos.") }
        let rotatedScan = try DocumentFiller.suggestPDFPositions(at: rotatedPDFURL)
        guard rotatedScan.suggestions.isEmpty, rotatedScan.issues.count == 1 else {
            throw TenderError.unreadable("Pasukto PDF puslapio apribojimas nepraneštas.")
        }
        let imageURL = directory.appendingPathComponent("Nuotrauka.png")
        guard let destination = CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil) else {
            throw TenderError.unreadable("Nepavyko sukurti testinės nuotraukos.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw TenderError.unreadable("Nepavyko išsaugoti testinės nuotraukos.")
        }
        try check(DocumentProcessor.read(imageURL), expectedLocation: "Nuotrauka")
        guard let rotatedContext = CGContext(data: nil, width: height, height: width, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw TenderError.unreadable("Nepavyko sukurti pasuktos nuotraukos.")
        }
        rotatedContext.translateBy(x: CGFloat(height), y: 0)
        rotatedContext.rotate(by: .pi / 2)
        rotatedContext.draw(image, in: rect)
        guard let rotated = rotatedContext.makeImage() else {
            throw TenderError.unreadable("Nepavyko pasukti testinės nuotraukos.")
        }
        try check(TesseractOCR.recognize(rotated, location: "Pasuktas puslapis"), expectedLocation: "Pasuktas puslapis")
        let rotatedURL = directory.appendingPathComponent("Pasukta_nuotrauka.jpg")
        guard let rotatedDestination = CGImageDestinationCreateWithURL(rotatedURL as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw TenderError.unreadable("Nepavyko sukurti pasuktos JPEG nuotraukos.")
        }
        CGImageDestinationAddImage(rotatedDestination, rotated, [
            kCGImagePropertyOrientation: 6,
            kCGImageDestinationLossyCompressionQuality: 1.0
        ] as CFDictionary)
        guard CGImageDestinationFinalize(rotatedDestination) else {
            throw TenderError.unreadable("Nepavyko išsaugoti pasuktos JPEG nuotraukos.")
        }
        try check(DocumentProcessor.read(rotatedURL), expectedLocation: "Nuotrauka")
        let tsv = """
        level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext
        5\t1\t1\t1\t1\t1\t5\t5\t70\t20\t25\tNeaišku
        5\t1\t1\t1\t1\t2\t80\t5\t70\t20\t98\tpatikrinti
        5\t1\t1\t1\t1\t3\t155\t5\t70\t20\t98\toriginale
        """
        let uncertain = try TesseractOCR.pages(from: Data(tsv.utf8), location: "Puslapis 2")
        guard uncertain.count == 1, !uncertain[0].warnings.isEmpty,
              uncertain[0].location.contains("Puslapis 2") else {
            throw TenderError.unreadable("Neaiški OCR reikšmė nepažymėta arba prarastas puslapis.")
        }
        print("GERAI: vietinis lit+eng OCR atpažino lietuvišką tekstą, skenuotą PDF, nuotrauką, pasuktą vaizdą ir EXIF pasuktą JPEG.")
        print("GERAI: neaiški OCR eilutė pažymėta ir išsaugota jos puslapio vieta.")
        print("GERAI: skenuotos formos vieta ir cropBox koordinatės teisingos, užpildyta vieta ir deklaracija atmestos, apie pasuktą puslapį pranešta.")
        print("GERAI: PDF kopija užpildyta ir pakartotinai atidaryta, originalas nepakeistas.")
    }
}
