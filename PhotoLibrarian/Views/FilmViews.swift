import PhotoLibrarianCore
import SwiftUI

/// A roll's heading: its name and development date, both editable before importing,
/// because together they are its folder.
struct RollHeader: View {
    let section: GridSection
    let roll: FilmRoll
    let model: ImportModel
    @State private var showingDetails = false

    private var isEditable: Bool { model.phase == .ready }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "film")
                .font(.title3)
                .foregroundStyle(.secondary)
            TextField("Roll name", text: name)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .frame(minWidth: 140, maxWidth: 300)
                .disabled(!isEditable)
                .help("The roll's folder name")
            Text("^[\(section.items.count) frame](inflect: true)")
                .foregroundStyle(.secondary)
                .fixedSize()
            DatePicker("Developed", selection: developed, displayedComponents: .date)
                .datePickerStyle(.field)
                .fixedSize()
                .disabled(!isEditable)
                .help("Film is filed under the year it was developed, so a roll shot across New Year stays together")
            Label(section.folder, systemImage: "folder")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Details…") { showingDetails = true }
                .buttonStyle(.link)
                .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
                    RollDetailsView(rollID: roll.id, model: model)
                }
            Button(model.isSelected(section) ? "Deselect Roll" : "Select Roll") {
                model.setSelected(section, !model.isSelected(section))
            }
            .buttonStyle(.link)
            .disabled(model.isImporting)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var name: Binding<String> {
        Binding(
            get: { model.roll(for: roll.id)?.name ?? roll.name },
            set: { value in model.editRoll(roll.id) { $0.name = value } }
        )
    }

    private var developed: Binding<Date> {
        Binding(
            get: { (model.roll(for: roll.id) ?? roll).developed.noon ?? .now },
            set: { value in model.editRoll(roll.id) { $0.developed = DayKey(value) } }
        )
    }
}

/// What the scans can't say about themselves. Kept in the app's library — the one rule
/// means nothing is written into the scans.
struct RollDetailsView: View {
    let rollID: String
    let model: ImportModel

    private var roll: FilmRoll? { model.roll(for: rollID) }

    var body: some View {
        Form {
            TextField("Camera", text: camera, prompt: Text("Olympus 35 RC"))
            TextField("Film stock", text: stock, prompt: Text("Kodak Gold 200"))
            Toggle("I know when it was shot", isOn: shotKnown)
            if roll?.shotFrom != nil {
                DatePicker("First frame", selection: shotFrom, displayedComponents: .date)
                DatePicker("Last frame", selection: shotTo, displayedComponents: .date)
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .disabled(model.phase != .ready)
    }

    private var camera: Binding<String> {
        Binding(
            get: { roll?.camera ?? "" },
            set: { value in model.editRoll(rollID) { $0.camera = value.isEmpty ? nil : value } }
        )
    }

    private var stock: Binding<String> {
        Binding(
            get: { roll?.stock ?? "" },
            set: { value in model.editRoll(rollID) { $0.stock = value.isEmpty ? nil : value } }
        )
    }

    private var shotKnown: Binding<Bool> {
        Binding(
            get: { roll?.shotFrom != nil },
            set: { known in
                model.editRoll(rollID) { roll in
                    roll.shotFrom = known ? (roll.shotFrom ?? roll.developed) : nil
                    roll.shotTo = known ? (roll.shotTo ?? roll.developed) : nil
                }
            }
        )
    }

    private var shotFrom: Binding<Date> {
        Binding(
            get: { roll?.shotFrom?.noon ?? .now },
            set: { value in model.editRoll(rollID) { $0.shotFrom = DayKey(value) } }
        )
    }

    private var shotTo: Binding<Date> {
        Binding(
            get: { roll?.shotTo?.noon ?? .now },
            set: { value in model.editRoll(rollID) { $0.shotTo = DayKey(value) } }
        )
    }
}
