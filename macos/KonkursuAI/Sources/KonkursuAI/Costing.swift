import Foundation

struct EstimateMaterial: Equatable, Identifiable {
    var id: String
    var name: String
    var quantity: Decimal
    var unitCost: Decimal?
}

struct CostingInput: Equatable {
    var materials: [EstimateMaterial]
    var labor: Decimal
    var transport: Decimal
    var additional: Decimal
    var reservePercent: Decimal
    var markupPercent: Decimal
    var vatPercent: Decimal
    var fractionDigits: Int = 2
}

struct CostEstimate: Equatable {
    var materialCost: Decimal
    var directCost: Decimal
    var reserve: Decimal
    var costWithReserve: Decimal
    var profit: Decimal?
    var netPrice: Decimal?
    var vat: Decimal?
    var total: Decimal?
    var missingPriceItems: [String]
}

enum CostCalculator {
    static func parseDecimal(_ rawValue: String) -> Decimal? {
        let cleaned = rawValue
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard cleaned.range(
            of: #"^[+-]?[0-9]+([.,][0-9]+)?$"#,
            options: .regularExpression
        ) != nil else { return nil }
        return Decimal(
            string: cleaned.replacingOccurrences(of: ",", with: "."),
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    static func calculate(_ input: CostingInput) throws -> CostEstimate {
        guard (0...6).contains(input.fractionDigits) else {
            throw TenderError.invalidInput("Apvalinimo tikslumas turi būti nuo 0 iki 6 skaitmenų.")
        }
        let costs = [input.labor, input.transport, input.additional]
        guard costs.allSatisfy({ $0 >= 0 }),
              input.reservePercent >= 0,
              input.markupPercent >= 0,
              (0...100).contains(input.vatPercent) else {
            throw TenderError.invalidInput("Išlaidos ir antkainiai negali būti neigiami; PVM turi būti nuo 0 iki 100 %.")
        }
        for material in input.materials {
            guard material.quantity > 0,
                  material.unitCost.map({ $0 >= 0 }) ?? true else {
                throw TenderError.invalidInput("Medžiagos kiekis turi būti teigiamas, o žinoma savikaina – neneigiama.")
            }
        }

        let pricedMaterials = input.materials.compactMap { material -> Decimal? in
            material.unitCost.map { material.quantity * $0 }
        }
        let materialCost = round(pricedMaterials.reduce(0, +), digits: input.fractionDigits)
        let directCost = round(
            materialCost + input.labor + input.transport + input.additional,
            digits: input.fractionDigits
        )
        let reserve = round(directCost * input.reservePercent / 100, digits: input.fractionDigits)
        let costWithReserve = round(directCost + reserve, digits: input.fractionDigits)
        let isComplete = input.materials.allSatisfy { $0.unitCost != nil }
        let profit = isComplete
            ? round(costWithReserve * input.markupPercent / 100, digits: input.fractionDigits)
            : nil
        let netPrice = profit.map { round(costWithReserve + $0, digits: input.fractionDigits) }
        let vat = netPrice.map { round($0 * input.vatPercent / 100, digits: input.fractionDigits) }
        let total: Decimal?
        if let netPrice, let vat {
            total = round(netPrice + vat, digits: input.fractionDigits)
        } else {
            total = nil
        }

        return CostEstimate(
            materialCost: materialCost,
            directCost: directCost,
            reserve: reserve,
            costWithReserve: costWithReserve,
            profit: profit,
            netPrice: netPrice,
            vat: vat,
            total: total,
            missingPriceItems: input.materials.filter { $0.unitCost == nil }.map(\.name)
        )
    }

    private static func round(_ value: Decimal, digits: Int) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, digits, .plain)
        return result
    }

}
