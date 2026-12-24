import PhoneApp
import PumpSession
import SwiftUI

/// Which of the two holds the pump, this iPhone or the Pebble, and moving it. Shown once a Pebble that can hold one is
/// connected.
struct PumpHolderSection: View {
    let model: AppModel
    @State private var confirmGive = false
    @State private var confirmTake = false
    @State private var confirmWithoutAnswer = false
    @State private var working = false
    @State private var refusal: String?

    var body: some View {
        PumpHolderRows(
            holder: model.pumpHolder, paired: model.pairing != nil, offersGiving: model.offersGivingToWatch,
            working: working, give: { confirmGive = true }, take: { confirmTake = true }
        )
        .confirmationDialog(AppModel.giveTitle, isPresented: $confirmGive, titleVisibility: .visible) {
            Button("Let go of the pump", role: .destructive) { run { refusal = await model.giveToWatch() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.giveBody)
        }
        .confirmationDialog(AppModel.takeTitle, isPresented: $confirmTake, titleVisibility: .visible) {
            Button("Use this iPhone") { run { answered(await model.takeFromWatch()) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AppModel.takeBody)
        }
        .confirmationDialog(
            AppModel.takeWithoutAnswerTitle, isPresented: $confirmWithoutAnswer, titleVisibility: .visible
        ) {
            Button("Use this iPhone anyway", role: .destructive) {
                run { answered(await model.takeFromWatch(withoutAnswer: true)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AppModel.takeWithoutAnswerBody)
        }
        .alert(
            "The pump stays where it is",
            isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refusal ?? "")
        }
    }

    private func answered(_ answer: AppModel.TakeRefusal?) {
        switch answer {
        case .kept(let why): refusal = why
        case .noAnswer: confirmWithoutAnswer = true
        case nil: break
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        working = true
        Task {
            await work()
            working = false
        }
    }
}

/// What the section shows, from plain values.
struct PumpHolderRows: View {
    let holder: PumpHolder
    let paired: Bool
    let offersGiving: Bool
    let working: Bool
    let give: () -> Void
    let take: () -> Void

    var body: some View {
        Section {
            LabeledContent("Pump", value: PumpHolderCopy.held(holder, paired: paired))
            if let more = PumpHolderCopy.explanation(holder) {
                Text(more).font(.footnote).foregroundStyle(.secondary)
            }
            if offersGiving { Button("Give the pump to the watch", action: give).disabled(working) }
            if holder != .phone { Button("Use this iPhone instead", action: take).disabled(working) }
        } header: {
            Text("Who has the pump")
        }
    }
}
