import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@main
struct KonkursuAIApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Konkursų AI") {
            Group {
                if let store = state.store {
                    TenderDashboard(store: store)
                } else {
                    ContentUnavailableView(
                        "Nepavyko paleisti programos",
                        systemImage: "externaldrive.badge.exclamationmark",
                        description: Text(state.errorMessage ?? "Nepavyko atverti vietinės duomenų bazės.")
                    )
                    .frame(minWidth: 700, minHeight: 420)
                    .toolbar {
                        Button("Bandyti dar kartą") { state.openStore() }
                    }
                }
            }
        }
        .defaultSize(width: 1280, height: 820)
    }
}

@MainActor
private final class AppState: ObservableObject {
    @Published var store: TenderStore?
    @Published var errorMessage: String?

    init() {
        openStore()
    }

    func openStore() {
        do {
            store = try TenderStore()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct TenderDashboard: View {
    @ObservedObject var store: TenderStore
    @StateObject private var workflow: TenderWorkflow
    @State private var newTenderTitle = ""
    @State private var isCreatingTender = false
    @State private var isChoosingDocuments = false
    @State private var isShowingSettings = false
    @State private var isShowingCompany = false
    @State private var isShowingPriceLists = false
    @State private var isCreatingField = false
    @State private var selectedEvidence: Evidence?
    @State private var chatQuestion = ""
    @State private var chatAnswer: ChatAnswer?
    @State private var isAsking = false
    @State private var localError: String?

    init(store: TenderStore) {
        self.store = store
        _workflow = StateObject(wrappedValue: TenderWorkflow(store: store))
    }

    private var selectedTender: TenderRecord? {
        store.tenders.first(where: { $0.id == store.selectedTenderID })
    }

    var body: some View {
        HStack(spacing: 0) {
            tenderSidebar
                .frame(minWidth: 220, idealWidth: 255, maxWidth: 300)
            Divider()
            mainColumn
                .frame(minWidth: 430, maxWidth: .infinity)
            Divider()
            sourceColumn
                .frame(minWidth: 290, idealWidth: 350, maxWidth: 430)
        }
        .frame(minWidth: 1040, minHeight: 650)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    isChoosingDocuments = true
                } label: {
                    Label("Pridėti dokumentą", systemImage: "doc.badge.plus")
                }
                .disabled(selectedTender == nil)
                Button {
                    isShowingSettings = true
                } label: {
                    Label("Nustatymai", systemImage: "gearshape")
                }
                Button {
                    isShowingCompany = true
                } label: {
                    Label("Mano įmonė", systemImage: "building.2")
                }
                Button {
                    isShowingPriceLists = true
                } label: {
                    Label("Kainynai", systemImage: "list.bullet.rectangle")
                }
            }
        }
        .fileImporter(
            isPresented: $isChoosingDocuments,
            allowedContentTypes: [.pdf, .data],
            allowsMultipleSelection: true,
            onCompletion: importFiles
        )
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(store: store)
        }
        .sheet(isPresented: $isShowingCompany) {
            CompanyProfileView(store: store)
        }
        .sheet(isPresented: $isShowingPriceLists) {
            PriceListsView(store: store)
        }
        .sheet(isPresented: $isCreatingField) {
            FieldEditorView(store: store) { field in
                selectedEvidence = field.source
            }
        }
        .alert("Naujas konkursas", isPresented: $isCreatingTender) {
            TextField("Pirkimo pavadinimas", text: $newTenderTitle)
            Button("Sukurti") { createTender() }
            Button("Atšaukti", role: .cancel) {}
        } message: {
            Text("Duomenys saugomi tik šiame Mac.")
        }
        .alert("Nepavyko atlikti veiksmo", isPresented: Binding(
            get: { localError != nil || store.errorMessage != nil },
            set: { if !$0 { localError = nil; store.clearError() } }
        )) {
            Button("Gerai", role: .cancel) {
                localError = nil
                store.clearError()
            }
        } message: {
            Text(localError ?? store.errorMessage ?? "")
        }
        .task {
            workflow.resumePendingDocuments()
        }
    }

    private var tenderSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Konkursai", systemImage: "tray.full")
                    .font(.headline)
                Spacer()
                Button {
                    newTenderTitle = ""
                    isCreatingTender = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .buttonStyle(.plain)
                .help("Sukurti konkursą")
            }
            List(selection: Binding(
                get: { store.selectedTenderID },
                set: { store.selectTender($0) }
            )) {
                ForEach(store.tenders) { tender in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tender.title).lineLimit(2)
                        Text(tender.organization.isEmpty ? tender.status : tender.organization)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(tender.id)
                }
            }
            .listStyle(.sidebar)
            Text("Vietinė saugykla · be paskyros")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
        .padding(12)
    }

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tender = selectedTender {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tender.title).font(.title2.bold())
                        Text(tender.organization.isEmpty ? "Organizatorius nenurodytas" : tender.organization)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Atsarginė kopija") { createBackup() }
                        .help("Eksportuoti vietinę duomenų bazę ir šaltinių dokumentus")
                }
                .padding(16)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        documentsSection
                        Divider()
                        fieldsSection
                        Divider()
                        MaterialsSection(
                            tenderID: tender.id,
                            store: store,
                            onSelectEvidence: { selectedEvidence = $0 }
                        )
                        Divider()
                        requirementsSection
                        Divider()
                        chatSection
                    }
                    .padding(16)
                }
            } else {
                ContentUnavailableView(
                    "Pasirinkite arba sukurkite konkursą",
                    systemImage: "tray",
                    description: Text("Įkelti dokumentai ir jų šaltiniai liks šiame kompiuteryje.")
                )
            }
        }
    }

    private var documentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Dokumentai").font(.headline)
                Spacer()
                Button("Pridėti") { isChoosingDocuments = true }
                    .disabled(selectedTender == nil)
            }
            if store.documents.isEmpty {
                Text("Dokumentų dar nėra. Palaikomi PDF, DOCX, XLSX ir CSV.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            ForEach(store.documents) { document in
                HStack(spacing: 10) {
                    Image(systemName: icon(for: document.status))
                        .foregroundStyle(color(for: document.status))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(document.filename).lineLimit(1)
                        Text(statusText(document.status) + (document.error.map { " · \($0)" } ?? ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if document.status == .ready {
                        Button {
                            workflow.analyzeAgain(documentID: document.id)
                        } label: {
                            Image(systemName: "sparkles")
                        }
                        .help("Analizuoti laukus vietiniu modeliu")
                    }
                    if document.status == .unreadable {
                        Button("Bandyti dar kartą") {
                            do {
                                try store.retryDocument(document.id)
                                workflow.resumePendingDocuments()
                            } catch { store.setError(error) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Konkurso laukai").font(.headline)
                Spacer()
                Button("Pridėti lauką") { isCreatingField = true }
            }
            if store.fields.isEmpty {
                Text("Laukai bus rodomi pasirinkus konkursą.")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.fields) { field in
                TenderFieldRow(
                    field: field,
                    tenderID: store.selectedTenderID ?? "",
                    store: store,
                    onSelectEvidence: { selectedEvidence = $0 }
                )
            }
        }
    }

    private var chatSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Klausimai apie dokumentus", systemImage: "bubble.left.and.text.bubble.right")
                .font(.headline)
            HStack {
                TextField("Klauskite pagal dokumentų tekstą…", text: $chatQuestion)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { askQuestion() }
                Button("Klausti") { askQuestion() }
                    .disabled(isAsking || chatQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Text("Atsakymams naudojamas tik pasirinktas vietinis GGUF modelis. Be jo veikia tiksli dokumentų paieška.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let chatAnswer {
                Text(chatAnswer.answer)
                    .textSelection(.enabled)
                ForEach(chatAnswer.citations.indices, id: \.self) { index in
                    let citation = chatAnswer.citations[index]
                    Button {
                        selectedEvidence = Evidence(
                            documentID: citation.documentID,
                            filename: store.document(id: citation.documentID)?.filename ?? "Dokumentas",
                            version: store.document(id: citation.documentID)?.version,
                            location: citation.location,
                            quote: citation.quote
                        )
                    } label: {
                        Label("\(citation.location): „\(citation.quote)“", systemImage: "quote.opening")
                            .font(.caption)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var requirementsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Privalomi reikalavimai", systemImage: "checklist")
                .font(.headline)
            Text("Pažymėjimas reiškia tik rankinę peržiūrą; įmonės atitiktis ir įrodymų galiojimas dar netikrinami.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if store.requirements.isEmpty {
                Text("Vietinis modelis dar nepasiūlė patikrintų privalomų reikalavimų.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            ForEach(store.requirements) { requirement in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top) {
                        Text(requirement.title)
                            .font(.subheadline)
                        Spacer()
                        Button(requirement.status == .confirmed ? "Peržiūrėta" : "Pažymėti peržiūrėtą") {
                            do {
                                try store.markRequirementReviewed(
                                    requirement,
                                    reviewed: requirement.status != .confirmed
                                )
                            } catch { store.setError(error) }
                        }
                        .font(.caption)
                    }
                    Button("\(requirement.source.filename) · \(requirement.source.location) · „\(requirement.source.quote)“") {
                        selectedEvidence = requirement.source
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                }
                .padding(9)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
        }
    }

    private var sourceColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Šaltinio peržiūra", systemImage: "text.quote")
                .font(.headline)
            if let evidence = selectedEvidence {
                Text(evidence.filename).font(.subheadline.bold())
                Text(evidence.location).font(.caption).foregroundStyle(.secondary)
                Text("„\(evidence.quote)“")
                    .font(.callout)
                    .padding(10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Divider()
                if evidence.kind == "manual" {
                    Text("Ši reikšmė įvesta ir patvirtinta rankiniu būdu.")
                        .foregroundStyle(.secondary)
                } else if let documentID = evidence.documentID {
                    SourcePageView(documentID: documentID, evidence: evidence, store: store)
                }
            } else {
                ContentUnavailableView(
                    "Pasirinkite citatą",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Lauko šaltinio vieta ir tiksli citata bus rodoma čia.")
                )
            }
            Spacer()
        }
        .padding(16)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let tenderID = store.selectedTenderID else { return }
            for url in urls {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                do {
                    try workflow.importDocument(tenderID: tenderID, from: url)
                } catch {
                    localError = error.localizedDescription
                }
            }
        case .failure(let error):
            localError = error.localizedDescription
        }
    }

    private func createTender() {
        do {
            _ = try store.createTender(title: newTenderTitle)
        } catch { localError = error.localizedDescription }
    }

    private func askQuestion() {
        guard let tenderID = store.selectedTenderID else { return }
        let question = chatQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        isAsking = true
        Task {
            defer { isAsking = false }
            do {
                chatAnswer = try await workflow.ask(question, tenderID: tenderID)
            } catch {
                localError = error.localizedDescription
            }
        }
    }

    private func createBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KonkursuAI-atsargine-kopija.zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.backup(to: url) }
        catch { localError = error.localizedDescription }
    }

    private func icon(for status: ReviewStatus) -> String {
        switch status {
        case .processing: "clock"
        case .ready: "doc.text"
        case .unreadable: "exclamationmark.triangle"
        default: "doc"
        }
    }

    private func color(for status: ReviewStatus) -> Color {
        switch status {
        case .processing: .orange
        case .ready: .green
        case .unreadable: .red
        default: .secondary
        }
    }

    private func statusText(_ status: ReviewStatus) -> String {
        switch status {
        case .processing: "Apdorojama vietoje…"
        case .ready: "Tekstas paruoštas"
        case .suggested: "Pasiūlyta"
        case .confirmed: "Patvirtinta"
        case .missing: "Trūksta"
        case .conflict: "Konfliktas"
        case .unreadable: "Nepavyko perskaityti"
        case .rejected: "Atmesta"
        }
    }
}

private struct MaterialsSection: View {
    let tenderID: String
    @ObservedObject var store: TenderStore
    let onSelectEvidence: (Evidence) -> Void
    @State private var isEditingMaterial = false
    @State private var editingMaterial: TenderMaterial?
    @State private var labor = "0"
    @State private var transport = "0"
    @State private var additional = "0"
    @State private var reserve = "0"
    @State private var markup = "0"
    @State private var vat = "21"

    private var calculation: Result<CostEstimate, Error> {
        do {
            let inputs = try store.materials.map { item -> EstimateMaterial in
                guard let quantityText = item.quantity,
                      let quantity = CostCalculator.parseDecimal(quantityText),
                      quantity > 0 else {
                    throw TenderError.invalidInput("Nurodykite teigiamą kiekį pozicijai „\(item.name)“.")
                }
                return EstimateMaterial(id: item.id, name: item.name, quantity: quantity, unitCost: item.unitCost)
            }
            return .success(try CostCalculator.calculate(CostingInput(
                materials: inputs,
                labor: try amount(labor, field: "Darbo sąnaudos"),
                transport: try amount(transport, field: "Transportas"),
                additional: try amount(additional, field: "Papildomos išlaidos"),
                reservePercent: try amount(reserve, field: "Rezervas"),
                markupPercent: try amount(markup, field: "Antkainis"),
                vatPercent: try amount(vat, field: "PVM")
            )))
        } catch {
            return .failure(error)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Medžiagos ir sąmata", systemImage: "shippingbox")
                    .font(.headline)
                Spacer()
                Button("Pridėti poziciją") {
                    editingMaterial = nil
                    isEditingMaterial = true
                }
            }
            if store.materials.isEmpty {
                Text("Įkėlus dokumentus vietinis modelis pasiūlys medžiagų pozicijas su dokumentų citatomis.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            ForEach(store.materials) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text((item.position.map { "\($0). " } ?? "") + item.name)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(item.unitCost.map { "\(money($0)) \(item.currency ?? "EUR") / \(item.unit ?? "vnt.")" } ?? "Trūksta kainos")
                            .foregroundStyle(item.unitCost == nil ? .orange : .secondary)
                            .font(.caption)
                        Button { editingMaterial = item; isEditingMaterial = true } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.plain)
                        Button { do { try store.deleteMaterial(item.id) } catch { store.setError(error) } } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                    Text([item.specification, item.quantity.map { "\($0) \(item.unit ?? "")" }]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let source = item.source {
                        Button("\(source.filename) · \(source.location) · \(item.status.title)") {
                            onSelectEvidence(source)
                        }
                        .buttonStyle(.plain)
                        .font(.caption2)
                    }
                }
                .padding(9)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
            DisclosureGroup("Sąmatos parametrai") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                    costRow("Darbo sąnaudos", text: $labor)
                    costRow("Transportas", text: $transport)
                    costRow("Papildomos išlaidos", text: $additional)
                    costRow("Rezervas (%)", text: $reserve)
                    costRow("Antkainis (%)", text: $markup)
                    costRow("PVM (%)", text: $vat)
                }
                .padding(.top, 8)
                switch calculation {
                case .success(let estimate):
                    VStack(alignment: .leading, spacing: 4) {
                        estimateRow("Medžiagų savikaina", estimate.materialCost)
                        estimateRow("Žinomos tiesioginės išlaidos", estimate.directCost)
                        estimateRow("Rezervas žinomoms išlaidoms", estimate.reserve)
                        estimateRow("Pelnas", estimate.profit)
                        estimateRow("Pasiūlymo kaina be PVM", estimate.netPrice)
                        estimateRow("PVM", estimate.vat)
                        estimateRow("Galutinė kaina", estimate.total, emphasized: true)
                    }
                    .padding(.top, 8)
                    if !estimate.missingPriceItems.isEmpty {
                        Label("Trūksta kainų: \(estimate.missingPriceItems.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                case .failure(let error):
                    Text(error.localizedDescription).font(.caption).foregroundStyle(.orange)
                }
            }
            .font(.subheadline)
        }
        .sheet(isPresented: $isEditingMaterial) {
            MaterialEditorView(
                tenderID: tenderID,
                store: store,
                material: editingMaterial
            )
        }
        .task(id: tenderID) { loadCostSettings() }
        .onChange(of: labor) { _, value in saveCostSetting("cost_labor", value: value) }
        .onChange(of: transport) { _, value in saveCostSetting("cost_transport", value: value) }
        .onChange(of: additional) { _, value in saveCostSetting("cost_additional", value: value) }
        .onChange(of: reserve) { _, value in saveCostSetting("cost_reserve", value: value) }
        .onChange(of: markup) { _, value in saveCostSetting("cost_markup", value: value) }
        .onChange(of: vat) { _, value in saveCostSetting("cost_vat", value: value) }
    }

    private func costRow(_ label: String, text: Binding<String>) -> some View {
        GridRow {
            Text(label)
            TextField("0", text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
        }
    }

    private func estimateRow(_ label: String, _ amount: Decimal?, emphasized: Bool = false) -> some View {
        HStack {
            Text(label).fontWeight(emphasized ? .semibold : .regular)
            Spacer()
            Text(amount.map { "\(money($0)) EUR" } ?? "Neskaičiuojama")
                .fontWeight(emphasized ? .semibold : .regular)
        }
        .font(.caption)
    }

    private func amount(_ text: String, field: String) throws -> Decimal {
        guard let value = CostCalculator.parseDecimal(text), value >= 0 else {
            throw TenderError.invalidInput("„\(field)“ reikšmė turi būti neneigiamas skaičius.")
        }
        return value
    }

    private func loadCostSettings() {
        do {
            labor = try store.setting(key: "cost_labor") ?? "0"
            transport = try store.setting(key: "cost_transport") ?? "0"
            additional = try store.setting(key: "cost_additional") ?? "0"
            reserve = try store.setting(key: "cost_reserve") ?? "0"
            markup = try store.setting(key: "cost_markup") ?? "0"
            vat = try store.setting(key: "cost_vat") ?? "21"
        } catch { store.setError(error) }
    }

    private func saveCostSetting(_ key: String, value: String) {
        do { try store.saveSetting(key: key, value: value) }
        catch { store.setError(error) }
    }

    private func money(_ amount: Decimal) -> String {
        NSDecimalNumber(decimal: amount).stringValue
    }
}

private struct MaterialEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let tenderID: String
    @ObservedObject var store: TenderStore
    let material: TenderMaterial?
    @State private var position = ""
    @State private var name = ""
    @State private var specification = ""
    @State private var quantity = ""
    @State private var unit = ""
    @State private var unitCost = ""
    @State private var currency = "EUR"
    @State private var errorMessage: String?
    @State private var priceMatches: [PriceItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(material == nil ? "Nauja medžiagos pozicija" : "Redaguoti medžiagos poziciją")
                .font(.title2.bold())
            TextField("Pozicijos numeris", text: $position)
            TextField("Pavadinimas", text: $name)
            TextField("Techninis aprašymas", text: $specification)
            HStack {
                TextField("Kiekis", text: $quantity)
                TextField("Matavimo vienetas", text: $unit)
            }
            HStack {
                TextField("Vieneto savikaina (tuščia – nežinoma)", text: $unitCost)
                TextField("Valiuta", text: $currency)
                    .frame(width: 75)
            }
            Button("Ieškoti tikslių kainyno atitikmenų") { findPrices() }
            if !priceMatches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(priceMatches) { item in
                            Button("\(item.supplier) · \(NSDecimalNumber(decimal: item.unitPrice).stringValue) \(item.currency)/\(item.unit)") {
                                unitCost = NSDecimalNumber(decimal: item.unitPrice).stringValue
                                currency = item.currency
                                priceMatches = []
                            }
                            .buttonStyle(.link)
                        }
                    }
                }.frame(maxHeight: 100)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Atšaukti") { dismiss() }
                Button("Išsaugoti") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear {
            guard let material else { return }
            position = material.position ?? ""
            name = material.name
            specification = material.specification
            quantity = material.quantity ?? ""
            unit = material.unit ?? ""
            unitCost = material.unitCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            currency = material.currency ?? "EUR"
        }
        .onChange(of: name) { _, _ in priceMatches = [] }
        .onChange(of: specification) { _, _ in priceMatches = [] }
        .onChange(of: unit) { _, _ in priceMatches = [] }
        .onChange(of: currency) { _, _ in priceMatches = [] }
    }

    private func findPrices() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Paieškai įrašykite pavadinimą ir matavimo vienetą."
            return
        }
        do {
            let date = ISO8601DateFormatter().string(from: Date()).prefix(10)
            let match = try store.exactPriceMatch(
                name: name, specification: specification, unit: unit,
                currency: currency, date: String(date)
            )
            priceMatches = match.candidates
            errorMessage = priceMatches.isEmpty
                ? "Tikslaus atitikmens nerasta. Kaina lieka neįvesta."
                : "Pasirinkite kainą. Patikrinkite technines charakteristikas ir tiekėją."
        } catch { errorMessage = error.localizedDescription }
    }

    private func save() {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty else { errorMessage = "Įrašykite pavadinimą."; return }
        let parsedCost: Decimal?
        if unitCost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parsedCost = nil
        } else if let value = CostCalculator.parseDecimal(unitCost), value >= 0 {
            parsedCost = value
        } else {
            errorMessage = "Savikaina turi būti neneigiamas skaičius arba tuščia."
            return
        }
        let source = material?.source ?? Evidence(
            kind: "manual",
            filename: "Naudotojo įrašas",
            location: "Rankiniu būdu",
            quote: "Poziciją įvedė naudotojas."
        )
        let item = TenderMaterial(
            id: material?.id ?? UUID().uuidString,
            tenderID: tenderID,
            lot: material?.lot,
            position: position.isEmpty ? nil : position,
            name: cleanedName,
            specification: specification,
            quantity: quantity.isEmpty ? nil : quantity,
            unit: unit.isEmpty ? nil : unit,
            unitCost: parsedCost,
            currency: currency.isEmpty ? nil : currency,
            vatRate: material?.vatRate,
            status: .confirmed,
            source: source
        )
        do {
            try store.saveMaterials([item])
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct TenderFieldRow: View {
    let field: TenderField
    let tenderID: String
    @ObservedObject var store: TenderStore
    let onSelectEvidence: (Evidence) -> Void
    @State private var value = ""
    @State private var instruction = ""
    @State private var dataType = ""
    @State private var history: [FieldHistory] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(field.label).font(.subheadline.weight(.medium))
                Spacer()
                Text(field.status.title)
                    .font(.caption)
                    .foregroundStyle(field.status == .conflict ? .orange : .secondary)
                Button {
                    do { try store.setFieldLock(field, locked: !field.isLocked) }
                    catch { store.setError(error) }
                } label: {
                    Image(systemName: field.isLocked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.plain)
                .help(field.isLocked ? "Atrakinti AI lauką" : "Užrakinti reikšmę nuo AI pakeitimų")
            }
            HStack {
                TextField("Nenurodyta", text: $value)
                    .textFieldStyle(.roundedBorder)
                Button("Patvirtinti") {
                    do { try store.confirmManualValue(field, value: value) }
                    catch { store.setError(error) }
                }
                .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let source = field.source {
                Button {
                    onSelectEvidence(source)
                } label: {
                    Label("\(source.filename) · \(source.location)", systemImage: "quote.opening")
                        .font(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            if !field.candidates.isEmpty {
                ForEach(field.candidates) { candidate in
                    HStack(alignment: .top) {
                        Button("Naudoti: \(candidate.value)") {
                            do { try store.acceptCandidate(field, candidate: candidate) }
                            catch { store.setError(error) }
                        }
                        .buttonStyle(.link)
                        Button {
                            onSelectEvidence(candidate.evidence)
                        } label: {
                            Text("\(candidate.evidence.location) · „\(candidate.evidence.quote)“")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            DisclosureGroup("Lauko AI instrukcija") {
                TextField("Duomenų tipas", text: $dataType)
                TextField("Instrukcija", text: $instruction, axis: .vertical)
                    .lineLimit(2...5)
                Toggle("Automatiškai atnaujinti nepatvirtintą reikšmę", isOn: Binding(
                    get: { field.autoUpdate },
                    set: { enabled in
                        do { try store.setFieldAutoUpdate(field, enabled: enabled) }
                        catch { store.setError(error) }
                    }
                ))
                HStack {
                    Spacer()
                    Button("Išsaugoti instrukciją") {
                        do { try store.updateInstruction(field, instruction: instruction, dataType: dataType) }
                        catch { store.setError(error) }
                    }
                }
            }
            .font(.caption)
            DisclosureGroup("Pakeitimų istorija (\(history.count))") {
                if history.isEmpty {
                    Text("Pakeitimų istorijos įrašų nėra.")
                        .foregroundStyle(.secondary)
                }
                ForEach(history) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.value ?? "Nėra reikšmės")
                        Text("\(entry.status.title) · \(entry.changedAt)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let source = entry.source {
                            Button("\(source.filename) · \(source.location)") {
                                onSelectEvidence(source)
                            }
                            .buttonStyle(.plain)
                            .font(.caption2)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            .font(.caption)
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
        .onAppear {
            value = field.value ?? ""
            instruction = field.instruction
            dataType = field.dataType
        }
        .onChange(of: field.value) { _, newValue in value = newValue ?? "" }
        .onChange(of: field.instruction) { _, newValue in instruction = newValue }
        .onChange(of: field.dataType) { _, newValue in dataType = newValue }
        .task(id: "\(field.id):\(field.value ?? ""):\(field.status.rawValue)") {
            do { history = try store.fieldHistory(for: field.key, tenderID: tenderID) }
            catch { store.setError(error) }
        }
    }
}

private struct FieldEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    let onCreated: (TenderField) -> Void
    @State private var label = ""
    @State private var dataType = "Tekstas"
    @State private var instruction = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Naujas AI laukas").font(.title2.bold())
            TextField("Lauko pavadinimas", text: $label)
            TextField("Duomenų tipas", text: $dataType)
            TextField("Individuali AI instrukcija", text: $instruction, axis: .vertical)
                .lineLimit(3...7)
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Atšaukti") { dismiss() }
                Button("Sukurti") { createField() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func createField() {
        do {
            let field = try store.createField(label: label, dataType: dataType, instruction: instruction)
            onCreated(field)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct SourcePageView: View {
    let documentID: String
    let evidence: Evidence
    @ObservedObject var store: TenderStore
    @State private var pages: [SourcePage] = []
    @State private var loadError: String?

    private var page: SourcePage? {
        pages.first(where: { $0.location == evidence.location })
    }

    var body: some View {
        Group {
            if let loadError {
                Text(loadError).foregroundStyle(.red)
            } else if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(page.warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Text(page.text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: documentID) {
            do { pages = try store.pages(for: documentID) }
            catch { loadError = error.localizedDescription }
        }
    }
}

private struct PriceListsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    @State private var supplier = ""
    @State private var csvText = ""
    @State private var headers: [String] = []
    @State private var separator = ";"
    @State private var code = -1
    @State private var name = -1
    @State private var specification = -1
    @State private var unit = -1
    @State private var price = -1
    @State private var items: [PriceItem] = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kainynai").font(.title2.bold())
            Text("CSV kainos importuojamos eurais. Pasirinkite tikslius stulpelius; esami įrašai neištrinami.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Tiekėjas", text: $supplier)
                Picker("CSV skirtukas", selection: $separator) {
                    Text("Kabliataškis").tag(";")
                    Text("Kablelis").tag(",")
                    Text("Tabuliacija").tag("\t")
                }.frame(width: 230)
                Button("Atverti CSV…") { chooseCSV() }
            }
            if !headers.isEmpty {
                Grid(alignment: .leading) {
                    columnPicker("Prekės kodas (nebūtina)", selection: $code)
                    columnPicker("Pavadinimas", selection: $name)
                    columnPicker("Techninis aprašymas (nebūtina)", selection: $specification)
                    columnPicker("Vienetas", selection: $unit)
                    columnPicker("Kaina", selection: $price)
                }
                Button("Importuoti kainyną") { importCSV() }
            }
            if let message { Text(message).font(.caption).textSelection(.enabled) }
            Text("Išsaugoti įrašai: \(items.count)").font(.headline)
            List(items) { item in
                VStack(alignment: .leading) {
                    Text("\(item.name) · \(item.supplier)")
                    Text("\(item.specification) · \(item.unit) · \(NSDecimalNumber(decimal: item.unitPrice).stringValue) \(item.currency)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack { Spacer(); Button("Uždaryti") { dismiss() } }
        }
        .padding(22)
        .frame(width: 720, height: 680)
        .onAppear { reload() }
        .onChange(of: separator) { _, _ in
            csvText = ""
            headers = []
            message = "Pasikeitus skirtukui, CSV failą atverkite iš naujo."
        }
    }

    private func columnPicker(_ label: String, selection: Binding<Int>) -> some View {
        GridRow {
            Text(label)
            Picker(label, selection: selection) {
                Text("Nepasirinkta").tag(-1)
                ForEach(headers.indices, id: \.self) { index in
                    Text("\(index + 1). \(headers[index])").tag(index)
                }
            }.labelsHidden()
        }
    }

    private func chooseCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let rows = try PriceListImport.parseCSV(text, separator: Character(separator))
            guard let first = rows.first, rows.count > 1 else {
                throw TenderError.invalidInput("CSV turi turėti antraštę ir duomenis.")
            }
            csvText = text; headers = first
            code = -1; name = -1; specification = -1; unit = -1; price = -1
            message = "Pasirinkite stulpelius prieš importuodami."
        } catch { message = error.localizedDescription }
    }

    private func importCSV() {
        do {
            let imported = try PriceListImport.csv(
                csvText, separator: Character(separator), supplier: supplier,
                columns: PriceListColumns(code: code < 0 ? nil : code, name: name,
                                          specification: specification < 0 ? nil : specification,
                                          unit: unit, price: price)
            )
            try store.loadPriceList(imported)
            headers = []; csvText = ""
            reload()
            message = "Importuota įrašų: \(imported.count)."
        } catch { message = error.localizedDescription }
    }

    private func reload() {
        do { items = try store.priceItems() }
        catch { message = error.localizedDescription }
    }
}

private struct CompanyProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    @State private var profile = CompanyProfile()
    @State private var errorMessage: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mano įmonė").font(.title2.bold())
            Text("Duomenys saugomi tik šiame kompiuteryje. Įrodymų ir jų galiojimo programa dar netikrina.")
                .font(.caption).foregroundStyle(.secondary)
            Form {
                TextField("Įmonės pavadinimas", text: $profile.name)
                TextField("Įmonės kodas", text: $profile.companyCode)
                TextField("PVM mokėtojo kodas", text: $profile.vatCode)
                TextField("Adresas", text: $profile.address)
                TextField("Banko rekvizitai", text: $profile.bankDetails)
                TextField("Vadovas", text: $profile.director)
                TextField("Kontaktiniai asmenys", text: $profile.contacts, axis: .vertical)
                TextField("Sertifikatai ir atestatai", text: $profile.certificates, axis: .vertical)
                TextField("Draudimai", text: $profile.insurance, axis: .vertical)
                TextField("Įvykdyti projektai", text: $profile.projects, axis: .vertical)
                TextField("Darbuotojų kvalifikacijos", text: $profile.qualifications, axis: .vertical)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Atšaukti") { dismiss() }
                Button("Išsaugoti") {
                    do { try store.saveCompanyProfile(profile); dismiss() }
                    catch { errorMessage = error.localizedDescription }
                }
                .disabled(!loaded)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 650)
        .onAppear {
            do { profile = try store.companyProfile(); loaded = true }
            catch { errorMessage = error.localizedDescription }
        }
    }
}

private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    @State private var cliPath = ""
    @State private var modelPath = ""
    @State private var backupError: String?
    @State private var modelTestMessage: String?
    @State private var isTestingModel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Vietinis apdorojimas").font(.title2.bold())
            Text("OCR naudoja vietinį Tesseract. AI reikalingas llama.cpp vykdomasis failas ir GGUF modelis. Programa pati nieko neatsisiunčia ir į tinklą nesijungia.")
                .foregroundStyle(.secondary)
            Text(TesseractOCR.isAvailable
                ? "Lietuviškas ir angliškas OCR komponentas rastas."
                : "OCR neprieinamas: trūksta Tesseract arba kalbų duomenų. Tekstinius dokumentus naudoti galima.")
                .font(.caption)
            Text(LocalModelClient.bundledExecutablePath == nil
                ? "Į programą įpakuoto llama.cpp nėra; galite pasirinkti vietinį vykdomąjį failą."
                : "Vietinis llama.cpp komponentas rastas; pasirinkite GGUF modelį.")
                .font(.caption)
            let hardware = MacHardwareProfile.current
            Label(
                "\(hardware.architecture) · \(hardware.processorCount) branduoliai · \(ByteCountFormatter.string(fromByteCount: Int64(clamping: hardware.physicalMemory), countStyle: .memory)) atmintis",
                systemImage: "cpu"
            )
            .font(.callout)
            HStack {
                TextField("llama-cli kelias", text: $cliPath)
                Button("Pasirinkti…") { chooseCLI() }
            }
            HStack {
                TextField("GGUF modelio kelias", text: $modelPath)
                Button("Pasirinkti…") { chooseModel() }
            }
            HStack {
                Button {
                    testSelectedModel()
                } label: {
                    if isTestingModel {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Patikrinti modelį")
                    }
                }
                .disabled(isTestingModel || (cliPath.isEmpty && LocalModelClient.bundledExecutablePath == nil) || modelPath.isEmpty)
                if let modelTestMessage {
                    Text(modelTestMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Metal GPU bandomas pirmiausia; jei jis neveikia, vykdomas CPU atsarginis bandymas. 16 GB Mac kompiuteriui rinkitės mažesnį, kiekybiškai suspaustą modelį. Konkretaus modelio kokybė šiame projekte dar neišmatuota.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                Button("Atkurti atsarginę kopiją…") { restoreBackup() }
                Spacer()
                Button("Uždaryti") { dismiss() }
                Button("Išsaugoti") { save() }.keyboardShortcut(.defaultAction)
            }
            if let backupError {
                Text(backupError).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(22)
        .frame(width: 680)
        .onAppear {
            cliPath = (try? store.setting(key: "llama_cli_path")) ?? ""
            modelPath = (try? store.setting(key: "gguf_model_path")) ?? ""
        }
    }

    private func chooseCLI() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { cliPath = url.path }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { modelPath = url.path }
    }

    private func save() {
        do {
            try store.saveSetting(key: "llama_cli_path", value: cliPath)
            try store.saveSetting(key: "gguf_model_path", value: modelPath)
            dismiss()
        } catch { backupError = error.localizedDescription }
    }

    private func testSelectedModel() {
        let client = LocalModelClient(
            executablePath: cliPath.isEmpty ? (LocalModelClient.bundledExecutablePath ?? "") : cliPath,
            modelPath: modelPath
        )
        isTestingModel = true
        modelTestMessage = nil
        Task {
            defer { isTestingModel = false }
            do {
                modelTestMessage = try await Task.detached(priority: .userInitiated) {
                    try client.testModel()
                }.value
            } catch {
                modelTestMessage = error.localizedDescription
            }
        }
    }

    private func restoreBackup() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.restore(from: url); dismiss() }
        catch { backupError = error.localizedDescription }
    }
}

private extension ReviewStatus {
    var title: String {
        switch self {
        case .suggested: "Pasiūlyta"
        case .confirmed: "Patvirtinta"
        case .missing: "Nėra duomenų"
        case .conflict: "Konfliktas"
        case .unreadable: "Neperskaityta"
        case .rejected: "Atmesta"
        case .processing: "Apdorojama"
        case .ready: "Paruošta"
        }
    }
}
