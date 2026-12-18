import AppKit
import Combine
import PDFKit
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

private struct TaskProposal: Identifiable {
    let id = UUID()
    let tenderID: String
    let requirements: [TenderRequirement]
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
    @State private var isShowingDocumentFiller = false
    @State private var isCreatingField = false
    @State private var selectedEvidence: Evidence?
    @State private var quantityChangeToConfirm: MaterialVersionChange?
    @State private var fieldChangeToConfirm: FieldVersionChange?
    @State private var quantityChangeToReject: MaterialVersionChange?
    @State private var quantityDecisionToRestore: MaterialChangeHistory?
    @State private var chatQuestion = ""
    @State private var chatAnswer: ChatAnswer?
    @State private var isAsking = false
    @State private var localError: String?
    @State private var draftPackagePath: String?
    @State private var requestedMarkup: String?
    @State private var taskProposal: TaskProposal?

    init(store: TenderStore) {
        self.store = store
        _workflow = StateObject(wrappedValue: TenderWorkflow(store: store))
    }

    private var selectedTender: TenderRecord? {
        store.tenders.first(where: { $0.id == store.selectedTenderID })
    }

    private var mainLayout: some View {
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
                Button {
                    isShowingDocumentFiller = true
                } label: {
                    Label("Pildyti formą", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(selectedTender == nil)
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
        .sheet(isPresented: $isShowingDocumentFiller) {
            DocumentFillView(store: store)
        }
        .sheet(isPresented: $isCreatingField) {
            FieldEditorView(store: store) { field in
                selectedEvidence = field.source
            }
        }
        .sheet(item: $taskProposal) { proposal in
            taskProposalSheet(proposal)
        }
    }

    var body: some View {
        mainLayout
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
        .alert("Juodraštis sukurtas", isPresented: Binding(
            get: { draftPackagePath != nil },
            set: { if !$0 { draftPackagePath = nil } }
        )) {
            Button("Gerai", role: .cancel) { draftPackagePath = nil }
        } message: {
            Text("Tik vidiniam naudojimui, neperduokite užsakovui. \(draftPackagePath ?? "")")
        }
        .alert("Patvirtinti kiekio pakeitimą?", isPresented: Binding(
            get: { quantityChangeToConfirm != nil },
            set: { if !$0 { quantityChangeToConfirm = nil } }
        ), presenting: quantityChangeToConfirm) { change in
            Button("Patvirtinti kiekį") {
                do { try store.acceptMaterialQuantityChange(change) }
                catch { store.setError(error) }
                quantityChangeToConfirm = nil
            }
            Button("Atšaukti", role: .cancel) { quantityChangeToConfirm = nil }
        } message: { change in
            Text("„\(change.old.name)“: \(change.old.quantity ?? "–") → \(change.new.quantity ?? "–") \(change.old.unit ?? ""). Ankstesni duomenys išsaugomi istorijoje. Pardavimo kainos patvirtinimas bus panaikintas; kainą ir dokumentus reikės peržiūrėti iš naujo.")
        }
        .alert("Atmesti kiekio pasiūlymą?", isPresented: Binding(
            get: { quantityChangeToReject != nil },
            set: { if !$0 { quantityChangeToReject = nil } }
        ), presenting: quantityChangeToReject) { change in
            Button("Atmesti pasiūlymą", role: .destructive) {
                do { try store.rejectMaterialQuantityChange(change) }
                catch { store.setError(error) }
                quantityChangeToReject = nil
            }
            Button("Atšaukti", role: .cancel) { quantityChangeToReject = nil }
        } message: { change in
            Text("Atmetamas pasiūlytas kiekis \(change.new.quantity ?? "–"). Ankstesnė reikšmė nekeičiama, bet jos šaltinis lieka pasenęs ir jį būtina peržiūrėti.")
        }
        .alert("Atšaukti sprendimą?", isPresented: Binding(
            get: { quantityDecisionToRestore != nil },
            set: { if !$0 { quantityDecisionToRestore = nil } }
        ), presenting: quantityDecisionToRestore) { event in
            Button("Atšaukti sprendimą") {
                do { try store.restoreMaterialQuantityChange(tenderID: event.before.tenderID, historyID: event.id) }
                catch { store.setError(error) }
                quantityDecisionToRestore = nil
            }
            Button("Grįžti", role: .cancel) { quantityDecisionToRestore = nil }
        } message: { event in
            Text(event.decision != "rejected"
                 ? "Bus grąžintas ankstesnis kiekis \(event.before.quantity ?? "–") ir naujas pasiūlymas peržiūrai. Pardavimo kainą reikės patvirtinti iš naujo; senas šaltinis liks pasenęs."
                 : "Atmestas pasiūlymas bus grąžintas peržiūrai. Ankstesnės reikšmės nesikeis.")
        }
        .task {
            workflow.resumePendingDocuments()
        }
        .task(id: store.selectedTenderID) {
            do { try workflow.restoreProgress(tenderID: store.selectedTenderID) }
            catch { store.setError(error) }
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
                        preparationSection(tender: tender)
                        documentsSection
                        Divider()
                        changesSection
                        Divider()
                        fieldsSection
                        Divider()
                        MaterialsSection(
                            tenderID: tender.id,
                            store: store,
                            requestedMarkup: $requestedMarkup,
                            onSelectEvidence: { selectedEvidence = $0 }
                        )
                        .id(tender.id)
                        Divider()
                        requirementsSection
                        Divider()
                        tasksSection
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

    private func preparationSection(tender: TenderRecord) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                startPreparation(tenderID: tender.id)
            } label: {
                Label("AI – paruošti visą konkursą peržiūrai", systemImage: "sparkles.rectangle.stack")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderedProminent)
            .disabled(workflow.isPreparing || store.documents.filter({ $0.tenderID == tender.id }).isEmpty)
            Button("Paruošti pasiūlymo paketo juodraštį…") { createDraftPackage(tender: tender) }
                .disabled(workflow.isPreparing)
            if let progress = workflow.preparationProgress, progress.tenderID == tender.id {
                ProgressView(value: progress.fraction)
                HStack {
                    Text(progress.stage.rawValue).font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(progress.fraction * 100))%").font(.caption.monospacedDigit())
                }
                Text(progress.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Text("Nuskaitys dokumentus, ištrauks laukus, medžiagas ir reikalavimus, pasiūlys kainyno kandidatus bei perskaičiuos sąmatą. Kainos nepatvirtinamos ir pasiūlymo paketas automatiškai neeksportuojamas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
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

    private var changesSection: some View {
        let changes = MaterialVersionChange.find(documents: store.documents, materials: store.materials)
        let historical = store.materialChangeEvents.filter { $0.decision != "rejected" && $0.restoredAt == nil }
            .map(\.before)
        let inventoryChanges = MaterialInventoryChange.find(documents: store.documents, materials: store.materials + historical)
        let requirementChanges = RequirementVersionChange.find(documents: store.documents, requirements: store.requirements)
        let fieldChanges = FieldVersionChange.find(fields: store.fields, documents: store.documents,
                                                    history: store.fieldHistories)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Pakeitimų centras").font(.headline)
            Text("Lyginamos tik vienareikšmės, pagal dalį ir pozicijos numerį susietos dviejų paskutinių dokumento versijų medžiagos. Galimi pridėjimai ir pašalinimai turi būti patikrinti dokumente: ištraukimas gali būti nepilnas. Sumos – prognozė be PVM, ne patvirtinta sąmata.")
                .font(.caption).foregroundStyle(.secondary)
            if changes.isEmpty && inventoryChanges.isEmpty && requirementChanges.isEmpty && fieldChanges.isEmpty {
                Text("Palyginamų pozicijų pakeitimų nerasta; tai neįrodo, kad dokumentai nepasikeitė.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(changes) { change in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(change.old.source?.filename ?? "Dokumentas") · v\(change.old.source?.version ?? 0) → v\(change.new.source?.version ?? 0) · pozicija \(change.old.position ?? "–")")
                        .font(.subheadline.weight(.medium))
                    Text("Anksčiau: \(change.old.name), \(change.old.specification), \(change.old.quantity ?? "nežinoma") \(change.old.unit ?? "")")
                    Text("Dabar: \(change.new.name), \(change.new.specification), \(change.new.quantity ?? "nežinoma") \(change.new.unit ?? "")")
                    if let cost = change.impact(unitPrice: change.old.unitCost) {
                        Text("Savikainos prognozė be PVM (\(change.old.currency ?? "valiuta nežinoma")): \(amountText(cost.old)) → \(amountText(cost.new)).")
                    } else { Text("Savikainos poveikis nenustatytas.") }
                    if let sale = change.impact(unitPrice: change.old.unitSellingPrice) {
                        Text("Pardavimo prognozė be PVM (\(change.old.currency ?? "valiuta nežinoma")): \(amountText(sale.old)) → \(amountText(sale.new)), skirtumas \(amountText(sale.difference)). Ankstesnė kaina \(change.old.sellingPriceConfirmed ? "patvirtinta" : "nepatvirtinta").")
                    } else { Text("Pardavimo kainos poveikis nenustatytas.") }
                    Text("Būsena: būtina peržiūra. Poveikis terminams nenustatytas.")
                        .foregroundStyle(.secondary)
                    HStack {
                        if let source = change.old.source {
                            Button("Ankstesnis šaltinis") { selectedEvidence = source }
                        }
                        if let source = change.new.source {
                            Button("Naujas šaltinis") { selectedEvidence = source }
                        }
                        if change.canAcceptQuantity {
                            Button("Priimti kiekį…") { quantityChangeToConfirm = change }
                            Button("Atmesti kiekį…") { quantityChangeToReject = change }
                        }
                    }
                }
                .font(.caption)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            }
            ForEach(inventoryChanges) { change in
                HStack {
                    Text("\(change.document.filename) · v\(change.document.version) · pozicija \(change.material.position ?? "–") · \(change.kind == .added ? "galimai pridėta" : "naujoje versijoje nerasta"): \(change.material.name). Būtina patikrinti šaltinį.")
                    if let source = change.material.source {
                        Button("Šaltinis") { selectedEvidence = source }
                    }
                }.font(.caption)
            }
            if !fieldChanges.isEmpty {
                Text("Laukų ir terminų pasiūlymai").font(.subheadline.weight(.medium))
                ForEach(fieldChanges) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(change.field.label): \(change.previous.value) → \(change.current.value). Būsena: \(statusText(change.field.status)).")
                        HStack {
                            Button("Ankstesnis šaltinis") { selectedEvidence = change.previous.evidence }
                            Button("Naujas šaltinis") { selectedEvidence = change.current.evidence }
                            if change.canAccept {
                                Button("Priimti reikšmę…") { fieldChangeToConfirm = change }
                            }
                        }
                    }.font(.caption)
                }
                Text("Šie pasiūlymai automatiškai neatnaujina priminimų.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !requirementChanges.isEmpty {
                Text("Galimi reikalavimų pakeitimai").font(.subheadline.weight(.medium))
                Text("Palygintas ištrauktų reikalavimų tekstas; dėl nepilno ištraukimo šie skirtumai nėra patvirtinti.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(requirementChanges) { change in
                    HStack {
                        Text("\(change.document.filename) · v\(change.document.version) · \(change.kind == .added ? "galimai naujas" : "naujoje versijoje nerastas") reikalavimas: \(change.requirement.title)")
                        Button("Šaltinis") { selectedEvidence = change.requirement.source }
                    }.font(.caption)
                }
            }
            if !store.materialChangeEvents.isEmpty {
                Text("Sprendimų istorija").font(.subheadline.weight(.medium))
                ForEach(store.materialChangeEvents) { event in
                    HStack {
                        Text("\(event.changedAt) · \(event.before.source?.filename ?? "Dokumentas") · pozicija \(event.before.position ?? "–") · \(event.before.quantity ?? "–") → \(event.proposed.quantity ?? "–") · \(event.decision == "accepted" ? "priimta" : event.decision == "rejected" ? "atmesta" : "atnaujinta automatiškai")\(event.restoredAt == nil ? "" : " · sprendimas atšauktas")")
                        if let source = event.proposed.source {
                            Button("Šaltinis") { selectedEvidence = source }
                        }
                        if event.restoredAt == nil {
                            Button("Atšaukti sprendimą…") { quantityDecisionToRestore = event }
                        }
                    }.font(.caption)
                }
            }
        }
        .alert("Patvirtinti lauko pakeitimą?", isPresented: Binding(
            get: { fieldChangeToConfirm != nil },
            set: { if !$0 { fieldChangeToConfirm = nil } }
        ), presenting: fieldChangeToConfirm) { change in
            Button("Patvirtinti reikšmę") {
                do {
                    guard let tenderID = store.selectedTenderID else {
                        throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
                    }
                    try store.acceptFieldVersionChange(change, tenderID: tenderID)
                } catch { store.setError(error) }
                fieldChangeToConfirm = nil
            }
            Button("Atšaukti", role: .cancel) { fieldChangeToConfirm = nil }
        } message: { change in
            Text("„\(change.field.label)“: \(change.previous.value) → \(change.current.value). Ankstesnė reikšmė išsaugoma istorijoje. Priminimai ir dokumentų kopijos automatiškai neatnaujinami.")
        }
    }

    private func amountText(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).stringValue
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

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Užduotys", systemImage: "checklist.checked").font(.headline)
            if store.tasks.isEmpty {
                Text("Užduočių nėra. Pokalbyje galite paprašyti: „Sukurk užduotis“.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(store.tasks) { task in
                HStack {
                    Button {
                        do { try store.setTaskCompleted(task, completed: !task.completed) }
                        catch { store.setError(error) }
                    } label: {
                        Image(systemName: task.completed ? "checkmark.square" : "square")
                    }.buttonStyle(.plain)
                    Text(task.title).strikethrough(task.completed)
                    Spacer()
                    if let requirement = store.requirements.first(where: { $0.id == task.requirementID }) {
                        Button("Šaltinis") { selectedEvidence = requirement.source }.font(.caption)
                    }
                }
            }
        }
    }

    private func taskProposalSheet(_ proposal: TaskProposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Užduočių peržiūra").font(.title2.bold())
            Text("Bus sukurtos reikalavimų patikros užduotys. Tai nepatvirtina įmonės atitikties; esamos užduotys nedubliuojamos.")
                .font(.caption)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(proposal.requirements) { requirement in
                        VStack(alignment: .leading) {
                            Text("Patikrinti: \(requirement.title)")
                            Text("\(requirement.source.filename) · \(requirement.source.location)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Atšaukti") { taskProposal = nil }
                Button("Sukurti užduotis") { createTasks(proposal) }
            }
        }.padding(20).frame(width: 600, height: 420)
    }

    private func createTasks(_ proposal: TaskProposal) {
        do {
            guard selectedTender?.id == proposal.tenderID else {
                throw TenderError.invalidInput("Pasikeitė pasirinktas konkursas. Pakartokite užduočių peržiūrą.")
            }
            let eventID = try store.startAgentAction(action: LocalTenderAction.createTasks.rawValue, tenderID: proposal.tenderID)
            let count: Int
            do { count = try store.createRequirementTasks(proposal.requirements, tenderID: proposal.tenderID) }
            catch {
                let original = error
                do { try store.finishAgentAction(id: eventID, status: "failed", result: original.localizedDescription) }
                catch { throw TenderError.database("Užduočių kūrimo veiksmas: \(original.localizedDescription). Nepavyko išsaugoti klaidos žurnale: \(error.localizedDescription)") }
                throw original
            }
            taskProposal = nil
            let message = "Sukurta naujų užduočių: \(count). Esamos užduotys nepakeistos."
            do { try store.finishAgentAction(id: eventID, status: "completed", result: message) }
            catch { throw TenderError.database("\(message) Nepavyko išsaugoti veiksmo žurnale: \(error.localizedDescription)") }
            chatAnswer = ChatAnswer(answer: message, citations: [])
        } catch {
            taskProposal = nil
            store.setError(error)
        }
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
                if let action = LocalTenderAgent.action(for: question) {
                    let result = try await LocalTenderAgent(store: store).runInteractive(action, tenderID: tenderID, workflow: workflow, command: question)
                    if result.openFormPreview { isShowingDocumentFiller = true }
                    if result.openDraftPackage, let tender = selectedTender, tender.id == tenderID {
                        createDraftPackage(tender: tender)
                    }
                    if let markup = result.markupPercent {
                        guard selectedTender?.id == tenderID else {
                            throw TenderError.invalidInput("Pasikeitė pasirinktas konkursas. Pakartokite antkainio komandą.")
                        }
                        requestedMarkup = NSDecimalNumber(decimal: markup).stringValue
                    }
                    if let requirements = result.taskRequirements {
                        guard selectedTender?.id == tenderID else {
                            throw TenderError.invalidInput("Pasikeitė pasirinktas konkursas. Pakartokite užduočių komandą.")
                        }
                        taskProposal = TaskProposal(tenderID: tenderID, requirements: requirements)
                    }
                    chatAnswer = ChatAnswer(answer: result.message, citations: [])
                    return
                }
                let normalized = question.lowercased()
                    .folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
                if ["atsauk paskutini", "pritaikyk", "priskirk kain", "patikrink trukstam",
                    "kokiu dokumentu dar truksta", "imone atitinka", "planuojam", "pelna"]
                    .contains(where: normalized.contains) {
                    chatAnswer = ChatAnswer(answer: "Ši komanda dar nevykdoma. Jokie duomenys nepakeisti ir dokumentai neeksportuoti.", citations: [])
                    return
                }
                chatAnswer = try await workflow.ask(question, tenderID: tenderID)
            } catch {
                localError = error.localizedDescription
            }
        }
    }

    private func startPreparation(tenderID: String) {
        Task {
            do { _ = try await workflow.analyzeAndPrepare(tenderID: tenderID) }
            catch { localError = error.localizedDescription }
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

    private func createDraftPackage(tender: TenderRecord) {
        let warning = NSAlert()
        warning.messageText = "Sukurti tik vidinį juodraštį?"
        warning.informativeText = "Pakete bus dokumentų kopijos ir konfidenciali savikaina. Jis nėra galutinis pasiūlymas ir netinka pateikti užsakovui. Užpildytos formos automatiškai nepridedamos."
        warning.alertStyle = .warning
        warning.addButton(withTitle: "Kurti juodraštį")
        warning.addButton(withTitle: "Atšaukti")
        guard warning.runModal() == .alertFirstButtonReturn else { return }
        let panel = NSOpenPanel()
        panel.message = "Pasirinkite vietą naujam vidiniam juodraščio aplankui"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let hasAccess = parent.startAccessingSecurityScopedResource()
        defer { if hasAccess { parent.stopAccessingSecurityScopedResource() } }
        do {
            draftPackagePath = try DraftProposalPackage.createLogged(store: store, tender: tender, in: parent).path
        } catch { localError = error.localizedDescription }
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

private struct PriceBatchPreview: Identifiable {
    let id = UUID()
    let before: [TenderMaterial]
    let after: [TenderMaterial]
    let confirmsPrices: Bool
    var requestedByAgent = false
}

private struct MaterialsSection: View {
    let tenderID: String
    @ObservedObject var store: TenderStore
    @Binding var requestedMarkup: String?
    let onSelectEvidence: (Evidence) -> Void
    @State private var isEditingMaterial = false
    @State private var editingMaterial: TenderMaterial?
    @State private var labor = ""
    @State private var transport = ""
    @State private var additional = ""
    @State private var reserve = ""
    @State private var markup = ""
    @State private var vat = ""
    @State private var batchMarkup = "20"
    @State private var batchPreview: PriceBatchPreview?

    private var calculation: Result<CostEstimate, Error> {
        do {
            try CostCalculator.validateEstimateCurrencies(store.materials)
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
                materialRow(item)
            }
            if !store.materials.isEmpty {
                HStack {
                    TextField("Antkainis %", text: $batchMarkup).frame(width: 100)
                    Button("Peržiūrėti antkainį") { prepareMarkupBatch() }
                    Button("Peržiūrėti kainų patvirtinimą") { prepareApprovalBatch() }
                }
                Text("Antkainis skaičiuojamas tik nuo medžiagos savikainos. Darbai ir kitos išlaidos neįtraukti.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let customerTotal = CostCalculator.confirmedCustomerTotal(store.materials) {
                Text("Patvirtintų pozicijų suma be PVM: \(money(customerTotal.net)) \(customerTotal.currency)")
                    .font(.subheadline)
                if let total = customerTotal.total {
                    Text("Su PVM: \(money(total)) \(customerTotal.currency)")
                        .font(.caption)
                } else {
                    Text("Suma su PVM nežinoma: ne visoms pozicijoms nurodytas PVM.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Tai pozicijų suma, ne galutinio pasiūlymo patvirtinimas.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !store.materials.isEmpty {
                Text("Patvirtintų pardavimo kainų suma nežinoma: patikrinkite visų pozicijų kainas, kiekius ir valiutą.")
                    .font(.caption).foregroundStyle(.orange)
            }
            DisclosureGroup("Vidinė sąmata (ne užsakovo pasiūlymas)") {
                if let profit = CostCalculator.confirmedInternalProfit(store.materials) {
                    Text("Planuojamas pelnas po vieneto rizikos rezervo, be PVM: \(money(profit.amount)) \(profit.currency)")
                        .font(.caption.weight(.medium))
                } else {
                    Text("Planuojamas pelnas pagal pozicijas nežinomas: patikrinkite visas kainas, kiekius, valiutas ir išlaidų dedamąsias.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Ši bendra preliminari sąmata naudoja žemiau įvestas bendras išlaidas; atskirų pozicijų išlaidos į ją neįtraukiamos.")
                    .font(.caption).foregroundStyle(.orange)
                Text("Įveskite visas reikšmes; jei išlaidų nėra, aiškiai įrašykite 0.")
                    .font(.caption).foregroundStyle(.secondary)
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
                        estimateRow("Preliminarus pelnas pagal bendrus dydžius", estimate.profit)
                        estimateRow("Preliminari kaina be PVM", estimate.netPrice)
                        estimateRow("PVM", estimate.vat)
                        estimateRow("Preliminari kaina su PVM", estimate.total, emphasized: true)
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
        .sheet(item: $batchPreview) { preview in
            batchPriceSheet(preview)
        }
        .task(id: tenderID) { loadCostSettings() }
        .onChange(of: labor) { _, value in saveCostSetting("cost_labor", value: value) }
        .onChange(of: transport) { _, value in saveCostSetting("cost_transport", value: value) }
        .onChange(of: additional) { _, value in saveCostSetting("cost_additional", value: value) }
        .onChange(of: reserve) { _, value in saveCostSetting("cost_reserve", value: value) }
        .onChange(of: markup) { _, value in saveCostSetting("cost_markup", value: value) }
        .onChange(of: vat) { _, value in saveCostSetting("cost_vat", value: value) }
        .onChange(of: requestedMarkup) { _, value in
            guard let value else { return }
            batchMarkup = value
            requestedMarkup = nil
            prepareMarkupBatch(requestedByAgent: true)
        }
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
        }.font(.caption)
    }

    private func materialDescription(_ item: TenderMaterial) -> String {
        var parts = [item.specification]
        if let quantity = item.quantity { parts.append("\(quantity) \(item.unit ?? "")") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func materialRow(_ item: TenderMaterial) -> some View {
        let name = (item.position.map { "\($0). " } ?? "") + item.name
        let cost = item.unitCost.map { "Savikaina: \(money($0)) \(item.currency ?? "(valiuta nenurodyta)")" } ?? "Trūksta savikainos"
        let sale = item.unitSellingPrice.map { "Pardavimo kaina: \(money($0)) \(item.currency ?? "(valiuta nenurodyta)")" }
            ?? "Pardavimo kaina nenurodyta"
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name).font(.subheadline.weight(.medium))
                Spacer()
                Text(cost).font(.caption)
                Button { editingMaterial = item; isEditingMaterial = true } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain)
                Button { do { try store.deleteMaterial(item.id) } catch { store.setError(error) } } label: {
                    Image(systemName: "trash")
                }.buttonStyle(.plain)
            }

            Text(materialDescription(item)).font(.caption).foregroundStyle(.secondary)
            Text("\(sale) · \(item.sellingPriceConfirmed ? "patvirtinta" : "nepatvirtinta")")
                .font(.caption).foregroundStyle(item.sellingPriceConfirmed ? Color.secondary : Color.orange)
            if let total = CostCalculator.confirmedCustomerTotal([item]) {
                Text("Patvirtinta suma be PVM: \(money(total.net)) \(total.currency)"
                     + (total.total.map { " · su PVM: \(money($0)) \(total.currency)" } ?? " · PVM nežinomas"))
                    .font(.caption)
            }
            if let source = item.source {
                Button("\(source.filename) · \(source.location) · \(item.status.title)") { onSelectEvidence(source) }
                    .buttonStyle(.plain).font(.caption2)
            }
        }
        .padding(9)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private func prepareMarkupBatch(requestedByAgent: Bool = false) {
        do {
            guard let markup = CostCalculator.parseDecimal(batchMarkup) else {
                throw TenderError.invalidInput("Įrašykite skaitinį antkainį.")
            }
            let proposed = try requestedByAgent
                ? CostCalculator.proposeCompleteSellingPrices(store.materials, markupPercent: markup)
                : CostCalculator.proposeSellingPrices(store.materials, markupPercent: markup)
            guard !proposed.isEmpty else {
                throw TenderError.invalidInput(requestedByAgent
                    ? "Nėra nepatvirtintų pozicijų su visomis žinomomis išlaidų dedamosiomis."
                    : "Nėra nepatvirtintų pozicijų su žinoma savikaina.")
            }
            let ids = Set(proposed.map(\.id))
            batchPreview = PriceBatchPreview(before: store.materials.filter { ids.contains($0.id) },
                                             after: proposed, confirmsPrices: false, requestedByAgent: requestedByAgent)
        } catch { store.setError(error) }
    }

    private func prepareApprovalBatch() {
        let items = store.materials.filter {
            $0.status == .confirmed && !$0.sellingPriceConfirmed && $0.unitSellingPrice != nil
        }
        guard !items.isEmpty else {
            store.setError(TenderError.invalidInput("Nėra pardavimo kainų, kurias galima patvirtinti."))
            return
        }
        batchPreview = PriceBatchPreview(before: items, after: items, confirmsPrices: true)
    }

    private func batchPriceSheet(_ preview: PriceBatchPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(preview.confirmsPrices ? "Pardavimo kainų patvirtinimo peržiūra" : "Antkainio peržiūra")
                .font(.title2.bold())
            Text(preview.confirmsPrices
                 ? "Patvirtinsite tik žemiau pateiktas kainas. Trūkstamos kainos liks nežinomos."
                 : preview.requestedByAgent
                    ? "Antkainis skaičiuojamas nuo visų įvestų išlaidų. Pozicijos su trūkstamomis išlaidomis praleistos; pasiūlymų kainos dar nepatvirtintos."
                    : "Bus pakeistos tik nepatvirtintos kainos. Apskaičiuoti pasiūlymai dar nebus patvirtinti.")
                .font(.caption)
            if !preview.confirmsPrices, let markup = preview.after.first?.markupPercent {
                Text("Antkainis: \(money(markup)) %").font(.caption.bold())
            }
            ScrollView {
                ForEach(preview.after) { item in
                    let oldPrice = preview.before.first(where: { $0.id == item.id })?.unitSellingPrice
                    VStack(alignment: .leading) {
                        Text(item.name)
                        HStack {
                            Text("Medžiaga: \(item.unitCost.map(money) ?? "–")")
                            if preview.requestedByAgent,
                               let labor = item.laborCost, let transport = item.transportCost,
                               let additional = item.additionalCost, let overhead = item.overheadCost,
                               let risk = item.riskReserve {
                                Text("Kitos išlaidos: \(money(labor + transport + additional + overhead + risk))")
                            }
                            Text("Buvo: \(oldPrice.map(money) ?? "–")")
                            Text("Siūloma: \(item.unitSellingPrice.map(money) ?? "–") \(item.currency ?? "")")
                        }
                    }.font(.caption)
                }
            }
            HStack {
                Spacer()
                Button("Atšaukti") { batchPreview = nil }
                Button(preview.confirmsPrices ? "Patvirtinti kainas" : "Pritaikyti pasiūlymus") {
                    applyPriceBatch(preview)
                }
            }
        }.padding(20).frame(width: 550, height: 420)
    }

    private func applyPriceBatch(_ preview: PriceBatchPreview) {
        do {
            let current = try store.materials(for: tenderID)
            guard preview.before.allSatisfy({ old in current.first(where: { $0.id == old.id }) == old }) else {
                throw TenderError.invalidInput("Pozicijos pasikeitė. Atnaujinkite peržiūrą prieš patvirtindami.")
            }
            let eventID: String?
            if preview.requestedByAgent, let markup = preview.after.first?.markupPercent {
                eventID = try store.startAgentAction(action: LocalTenderAction.calculateSellingPrices.rawValue,
                    tenderID: tenderID, input: ["markup_percent": NSDecimalNumber(decimal: markup).stringValue])
            } else {
                eventID = nil
            }
            do {
                try store.saveMaterials(preview.after, tenderID: tenderID, confirmSellingPrices: preview.confirmsPrices)
            } catch {
                let original = error
                if let eventID {
                    do { try store.finishAgentAction(id: eventID, status: "failed", result: original.localizedDescription) }
                    catch {
                        throw TenderError.database("Kainų pakeisti nepavyko: \(original.localizedDescription). Nepavyko išsaugoti klaidos žurnale: \(error.localizedDescription)")
                    }
                }
                throw original
            }
            batchPreview = nil
            if let eventID {
                do {
                    try store.finishAgentAction(id: eventID, status: "completed",
                        result: "Naudotojas patvirtino \(preview.after.count) antkainio pasiūlymų įrašymą. Pardavimo kainos dar nepatvirtintos.")
                } catch {
                    throw TenderError.database("Kainų pasiūlymai įrašyti, bet nepavyko išsaugoti veiksmo žurnale: \(error.localizedDescription)")
                }
            }
        } catch { store.setError(error) }
    }

    private func amount(_ text: String, field: String) throws -> Decimal {
        guard let value = CostCalculator.parseDecimal(text), value >= 0 else {
            throw TenderError.invalidInput("„\(field)“ reikšmė turi būti neneigiamas skaičius.")
        }
        return value
    }

    private func loadCostSettings() {
        do {
            labor = try store.setting(key: "cost_labor") ?? ""
            transport = try store.setting(key: "cost_transport") ?? ""
            additional = try store.setting(key: "cost_additional") ?? ""
            reserve = try store.setting(key: "cost_reserve") ?? ""
            markup = try store.setting(key: "cost_markup") ?? ""
            vat = try store.setting(key: "cost_vat") ?? ""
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
    private struct PriceLookupQuery: Equatable {
        let name: String
        let specification: String
        let unit: String
        let currency: String
    }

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
    @State private var laborCost = ""
    @State private var transportCost = ""
    @State private var additionalCost = ""
    @State private var overheadCost = ""
    @State private var riskReserve = ""
    @State private var unitSellingPrice = ""
    @State private var confirmSellingPrice = false
    @State private var markupPercent = ""
    @State private var vatRate = ""
    @State private var currency = ""
    @State private var errorMessage: String?
    @State private var priceMatches: [PriceCandidate] = []
    @State private var displayedQuery: PriceLookupQuery?
    @State private var searchingWithAI = false
    @State private var aiSearchCompleted = 0
    @State private var aiSearchTotal = 0

    private var currentPriceQuery: PriceLookupQuery {
        PriceLookupQuery(name: name, specification: specification, unit: unit, currency: currency)
    }

    var body: some View {
        ScrollView {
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
            Text("Kitos išlaidos vienam vienetui (įrašykite 0, jei jų nėra):")
                .font(.caption)
            HStack {
                TextField("Darbas", text: $laborCost)
                TextField("Transportas", text: $transportCost)
                TextField("Papildomos", text: $additionalCost)
            }
            HStack {
                TextField("Pridėtinės", text: $overheadCost)
                TextField("Rizikos rezervas", text: $riskReserve)
            }
            TextField("Vieneto pardavimo kaina be PVM (tuščia – nežinoma)", text: $unitSellingPrice)
            TextField("Pozicijos PVM % (tuščia – nežinoma)", text: $vatRate)
            HStack {
                TextField("Visos savikainos antkainis (%)", text: $markupPercent)
                Button("Apskaičiuoti pasiūlymą") { calculateCompletePrice() }
            }
            Toggle("Patvirtinu šią pardavimo kainą užsakovo dokumentams", isOn: $confirmSellingPrice)
            Text("Pakeitus poziciją ar kainą ankstesnis patvirtinimas nebegalios. Savikaina automatiškai į dokumentus neįrašoma.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Ieškoti kainyno atitikmenų") { findPrices() }
                    .disabled(searchingWithAI)
                Button("Ieškoti su vietiniu AI") { findAIPrices() }
                    .disabled(searchingWithAI)
                if searchingWithAI {
                    ProgressView(value: Double(aiSearchCompleted), total: Double(max(aiSearchTotal, 1)))
                        .frame(width: 100)
                    Text("\(aiSearchCompleted)/\(aiSearchTotal)").font(.caption)
                }
            }
            if !priceMatches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(priceMatches) { candidate in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(candidate.status.rawValue): \(candidate.item.supplier) – \(candidate.item.name)")
                                    .font(.caption.bold())
                                Text("Kodas: \(candidate.item.code.isEmpty ? "nenurodytas" : candidate.item.code); \(candidate.item.specification)")
                                    .font(.caption)
                                Text("Kainyno versija: \(candidate.item.version); galioja iki: \(candidate.item.validUntil ?? "nenurodyta")")
                                    .font(.caption)
                                Text(candidate.reason).font(.caption).foregroundStyle(.secondary)
                                Button("Pasirinkti savikainą: \(NSDecimalNumber(decimal: candidate.item.unitPrice).stringValue) \(candidate.item.currency)/\(candidate.item.unit)") {
                                    selectPrice(candidate)
                                }
                                .buttonStyle(.link)
                                .disabled(!candidate.canSelect)
                            }
                        }
                    }
                }.frame(maxHeight: 180)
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
        }
        .frame(width: 600, height: 720)
        .onAppear {
            guard let material else { return }
            position = material.position ?? ""
            name = material.name
            specification = material.specification
            quantity = material.quantity ?? ""
            unit = material.unit ?? ""
            unitCost = material.unitCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            laborCost = material.laborCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            transportCost = material.transportCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            additionalCost = material.additionalCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            overheadCost = material.overheadCost.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            riskReserve = material.riskReserve.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            markupPercent = material.markupPercent.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            unitSellingPrice = material.unitSellingPrice.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            vatRate = material.vatRate.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            currency = material.currency ?? ""
            do {
                if let snapshot = store.priceCandidates(for: material) {
                    priceMatches = try snapshot.items.compactMap {
                        try PriceComparison.candidate(for: $0, name: material.name,
                            specification: material.specification, unit: material.unit ?? "",
                            suggestedByModel: snapshot.modelIDs.contains($0.id))
                    }
                }
                displayedQuery = currentPriceQuery
            } catch { store.setError(error) }
        }
        .onChange(of: name) { _, _ in
            confirmSellingPrice = false
            clearPriceMatches()
        }
        .onChange(of: specification) { _, _ in
            confirmSellingPrice = false
            clearPriceMatches()
        }
        .onChange(of: unit) { _, _ in
            confirmSellingPrice = false
            clearPriceMatches()
        }
        .onChange(of: currency) { _, _ in
            confirmSellingPrice = false
            clearPriceMatches()
        }
        .onChange(of: position) { _, _ in confirmSellingPrice = false }
        .onChange(of: quantity) { _, _ in confirmSellingPrice = false }
        .onChange(of: unitCost) { _, _ in confirmSellingPrice = false }
        .onChange(of: laborCost) { _, _ in confirmSellingPrice = false }
        .onChange(of: transportCost) { _, _ in confirmSellingPrice = false }
        .onChange(of: additionalCost) { _, _ in confirmSellingPrice = false }
        .onChange(of: overheadCost) { _, _ in confirmSellingPrice = false }
        .onChange(of: riskReserve) { _, _ in confirmSellingPrice = false }
        .onChange(of: markupPercent) { _, _ in confirmSellingPrice = false }
        .onChange(of: unitSellingPrice) { _, _ in confirmSellingPrice = false }
        .onChange(of: vatRate) { _, _ in confirmSellingPrice = false }
    }

    private func findPrices() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Paieškai įrašykite pavadinimą ir matavimo vienetą."
            return
        }
        do {
            let items = try eligiblePriceItems(currency: currency)
            priceMatches = try items.compactMap {
                try PriceComparison.candidate(for: $0, name: name, specification: specification, unit: unit)
            }
            displayedQuery = currentPriceQuery
            if let material { store.clearPriceCandidates(materialID: material.id) }
            errorMessage = priceMatches.isEmpty
                ? "Panašių atitikmenų nerasta. Kaina lieka neįvesta."
                : "Paieška yra žodžių ir matmenų palyginimas, ne AI patvirtinimas. Prieš pasirinkdami patikrinkite visus parametrus."
        } catch { errorMessage = error.localizedDescription }
    }

    private func eligiblePriceItems(currency: String) throws -> [PriceItem] {
        let date = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        return try store.priceItems().filter {
            $0.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                == currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                && ($0.validUntil.map { $0 >= date } ?? true)
        }
    }

    private func findAIPrices() {
        let query = currentPriceQuery
        guard !query.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !query.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !query.currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "AI paieškai įrašykite pavadinimą, matavimo vienetą ir valiutą."
            return
        }
        do {
            guard let client = try LocalModelClient.configured(store: store) else {
                throw TenderError.modelUnavailable("AI paieškai nustatymuose pasirinkite vietinį modelį ir llama.cpp.")
            }
            let items = try eligiblePriceItems(currency: query.currency)
            guard !items.isEmpty else { throw TenderError.invalidInput("Nėra galiojančių pasirinktos valiutos kainyno įrašų.") }
            priceMatches = []
            displayedQuery = nil
            if let material { store.clearPriceCandidates(materialID: material.id) }
            searchingWithAI = true
            aiSearchCompleted = 0
            aiSearchTotal = items.count
            errorMessage = "Vietinis modelis analizuoja \(items.count) kainyno įrašus. Kainos nekeičiamos."
            Task {
                defer { searchingWithAI = false }
                do {
                    let suggested = try await Task.detached(priority: .userInitiated) {
                        try client.suggestPriceCandidates(name: query.name, specification: query.specification,
                                                          unit: query.unit, items: items) { completed, total in
                            Task { @MainActor in
                                aiSearchCompleted = completed
                                aiSearchTotal = total
                            }
                        }
                    }.value
                    guard query == currentPriceQuery, try eligiblePriceItems(currency: query.currency) == items else {
                        throw TenderError.invalidInput("Paieškos duomenys arba kainynas pasikeitė. Pakartokite AI paiešką.")
                    }
                    priceMatches = try suggested.compactMap {
                        try PriceComparison.candidate(for: $0, name: query.name, specification: query.specification,
                                                      unit: query.unit, suggestedByModel: true)
                    }
                    displayedQuery = query
                    errorMessage = priceMatches.isEmpty
                        ? "AI kandidatų nerado; tai neįrodo, kad tinkamų prekių nėra."
                        : "AI kandidatų nepatvirtino. Patikrinkite visus techninius parametrus ir tiekėjo kainą."
                } catch { errorMessage = error.localizedDescription }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func clearPriceMatches() {
        guard displayedQuery != currentPriceQuery else { return }
        priceMatches = []
        displayedQuery = nil
        if let material { store.clearPriceCandidates(materialID: material.id) }
    }

    private func selectPrice(_ candidate: PriceCandidate) {
        do {
            let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
            guard candidate.canSelect, displayedQuery == currentPriceQuery,
                  candidate.item.validUntil.map({ $0 >= today }) ?? true,
                  try store.priceItems().contains(candidate.item) else {
                priceMatches = []
                displayedQuery = nil
                if let material { store.clearPriceCandidates(materialID: material.id) }
                errorMessage = "Kainyno įrašas pasikeitė, nebegalioja arba nebeatitinka paieškos. Ieškokite iš naujo."
                return
            }
            unitCost = NSDecimalNumber(decimal: candidate.item.unitPrice).stringValue
            currency = candidate.item.currency
            priceMatches = []
            if let material { store.clearPriceCandidates(materialID: material.id) }
        } catch { errorMessage = error.localizedDescription }
    }

    private func nonnegative(_ text: String, label: String) throws -> Decimal? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let value = CostCalculator.parseDecimal(text), value >= 0 else {
            throw TenderError.invalidInput("\(label) turi būti neneigiamas skaičius arba tuščia reikšmė.")
        }
        return value
    }

    private func calculateCompletePrice() {
        do {
            let proposed = try CostCalculator.completeUnitSellingPrice(
                unitCost: nonnegative(unitCost, label: "Medžiagos savikaina"),
                labor: nonnegative(laborCost, label: "Darbo išlaidos"),
                transport: nonnegative(transportCost, label: "Transporto išlaidos"),
                additional: nonnegative(additionalCost, label: "Papildomos išlaidos"),
                overhead: nonnegative(overheadCost, label: "Pridėtinės išlaidos"),
                risk: nonnegative(riskReserve, label: "Rizikos rezervas"),
                markup: nonnegative(markupPercent, label: "Antkainis")
            )
            unitSellingPrice = NSDecimalNumber(decimal: proposed).stringValue
            confirmSellingPrice = false
            errorMessage = "Pardavimo kainos pasiūlymas apskaičiuotas; prieš naudojimą patvirtinkite."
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
        let parsedSellingPrice: Decimal?
        if unitSellingPrice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parsedSellingPrice = nil
        } else if let value = CostCalculator.parseDecimal(unitSellingPrice), value >= 0 {
            parsedSellingPrice = value
        } else {
            errorMessage = "Pardavimo kaina turi būti neneigiamas skaičius arba tuščia."
            return
        }
        guard !confirmSellingPrice || parsedSellingPrice != nil else {
            errorMessage = "Patvirtinimui įrašykite pardavimo kainą."
            return
        }
        let parsedVAT: Decimal?
        if vatRate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parsedVAT = nil
        } else if let value = CostCalculator.parseDecimal(vatRate), (0...100).contains(value) {
            parsedVAT = value
        } else {
            errorMessage = "PVM turi būti nuo 0 iki 100 procentų arba tuščias."
            return
        }
        let source = material?.source ?? Evidence(
            kind: "manual",
            filename: "Naudotojo įrašas",
            location: "Rankiniu būdu",
            quote: "Poziciją įvedė naudotojas."
        )
        var item = TenderMaterial(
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
            vatRate: parsedVAT,
            status: .confirmed,
            source: source,
            unitSellingPrice: parsedSellingPrice,
            sellingPriceConfirmed: material?.sellingPriceConfirmed ?? false
        )
        do {
            item.laborCost = try nonnegative(laborCost, label: "Darbo išlaidos")
            item.transportCost = try nonnegative(transportCost, label: "Transporto išlaidos")
            item.additionalCost = try nonnegative(additionalCost, label: "Papildomos išlaidos")
            item.overheadCost = try nonnegative(overheadCost, label: "Pridėtinės išlaidos")
            item.riskReserve = try nonnegative(riskReserve, label: "Rizikos rezervas")
            item.markupPercent = try nonnegative(markupPercent, label: "Antkainis")
            try store.saveMaterials([item], confirmSellingPrices: confirmSellingPrice)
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

private struct FillMappingRow: Identifiable, Equatable {
    let id = UUID()
    var target: String
    var key: String
    var value: String
    var worksheet: String
    var valueType: ExcelValueType = .text
}

private struct PDFPositionRow: Identifiable, Equatable {
    let id = UUID()
    var suggestionID: String?
    var label = ""
    var page = "1"
    var x = "50"
    var y = "100"
    var width = "250"
    var height = "25"
    var value = ""
}

private final class PositionablePDFView: PDFView {
    var onPosition: ((Int, CGPoint) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let onPosition, let document else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        onPosition(index + 1, convert(point, to: page))
    }
}

private struct PDFDocumentPreview: NSViewRepresentable {
    var document: PDFDocument
    var onPosition: ((Int, CGPoint) -> Void)?

    func makeNSView(context: Context) -> PositionablePDFView {
        let view = PositionablePDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        return view
    }

    func updateNSView(_ view: PositionablePDFView, context: Context) {
        view.onPosition = onPosition
        if view.document !== document {
            let currentIndex = view.currentPage.flatMap { view.document?.index(for: $0) }
            view.document = document
            if let currentIndex, currentIndex != NSNotFound, let page = document.page(at: currentIndex) {
                view.go(to: page)
            }
        }
    }
}

private struct DocumentFillView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    @State private var sourceURL: URL?
    @State private var sourceFingerprint: String?
    @State private var hasSecurityAccess = false
    @State private var mappings: [FillMappingRow] = []
    @State private var excelRows: [ExcelTableRow] = []
    @State private var excelWorksheets: [ExcelWorksheet] = []
    @State private var wordTableFields: [WordTableField] = []
    @State private var wordContentFields: [WordContentField] = []
    @State private var wordUnderlineFields: [WordUnderlineField] = []
    @State private var pdfPositions: [PDFPositionRow] = []
    @State private var pdfSuggestions: [PDFOCRSuggestion] = []
    @State private var isScanningPDF = false
    @State private var selectedPDFPosition: UUID?
    @State private var refreshPDFAfterMove = false
    @State private var pdfPreview: PDFDocument?
    @State private var sourceSummary = ""
    @State private var message: String?
    @State private var isExporting = false

    private var fileType: String { sourceURL?.pathExtension.lowercased() ?? "" }
    private var availableKeys: [String] { Array(values.keys).sorted() }
    private var suggestedPrices: [FillMappingRow] {
        CustomerPriceMappings.suggestions(rows: excelRows, materials: store.materials).map { mapping in
            FillMappingRow(target: mapping.cell, key: "", value: mapping.value,
                           worksheet: mapping.worksheet, valueType: mapping.valueType)
        }
    }

    private var values: [String: String] { currentValues(profile: try? store.companyProfile()) }

    private func currentValues(profile: CompanyProfile?) -> [String: String] {
        var result: [String: String] = [:]
        if let profile {
            result.merge([
                "company_name": profile.name,
                "company_code": profile.companyCode,
                "vat_code": profile.vatCode,
                "company_address": profile.address,
                "company_bank": profile.bankDetails,
                "company_director": profile.director,
                "company_contacts": profile.contacts,
                "company_certificates": profile.certificates,
                "company_insurance": profile.insurance,
                "company_projects": profile.projects,
                "company_qualifications": profile.qualifications
            ]) { _, new in new }
        }
        if let tender = store.tenders.first(where: { $0.id == store.selectedTenderID }) {
            result["tender_title"] = tender.title
            result["tender_organization"] = tender.organization
            result["tender_deadline"] = tender.dueDate ?? ""
        }
        for field in store.fields where field.status == .confirmed
            && CustomerDocumentPolicy.canAutofillField(key: field.key, label: field.label) {
            if let value = field.value { result[field.key] = value }
        }
        return result.filter { !$0.value.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dokumento kopijos paruošimas").font(.title2.bold())
            Text("Originalas nekeičiamas. Word pildomas žymekliais, atpažintais laukais ar teksto valdikliais, Excel – esamais langeliais, PDF – formos laukais arba ranka nurodytose vietose.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Kopija yra juodraštis. Galutinio pasiūlymo tikrinimas ir eksportas dar neįgyvendinti; prieš dalydamiesi patikrinkite visą dokumento turinį.")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("Pasirinkti DOCX, XLSX arba PDF…") { chooseSource() }
                    .disabled(isExporting || isScanningPDF)
                if let sourceURL { Text(sourceURL.lastPathComponent).lineLimit(1) }
            }
            if sourceFingerprint != nil {
                HStack {
                    Button("Išsaugoti patvirtintus susiejimus") { saveTemplateMappings() }
                    Button("Atkurti šablono susiejimus") { restoreTemplateMappings() }
                }
                .disabled(isExporting || isScanningPDF)
                Text("Išsaugomi tik laukų susiejimai, ne reikšmės ar ranka įrašytos kainos. Atkūrus būtina peržiūra.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !sourceSummary.isEmpty {
                Text(sourceSummary).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if fileType == "xlsx" {
                if !excelRows.isEmpty {
                    HStack {
                        Text("Atpažintos pozicijos: \(excelRows.count). Siūlomos tik atskirai patvirtintos pardavimo kainos, kurių pozicija, pavadinimas, parametrai, vienetas ir kiekis tiksliai sutampa.")
                            .font(.caption)
                        Spacer()
                        Button("Pridėti visus patikimus susiejimus (\(suggestedPrices.count))") {
                            let existing = Set(mappings.map { "\($0.worksheet):\($0.target)" })
                            mappings.append(contentsOf: suggestedPrices.filter { !existing.contains("\($0.worksheet):\($0.target)") })
                        }
                        .disabled(suggestedPrices.isEmpty)
                    }
                    ScrollView([.vertical, .horizontal]) {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                            GridRow {
                                ForEach(["Lapas", "Pozicija", "Medžiaga", "Aprašymas", "Vnt.", "Kiekis", "Kaina", "Suma"], id: \.self) {
                                    Text($0).bold()
                                }
                            }
                            ForEach(excelRows) { row in
                                GridRow {
                                    Text(row.sheetName); Text(row.position); Text(row.name)
                                    Text(row.specification); Text(row.unit); Text(row.quantity)
                                    Text(row.priceIsFormula ? "Formulė" : row.price.isEmpty ? "Tuščia" : row.price)
                                    Text(row.total)
                                }
                            }
                        }.font(.caption)
                    }.frame(maxHeight: 140)
                }
                HStack {
                    Text("Pasirinkite esamą langelį, darbalapį ir duomenų tipą. Procentus įrašykite dalimi, pvz., 21 % = 0,21.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Pridėti susiejimą") {
                        let firstKey = availableKeys.first ?? ""
                        mappings.append(FillMappingRow(
                            target: "",
                            key: firstKey,
                            value: values[firstKey] ?? "",
                            worksheet: excelWorksheets.first?.path ?? ""
                        ))
                    }
                }
            }
            if !mappings.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach($mappings) { $mapping in
                            HStack(alignment: .top, spacing: 8) {
                                if fileType == "xlsx" {
                                    TextField("Langelis, pvz. B4", text: $mapping.target)
                                        .frame(width: 135)
                                    Picker("Lapas", selection: $mapping.worksheet) {
                                        ForEach(excelWorksheets) { sheet in
                                            Text(sheet.name).tag(sheet.path)
                                        }
                                    }
                                    .frame(width: 145)
                                    Picker("Tipas", selection: $mapping.valueType) {
                                        ForEach(ExcelValueType.allCases, id: \.self) { type in
                                            Text(type.label).tag(type)
                                        }
                                    }
                                    .frame(width: 145)
                                } else {
                                    Text(wordTableFields.first(where: { $0.id == mapping.target })?.label
                                         ?? wordContentFields.first(where: { $0.id == mapping.target })?.label
                                         ?? wordUnderlineFields.first(where: { $0.id == mapping.target })?.label ?? mapping.target)
                                        .font(.system(.body, design: .monospaced))
                                        .frame(width: 180, alignment: .leading)
                                        .lineLimit(1)
                                }
                                if fileType != "docx" || mapping.target.hasPrefix("table:") || mapping.target.hasPrefix("content:") || mapping.target.hasPrefix("underline:") {
                                    Picker("Laukas", selection: $mapping.key) {
                                        if mapping.key.isEmpty { Text("Rankiniu būdu / patvirtinta kaina").tag("") }
                                        if !mapping.key.isEmpty && !availableKeys.contains(mapping.key) {
                                            Text(mapping.key).tag(mapping.key)
                                        }
                                        ForEach(availableKeys, id: \.self) { key in Text(key).tag(key) }
                                    }
                                    .frame(width: 190)
                                    .onChange(of: mapping.key) { _, key in
                                        mapping.value = values[key] ?? ""
                                    }
                                }
                                TextField("Peržiūros reikšmė", text: $mapping.value)
                                    .frame(minWidth: 150)
                                if fileType == "xlsx" || (fileType == "docx" && (mapping.target.hasPrefix("table:") || mapping.target.hasPrefix("content:") || mapping.target.hasPrefix("underline:"))) {
                                    Button(role: .destructive) {
                                        mappings.removeAll(where: { $0.id == mapping.id })
                                    } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 300)
                Divider()
                Text("Peržiūra prieš eksportą").font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(mappings) { mapping in
                            Text("\(wordTableFields.first(where: { $0.id == mapping.target })?.label ?? wordContentFields.first(where: { $0.id == mapping.target })?.label ?? wordUnderlineFields.first(where: { $0.id == mapping.target })?.label ?? mapping.target)  ←  \(mapping.value.isEmpty ? "reikšmė nenurodyta" : mapping.value)")
                                .font(.caption.monospaced())
                                .foregroundStyle(mapping.value.isEmpty ? .orange : .primary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 90)
            }
            if fileType == "pdf" {
                HStack {
                    Button("Ieškoti pildymo vietų (OCR)") { findPDFSuggestions() }
                        .disabled(isScanningPDF || isExporting || !TesseractOCR.isAvailable)
                    if isScanningPDF { ProgressView().controlSize(.small) }
                    Text(TesseractOCR.isAvailable
                         ? "Pasiūlymai galimi tik prie atpažintų pavadinimų ir tuščių linijų; kiekvieną patikrinkite."
                         : "OCR komponentas neprieinamas; vietas galite nurodyti ranka.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !pdfSuggestions.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(pdfSuggestions) { suggestion in
                                HStack {
                                    Text("\(suggestion.page) psl. – \(suggestion.label)")
                                    Spacer()
                                    Button("Pridėti") {
                                        pdfPositions.append(PDFPositionRow(
                                            suggestionID: suggestion.id, label: suggestion.label,
                                            page: String(suggestion.page),
                                            x: String(format: "%.1f", suggestion.bounds.minX),
                                            y: String(format: "%.1f", suggestion.bounds.minY),
                                            width: String(format: "%.1f", suggestion.bounds.width),
                                            height: String(format: "%.1f", suggestion.bounds.height),
                                            value: values[suggestion.suggestedKey] ?? ""
                                        ))
                                    }
                                    .disabled(pdfPositions.contains(where: { $0.suggestionID == suggestion.id }))
                                }
                            }
                        }
                    }.frame(maxHeight: 100)
                }
                HStack {
                    Text("PDF teksto koordinatės taškais nuo apatinio kairiojo puslapio kampo.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Pridėti teksto vietą") { pdfPositions.append(PDFPositionRow()) }
                }
                ForEach($pdfPositions) { $position in
                    HStack {
                        if !position.label.isEmpty { Text(position.label).lineLimit(1).frame(width: 140, alignment: .leading) }
                        TextField("Pusl.", text: $position.page).frame(width: 50)
                        TextField("X", text: $position.x).frame(width: 50)
                        TextField("Y", text: $position.y).frame(width: 50)
                        TextField("Plotis", text: $position.width).frame(width: 60)
                        TextField("Aukštis", text: $position.height).frame(width: 60)
                        TextField("Įrašomas tekstas", text: $position.value)
                        Button(role: .destructive) {
                            pdfPositions.removeAll { $0.id == position.id }
                        } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Button("Atnaujinti PDF peržiūrą") { updatePDFPreview() }
                        .disabled(sourceURL == nil || (mappings.isEmpty && pdfPositions.isEmpty))
                    Text("Prieš eksportą patikrinkite visus puslapius.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let pdfPreview {
                    Picker("Vietos koregavimas pele", selection: $selectedPDFPosition) {
                        Text("Išjungta").tag(Optional<UUID>.none)
                        ForEach(Array(pdfPositions.enumerated()), id: \.element.id) { index, position in
                            Text(position.label.isEmpty ? "Tekstas \(index + 1)" : position.label)
                                .tag(Optional(position.id))
                        }
                    }
                    if selectedPDFPosition != nil {
                        Text("Spustelėkite peržiūroje naują apatinį kairįjį teksto vietos kampą.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    PDFDocumentPreview(document: pdfPreview,
                                       onPosition: selectedPDFPosition == nil ? nil : movePDFPosition)
                        .frame(minHeight: 180, maxHeight: 240)
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Uždaryti") { dismiss() }
                    .disabled(isExporting || isScanningPDF)
                Button {
                    exportCopy()
                } label: {
                    if isExporting { ProgressView().controlSize(.small) }
                    else { Text("Sukurti juodraščio kopiją…") }
                }
                .disabled(sourceURL == nil || (mappings.isEmpty && pdfPositions.isEmpty) || isExporting || isScanningPDF
                          || mappings.contains(where: { $0.target.isEmpty || $0.value.isEmpty })
                          || (fileType == "pdf" && pdfPreview == nil))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 1000, height: 720)
        .interactiveDismissDisabled(isExporting || isScanningPDF)
        .onDisappear {
            if hasSecurityAccess, let sourceURL { sourceURL.stopAccessingSecurityScopedResource() }
        }
        .onChange(of: mappings) { _, _ in pdfPreview = nil }
        .onChange(of: pdfPositions) { _, positions in
            if let selectedPDFPosition, !positions.contains(where: { $0.id == selectedPDFPosition }) {
                self.selectedPDFPosition = nil
            }
            if refreshPDFAfterMove {
                refreshPDFAfterMove = false
                updatePDFPreview()
            } else {
                pdfPreview = nil
            }
        }
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            .pdf,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "xlsx") ?? .data
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if hasSecurityAccess { sourceURL?.stopAccessingSecurityScopedResource() }
        hasSecurityAccess = url.startAccessingSecurityScopedResource()
        sourceURL = url
        sourceFingerprint = nil
        mappings = []
        excelRows = []
        excelWorksheets = []
        wordTableFields = []
        wordContentFields = []
        wordUnderlineFields = []
        pdfPositions = []
        pdfSuggestions = []
        selectedPDFPosition = nil
        refreshPDFAfterMove = false
        pdfPreview = nil
        sourceSummary = ""
        message = nil
        do {
            switch url.pathExtension.lowercased() {
            case "docx":
                let placeholders = try DocumentFiller.wordPlaceholders(at: url)
                mappings = placeholders.map { key in
                    FillMappingRow(target: "{{\(key)}}", key: key, value: values[key] ?? "", worksheet: "")
                }
                wordTableFields = try DocumentFiller.wordTableFields(at: url)
                mappings.append(contentsOf: wordTableFields.map { field in
                    FillMappingRow(target: field.id, key: field.suggestedKey, value: values[field.suggestedKey] ?? "", worksheet: "")
                })
                wordContentFields = try DocumentFiller.wordContentFields(at: url)
                mappings.append(contentsOf: wordContentFields.map { field in
                    FillMappingRow(target: field.id, key: field.suggestedKey, value: values[field.suggestedKey] ?? "", worksheet: "")
                })
                wordUnderlineFields = try DocumentFiller.wordUnderlineFields(at: url)
                mappings.append(contentsOf: wordUnderlineFields.map { field in
                    FillMappingRow(target: field.id, key: field.suggestedKey, value: values[field.suggestedKey] ?? "", worksheet: "")
                })
                sourceSummary = "Rasta Word žymeklių: \(placeholders.count), lentelės laukų: \(wordTableFields.count), teksto valdiklių: \(wordContentFields.count), pabrauktų vietų: \(wordUnderlineFields.count). Prieš eksportą patikrinkite susiejimus ir reikšmes."
            case "pdf":
                let fields = try DocumentFiller.pdfFields(at: url)
                mappings = fields.map { field in
                    let key = matchingValueKey(for: field)
                    return FillMappingRow(target: field, key: key, value: values[key] ?? "", worksheet: "")
                }
                sourceSummary = fields.isEmpty
                    ? "PDF neturi pildomų AcroForm laukų; tekstą galite pridėti ranka nurodytose vietose."
                    : "Rasta PDF teksto laukų: \(fields.count). Patikrinkite ir, jei reikia, pakeiskite kiekvieno lauko susiejimą."
            case "xlsx":
                excelWorksheets = try DocumentFiller.excelWorksheets(at: url)
                excelRows = try DocumentFiller.excelTableRows(at: url)
                sourceSummary = "Rasta darbalapių: \(excelWorksheets.count), lentelių pozicijų: \(excelRows.count). Atsargiai patikrinkite pasiūlytus susiejimus; užpildyti ir formulių langeliai automatiškai nesiūlomi."
            default:
                throw TenderError.invalidInput("Palaikomi tik DOCX, XLSX ir PDF šablonai.")
            }
            sourceFingerprint = try TemplateMappings.fingerprint(url)
        } catch { message = error.localizedDescription }
    }

    private func checkedTemplateFingerprint() throws -> String {
        guard let url = sourceURL, let expected = sourceFingerprint,
              try TemplateMappings.fingerprint(url) == expected else {
            throw TenderError.invalidInput("Šablonas pasikeitė arba nepasirinktas. Pasirinkite jį iš naujo.")
        }
        return expected
    }

    private func saveTemplateMappings() {
        do {
            let fingerprint = try checkedTemplateFingerprint()
            let current = currentValues(profile: try store.companyProfile())
            let mappingsToSave = mappings.filter { !$0.key.isEmpty }.map {
                ApprovedTemplateMapping(target: $0.target, key: $0.key, worksheet: $0.worksheet, valueType: $0.valueType)
            }
            try TemplateMappings.save(mappingsToSave, fileType: fileType, fingerprint: fingerprint,
                                      allowedKeys: Set(current.keys), store: store)
            let skipped = mappings.count - mappingsToSave.count
            message = "Išsaugota \(mappingsToSave.count) šablono susiejimų; \(skipped) rankinių susiejimų praleista. Reikšmės ir ranka įrašytos kainos neišsaugotos."
        } catch { message = error.localizedDescription }
    }

    private func restoreTemplateMappings() {
        do {
            let fingerprint = try checkedTemplateFingerprint()
            let current = currentValues(profile: try store.companyProfile())
            guard let saved = try TemplateMappings.load(fileType: fileType, fingerprint: fingerprint,
                                                         allowedKeys: Set(current.keys), store: store) else {
                throw TenderError.invalidInput("Šiam nepakitusiam šablonui išsaugotų susiejimų nėra.")
            }
            let targets = Set(mappings.map(\.target))
            let worksheetPaths = Set(excelWorksheets.map(\.path))
            guard saved.allSatisfy({ mapping in
                fileType == "xlsx"
                    ? worksheetPaths.contains(mapping.worksheet)
                        && mapping.target.range(of: #"^[A-Z]+[1-9][0-9]*$"#, options: .regularExpression) != nil
                    : targets.contains(mapping.target)
            }) else {
                throw TenderError.invalidInput("Išsaugoti susiejimai neatitinka dabartinės šablono struktūros.")
            }
            mappings = saved.map {
                FillMappingRow(target: $0.target, key: $0.key, value: current[$0.key] ?? "",
                               worksheet: $0.worksheet, valueType: $0.valueType)
            }
            message = "Atkurta \(mappings.count) susiejimų. Patikrinkite reikšmes ir dokumentą prieš kurdami kopiją."
        } catch { message = error.localizedDescription }
    }

    private func matchingValueKey(for field: String) -> String {
        let normalized = field.lowercased().folding(options: .diacriticInsensitive, locale: .current)
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if values[normalized] != nil { return normalized }
        return ""
    }

    private func exportCopy() {
        guard let sourceURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [
            "docx": UTType(filenameExtension: "docx") ?? .data,
            "xlsx": UTType(filenameExtension: "xlsx") ?? .data,
            "pdf": .pdf
        ].compactMap { $0.key == fileType ? $0.value : nil }
        panel.nameFieldStringValue = "\(sourceURL.deletingPathExtension().lastPathComponent)_juodrastis.\(fileType)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try DocumentFiller.validateDraftFilename(destination)
        } catch {
            message = error.localizedDescription
            return
        }
        let currentMappings = mappings
        let currentWordFields = wordTableFields
        let currentContentFields = wordContentFields
        let currentUnderlineFields = wordUnderlineFields
        let currentFileType = fileType
        let currentPositions: [PDFPositionedText]
        do {
            currentPositions = try fileType == "pdf" ? convertedPDFPositions() : []
        } catch {
            message = error.localizedDescription
            return
        }
        isExporting = true
        message = nil
        Task {
            do {
                let filled = try await Task.detached(priority: .userInitiated) {
                    switch currentFileType {
                    case "docx":
                        let tableMappings = try currentMappings.filter { $0.target.hasPrefix("table:") }.map { mapping in
                            guard let field = currentWordFields.first(where: { $0.id == mapping.target }) else {
                                throw TenderError.invalidInput("Word lentelės susiejimas nerastas.")
                            }
                            return WordTableMapping(field: field, value: mapping.value)
                        }
                        let contentMappings = try currentMappings.filter { $0.target.hasPrefix("content:") }.map { mapping in
                            guard let field = currentContentFields.first(where: { $0.id == mapping.target }) else {
                                throw TenderError.invalidInput("Word turinio valdiklio susiejimas nerastas.")
                            }
                            return WordContentMapping(field: field, value: mapping.value)
                        }
                        let underlineMappings = try currentMappings.filter { $0.target.hasPrefix("underline:") }.map { mapping in
                            guard let field = currentUnderlineFields.first(where: { $0.id == mapping.target }) else {
                                throw TenderError.invalidInput("Word pabrauktos vietos susiejimas nerastas.")
                            }
                            return WordUnderlineMapping(field: field, value: mapping.value)
                        }
                        return try DocumentFiller.fillWord(
                            source: sourceURL,
                            destination: destination,
                            values: Dictionary(uniqueKeysWithValues: currentMappings.filter { !$0.target.hasPrefix("table:") && !$0.target.hasPrefix("content:") && !$0.target.hasPrefix("underline:") }.map { ($0.key, $0.value) }),
                            tableMappings: tableMappings,
                            contentMappings: contentMappings,
                            underlineMappings: underlineMappings
                        )
                    case "xlsx":
                        return try DocumentFiller.fillExcel(
                            source: sourceURL,
                            destination: destination,
                            mappings: currentMappings.map {
                                ExcelCellMapping(worksheet: $0.worksheet, cell: $0.target, value: $0.value, valueType: $0.valueType)
                            }
                        ).map(\.cell)
                    case "pdf":
                        return try DocumentFiller.fillPDF(
                            source: sourceURL,
                            destination: destination,
                            values: Dictionary(uniqueKeysWithValues: currentMappings.map { ($0.target, $0.value) }),
                            positioned: currentPositions
                        )
                    default:
                        throw TenderError.invalidInput("Nepalaikomas dokumento formatas.")
                    }
                }.value
                message = "Sukurtas juodraštis, ne galutinis pasiūlymas: \(destination.lastPathComponent). Užpildyta laukų: \(filled.count). Originalas nepakeistas; visą kopiją būtina peržiūrėti."
            } catch {
                message = error.localizedDescription
            }
            isExporting = false
        }
    }

    private func convertedPDFPositions() throws -> [PDFPositionedText] {
        try pdfPositions.map { position in
            func number(_ text: String) -> Double? {
                Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
            }
            guard let page = Int(position.page), let x = number(position.x), let y = number(position.y),
                  let width = number(position.width), let height = number(position.height) else {
                throw TenderError.invalidInput("PDF koordinates ir puslapį įrašykite skaičiais.")
            }
            return PDFPositionedText(page: page, bounds: CGRect(x: x, y: y, width: width, height: height), value: position.value)
        }
    }

    private func findPDFSuggestions() {
        guard let sourceURL else { return }
        isScanningPDF = true
        message = "Vykdoma vietinė PDF pildymo vietų OCR paieška…"
        Task {
            do {
                let scan = try await Task.detached(priority: .userInitiated) {
                    try DocumentFiller.suggestPDFPositions(at: sourceURL)
                }.value
                pdfSuggestions = scan.suggestions
                let issues = scan.issues.isEmpty ? "" : " \(scan.issues.joined(separator: " "))"
                message = "Rasta galimų pildymo vietų: \(scan.suggestions.count). Patikrinkite jas peržiūroje.\(issues)"
            } catch {
                message = error.localizedDescription
            }
            isScanningPDF = false
        }
    }

    private func movePDFPosition(page: Int, point: CGPoint) {
        guard let selectedPDFPosition,
              let index = pdfPositions.firstIndex(where: { $0.id == selectedPDFPosition }),
              let pdfPage = pdfPreview?.page(at: page - 1) else { return }
        do {
            let current = try convertedPDFPositions()[index]
            let x = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), point.x)
            let y = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), point.y)
            guard let xValue = Double(x), let yValue = Double(y),
                  pdfPage.bounds(for: .cropBox).contains(CGRect(x: xValue, y: yValue,
                                                               width: current.bounds.width, height: current.bounds.height)) else {
                throw TenderError.invalidInput("Pasirinkta teksto vieta netelpa į PDF puslapį.")
            }
            var position = pdfPositions[index]
            position.page = String(page)
            position.x = x
            position.y = y
            guard position != pdfPositions[index] else { return }
            refreshPDFAfterMove = true
            pdfPositions[index] = position
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func updatePDFPreview() {
        guard let sourceURL else { return }
        do {
            pdfPreview = try DocumentFiller.previewPDF(
                source: sourceURL,
                values: Dictionary(uniqueKeysWithValues: mappings.map { ($0.target, $0.value) }),
                positioned: convertedPDFPositions()
            )
            message = nil
        } catch {
            pdfPreview = nil
            message = error.localizedDescription
        }
    }
}

private struct PriceListsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TenderStore
    @State private var supplier = ""
    @State private var csvText = ""
    @State private var headers: [String] = []
    @State private var worksheets: [PriceListSheet] = []
    @State private var selectedWorksheet = 0
    @State private var isXLSX = false
    @State private var suppliers: [SupplierRecord] = []
    @State private var selectedSupplierName = ""
    @State private var supplierContact = ""
    @State private var supplierEmail = ""
    @State private var supplierPhone = ""
    @State private var supplierWebsite = ""
    @State private var separator = ";"
    @State private var code = -1
    @State private var name = -1
    @State private var specification = -1
    @State private var unit = -1
    @State private var price = -1
    @State private var validUntil = -1
    @State private var items: [PriceItem] = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kainynai").font(.title2.bold())
            Text("CSV ir XLSX kainos importuojamos eurais. Susiekite stulpelius rankiniu būdu; esami įrašai neištrinami.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Tiekėjas", text: $supplier)
                Picker("CSV skirtukas", selection: $separator) {
                    Text("Kabliataškis").tag(";")
                    Text("Kablelis").tag(",")
                    Text("Tabuliacija").tag("\t")
                }.frame(width: 230)
                Button("Atverti CSV…") { chooseCSV() }
                Button("Atverti XLSX…") { chooseXLSX() }
            }
            if isXLSX, !worksheets.isEmpty {
                Picker("Darbalapis", selection: $selectedWorksheet) {
                    ForEach(worksheets.indices, id: \.self) { index in
                        Text(worksheets[index].name).tag(index)
                    }
                }
            }
            if !headers.isEmpty {
                Grid(alignment: .leading) {
                    columnPicker("Prekės kodas (nebūtina)", selection: $code)
                    columnPicker("Pavadinimas", selection: $name)
                    columnPicker("Techninis aprašymas (nebūtina)", selection: $specification)
                    columnPicker("Vienetas", selection: $unit)
                    columnPicker("Kaina", selection: $price)
                    columnPicker("Galiojimo data (nebūtina)", selection: $validUntil)
                }
                Button("Importuoti kainyną") { importPrices() }
            }
            DisclosureGroup("Tiekėjų valdymas · \(suppliers.count)") {
                HStack {
                    Picker("Tiekėjas", selection: $selectedSupplierName) {
                        Text("Naujas arba įrašykite pavadinimą").tag("")
                        ForEach(suppliers) { item in Text(item.name).tag(item.name) }
                    }
                    TextField("Tiekėjo pavadinimas", text: $supplier)
                }
                Grid(alignment: .leading) {
                    GridRow {
                        TextField("Kontaktinis asmuo", text: $supplierContact)
                        TextField("El. paštas", text: $supplierEmail)
                    }
                    GridRow {
                        TextField("Telefonas", text: $supplierPhone)
                        TextField("Svetainė", text: $supplierWebsite)
                    }
                }
                Button("Išsaugoti tiekėjo profilį") { saveSupplier() }
            }
            if let message {
                ScrollView {
                    Text(message).font(.caption).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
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
            guard !isXLSX else { return }
            csvText = ""
            headers = []
            message = "Pasikeitus skirtukui, CSV failą atverkite iš naujo."
        }
        .onChange(of: selectedWorksheet) { _, index in
            guard worksheets.indices.contains(index) else { return }
            headers = worksheets[index].rows.first ?? []
            resetColumnSelection()
        }
        .onChange(of: selectedSupplierName) { _, name in loadSupplier(name: name) }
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
            isXLSX = false
            worksheets = []
            csvText = text; headers = first
            resetColumnSelection()
            message = "Pasirinkite stulpelius prieš importuodami."
        } catch { message = error.localizedDescription }
    }

    private func chooseXLSX() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "xlsx") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            worksheets = try PriceListImport.sheets(in: url)
            guard !worksheets.isEmpty else { throw TenderError.invalidInput("XLSX faile nerasta darbalapių.") }
            isXLSX = true
            selectedWorksheet = 0
            headers = worksheets[0].rows.first ?? []
            csvText = ""
            resetColumnSelection()
            message = headers.isEmpty
                ? "Pasirinktame darbalapyje nėra skaitomų reikšmių."
                : "Pasirinkite darbalapį ir tikslius kainyno stulpelius."
        } catch { message = error.localizedDescription }
    }

    private func resetColumnSelection() {
        code = -1; name = -1; specification = -1; unit = -1; price = -1; validUntil = -1
    }

    private func importPrices() {
        do {
            let columns = PriceListColumns(
                code: code < 0 ? nil : code,
                name: name,
                specification: specification < 0 ? nil : specification,
                unit: unit,
                price: price,
                validUntil: validUntil < 0 ? nil : validUntil
            )
            let imported: [PriceItem]
            let reportMessage: String
            if isXLSX {
                let report = try PriceListImport.xlsxReport(worksheets, worksheet: selectedWorksheet,
                                                             supplier: supplier, columns: columns)
                imported = report.items
                let details = report.issues.map { "\(report.sheetName), eilutė \($0.row), \($0.cell): \($0.reason)" }
                reportMessage = "\(report.sheetName): importuota \(report.items.count), praleista \(report.skippedCount)." +
                    (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
            } else {
                imported = try PriceListImport.csv(csvText, separator: Character(separator), supplier: supplier, columns: columns)
                reportMessage = "Importuota įrašų: \(imported.count)."
            }
            guard !imported.isEmpty else {
                message = reportMessage + "\nTiekėjo kainynas nepakeistas."
                return
            }
            try store.saveSupplier(SupplierRecord(
                id: UUID().uuidString,
                name: supplier,
                contact: supplierContact,
                email: supplierEmail,
                phone: supplierPhone,
                website: supplierWebsite
            ))
            try store.loadPriceList(imported)
            headers = []; csvText = ""; worksheets = []; isXLSX = false
            reload()
            selectedSupplierName = supplier
            loadSupplier(name: supplier)
            message = reportMessage
        } catch { message = error.localizedDescription }
    }

    private func reload() {
        do {
            items = try store.priceItems()
            suppliers = try store.suppliers()
        }
        catch { message = error.localizedDescription }
    }

    private func loadSupplier(name: String) {
        guard !name.isEmpty else {
            supplierContact = ""; supplierEmail = ""; supplierPhone = ""; supplierWebsite = ""
            return
        }
        guard let item = suppliers.first(where: { $0.name == name }) else { return }
        supplier = item.name
        supplierContact = item.contact
        supplierEmail = item.email
        supplierPhone = item.phone
        supplierWebsite = item.website
    }

    private func saveSupplier() {
        do {
            try store.saveSupplier(SupplierRecord(
                id: suppliers.first(where: { $0.name == supplier })?.id ?? UUID().uuidString,
                name: supplier,
                contact: supplierContact,
                email: supplierEmail,
                phone: supplierPhone,
                website: supplierWebsite
            ))
            reload()
            selectedSupplierName = supplier
            loadSupplier(name: supplier)
            message = "Tiekėjo kontaktai išsaugoti."
        } catch { message = error.localizedDescription }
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
    @StateObject private var downloader = ModelDownloader()
    @State private var cliPath = ""
    @State private var modelPath = ""
    @State private var backupError: String?
    @State private var modelTestMessage: String?
    @State private var isTestingModel = false
    @State private var isImportingModel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Vietinis apdorojimas").font(.title2.bold())
            Text("AI išvados generuojamos lokaliai su llama.cpp; modelio failą galite importuoti iš disko arba pasirinktinai atsisiųsti iš oficialios Qwen saugyklos. Modelio atsisiuntimas yra vienintelis šios kortelės veiksmas, kuriam reikia interneto.")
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
                Button("Importuoti GGUF…") { importModel() }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Qwen3 modelio importavimo vedlys").font(.headline)
                ForEach(LocalModelPreset.all) { preset in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(preset.name) · \(preset.sizeText)")
                            Text(preset.memoryNote).font(.caption).foregroundStyle(.secondary)
                            Link("Qwen · Apache 2.0", destination: preset.repositoryURL)
                                .font(.caption)
                        }
                        Spacer()
                        Button(downloader.isDownloading ? "Atsiunčiama…" : "Atsisiųsti") {
                            downloadModel(preset)
                        }
                        .disabled(downloader.isDownloading)
                    }
                }
                if downloader.isDownloading {
                    ProgressView(value: downloader.progress)
                    Text(isImportingModel
                         ? "Kopijuojamas GGUF failas į vietinę saugyklą…"
                         : "\(Int(downloader.progress * 100))% · išsaugoma vietoje, tikrinama SHA-256")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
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
            Text("Metal GPU bandomas pirmiausia; jei jis neveikia, vykdomas CPU atsarginis bandymas. Modelio testas atlieka tikrą lietuvišką ištraukimą ir tikrina, ar citata pažodžiui yra šaltinyje. 16 GB įrenginyje 4B variantas yra taupesnis; 8B gali naudoti didelę atminties dalį.")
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
        .frame(width: 720)
        .onAppear {
            cliPath = (try? store.setting(key: "llama_cli_path")) ?? ""
            let configuredModel = (try? store.setting(key: "gguf_model_path")) ?? ""
            modelPath = configuredModel.isEmpty ? (LocalModelClient.bundledModelPath ?? "") : configuredModel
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

    private func importModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        guard panel.runModal() == .OK, let source = panel.url else { return }
        isImportingModel = true
        Task {
            let access = source.startAccessingSecurityScopedResource()
            defer {
                if access { source.stopAccessingSecurityScopedResource() }
                isImportingModel = false
            }
            do {
                let destination = try await downloader.importFile(source)
                modelPath = destination.path
                try store.saveSetting(key: "gguf_model_path", value: destination.path)
                modelTestMessage = "Modelis nukopijuotas į vietinę programos saugyklą."
            } catch {
                modelTestMessage = error.localizedDescription
            }
        }
    }

    private func downloadModel(_ preset: LocalModelPreset) {
        Task {
            do {
                let url = try await downloader.download(preset)
                modelPath = url.path
                try store.saveSetting(key: "gguf_model_path", value: url.path)
                modelTestMessage = "\(preset.name) atsisiųstas ir patikrintas SHA-256."
            } catch {
                modelTestMessage = error.localizedDescription
            }
        }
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
