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

struct CustomerPriceTotal: Equatable {
    var currency: String
    var net: Decimal
    var vat: Decimal?
    var total: Decimal?
}

struct InternalProfit: Equatable {
    var currency: String
    var amount: Decimal
}

enum CostCalculator {
    static func validateEstimateCurrencies(_ materials: [TenderMaterial]) throws {
        for material in materials where material.unitCost != nil {
            guard material.currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "EUR" else {
                throw TenderError.invalidInput("Bendra sąmata skaičiuojama tik EUR; pozicijos „\(material.name)“ savikainos valiuta nežinoma arba kitokia.")
            }
        }
    }

    static func sellingPrice(unitCost: Decimal, markupPercent: Decimal, fractionDigits: Int = 2) throws -> Decimal {
        guard unitCost >= 0, markupPercent >= 0, (0...6).contains(fractionDigits) else {
            throw TenderError.invalidInput("Savikaina ir antkainis turi būti neneigiami; apvalinimas – nuo 0 iki 6 skaitmenų.")
        }
        return round(unitCost * (1 + markupPercent / 100), digits: fractionDigits)
    }

    static func completeUnitSellingPrice(_ material: TenderMaterial) throws -> Decimal {
        try completeUnitSellingPrice(unitCost: material.unitCost, labor: material.laborCost,
                                     transport: material.transportCost, additional: material.additionalCost,
                                     overhead: material.overheadCost, risk: material.riskReserve,
                                     markup: material.markupPercent)
    }

    static func completeUnitSellingPrice(unitCost: Decimal?, labor: Decimal?, transport: Decimal?,
                                         additional: Decimal?, overhead: Decimal?, risk: Decimal?,
                                         markup: Decimal?) throws -> Decimal {
        guard let materialCost = unitCost, let labor, let transport, let additional,
              let overhead, let risk, let markup else {
            throw TenderError.invalidInput("Įrašykite visas vieneto išlaidas ir antkainį; nežinomos reikšmės nelaikomos nuliu.")
        }
        guard [materialCost, labor, transport, additional, overhead, risk, markup].allSatisfy({ $0 >= 0 }) else {
            throw TenderError.invalidInput("Išlaidos ir antkainis negali būti neigiami.")
        }
        return try sellingPrice(unitCost: materialCost + labor + transport + additional + overhead + risk,
                                markupPercent: markup)
    }

    static func proposeSellingPrices(_ materials: [TenderMaterial], markupPercent: Decimal) throws -> [TenderMaterial] {
        guard markupPercent >= 0 else {
            throw TenderError.invalidInput("Antkainis negali būti neigiamas.")
        }
        return try materials.compactMap { material in
            guard material.status == .confirmed, !material.sellingPriceConfirmed, let cost = material.unitCost else {
                return nil
            }
            var updated = material
            updated.unitSellingPrice = try sellingPrice(unitCost: cost, markupPercent: markupPercent)
            updated.sellingPriceConfirmed = false
            updated.markupPercent = markupPercent
            return updated
        }
    }

    static func proposeCompleteSellingPrices(_ materials: [TenderMaterial], markupPercent: Decimal) throws -> [TenderMaterial] {
        guard markupPercent >= 0 else {
            throw TenderError.invalidInput("Antkainis negali būti neigiamas.")
        }
        return try materials.compactMap { material in
            guard material.status == .confirmed, !material.sellingPriceConfirmed,
                  material.unitCost != nil, material.laborCost != nil, material.transportCost != nil,
                  material.additionalCost != nil, material.overheadCost != nil, material.riskReserve != nil else {
                return nil
            }
            var updated = material
            updated.markupPercent = markupPercent
            updated.unitSellingPrice = try completeUnitSellingPrice(updated)
            updated.sellingPriceConfirmed = false
            return updated
        }
    }

    static func confirmedCustomerTotal(_ materials: [TenderMaterial]) -> CustomerPriceTotal? {
        guard !materials.isEmpty else { return nil }
        var net = Decimal.zero
        var vat = Decimal.zero
        var hasAllVAT = true
        var currency: String?
        for material in materials {
            guard material.status == .confirmed, material.sellingPriceConfirmed,
                  let price = material.unitSellingPrice, price >= 0,
                  let quantityText = material.quantity, let quantity = parseDecimal(quantityText), quantity > 0,
                  let itemCurrency = material.currency?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !itemCurrency.isEmpty else { return nil }
            if let currency, currency != itemCurrency { return nil }
            currency = itemCurrency
            let lineNet = round(price * quantity, digits: 2)
            net += lineNet
            if let rate = material.vatRate, (0...100).contains(rate) {
                vat += round(lineNet * rate / 100, digits: 2)
            } else {
                hasAllVAT = false
            }
        }
        guard let currency else { return nil }
        return CustomerPriceTotal(currency: currency, net: net, vat: hasAllVAT ? vat : nil,
                                  total: hasAllVAT ? net + vat : nil)
    }

    static func confirmedInternalProfit(_ materials: [TenderMaterial]) -> InternalProfit? {
        guard let total = confirmedCustomerTotal(materials) else { return nil }
        var costs = Decimal.zero
        for material in materials {
            guard let quantityText = material.quantity, let quantity = parseDecimal(quantityText),
                  let unitCost = material.unitCost, let labor = material.laborCost,
                  let transport = material.transportCost, let additional = material.additionalCost,
                  let overhead = material.overheadCost, let risk = material.riskReserve,
                  [unitCost, labor, transport, additional, overhead, risk].allSatisfy({ $0 >= 0 }) else {
                return nil
            }
            costs += round((unitCost + labor + transport + additional + overhead + risk) * quantity, digits: 2)
        }
        return InternalProfit(currency: total.currency, amount: total.net - costs)
    }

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
        guard !input.materials.isEmpty else {
            throw TenderError.invalidInput("Sąmata nežinoma: nėra medžiagų arba darbų pozicijų.")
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
