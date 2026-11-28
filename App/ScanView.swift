import ScanboxKit
import SwiftUI

struct ScanView: View {
    @Environment(AppModel.self) private var model
    let session: ScanSession
    @State private var zoomed: ViewerStart?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if session.mode == .duplex { progress.frame(maxWidth: .infinity) }
                banner
                if !session.fronts.isEmpty || isScanning(.fronts) {
                    row(session.mode == .duplex ? "Vorderseiten" : "Seiten", pages: session.fronts, live: isScanning(.fronts))
                }
                if !session.backs.isEmpty || isScanning(.backs) {
                    row("Rückseiten", pages: session.backs, live: isScanning(.backs))
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .finished { model.finishScan() }
        }
        .sheet(item: $zoomed) { start in
            // Pages keep arriving while the sheet is open; the viewer pages through all of them.
            PageViewer(pages: session.fronts + session.backs, startingAt: start.id)
        }
    }

    private func isScanning(_ pass: ScanSession.Pass) -> Bool { session.phase == .scanning(pass) }

    private var progress: some View {
        let steps = ["Einlegen", "Durchgang 1", "Wenden", "Durchgang 2", "Prüfen"]
        let current: Int = switch session.phase {
        case .waitingForPaper(.fronts): 0
        case .scanning(.fronts), .failed(_, .fronts): 1
        case .waitingForPaper(.backs): 2
        case .scanning(.backs), .failed(_, .backs): 3
        default: 4
        }
        return HStack(spacing: 10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    Capsule()
                        .fill(index <= current ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(height: 3)
                        .frame(minWidth: 16, maxWidth: 56)
                }
                StepMarker(number: index + 1, title: step,
                           state: index < current ? .done : index == current ? .current : .upcoming)
            }
        }
        .padding(.vertical, 4)
        .animation(.easeInOut(duration: 0.25), value: current)
    }

    @ViewBuilder
    private var banner: some View {
        switch session.phase {
        case .waitingForPaper(.fronts):
            Banner(icon: "tray.and.arrow.down", title: model.isAppendingScan ? "Seiten zum Hinzufügen einlegen" : session.mode == .duplex
                   ? "Stapel mit der Vorderseite nach oben einlegen"
                   : "Blätter mit der bedruckten Seite nach oben einlegen",
                   text: "Sobald der Einzug Papier erkennt, startet der Scan nach drei Sekunden von selbst.") {
                Button("Abbrechen") { model.cancelScan() }.keyboardShortcut(.cancelAction)
                Button("Jetzt scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
            }
        case .waitingForPaper(.backs):
            Banner(icon: "arrow.uturn.left", title: "Stapel herausnehmen, wie eine Buchseite wenden, wieder einlegen",
                   text: "\(session.fronts.count) Vorderseiten empfangen. Durchgang 2 startet, sobald wieder Papier im Einzug liegt. Lass den Stapel los, bevor er eingezogen wird.") {
                Button("Abbrechen") { model.cancelScan() }.keyboardShortcut(.cancelAction)
                Button("Durchgang 1 wiederholen") { session.repeatPass(.fronts) }
                Button("Rückseiten scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
            }
        case .waitingForPaper:
            EmptyView()
        case .scanning:
            HStack(spacing: 12) {
                ProgressView().controlSize(.regular)
                Text(session.mode == .platen ? "Scanne vom Glas …" : "Scanne … jede Seite erscheint, sobald sie empfangen ist.")
                    .font(.headline)
                Spacer()
                Button("Abbrechen") { model.cancelScan() }.keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }
            .padding(18)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        case .mismatch:
            Banner(icon: "exclamationmark.triangle", tint: .orange,
                   title: "\(session.fronts.count) Vorderseiten, aber \(session.backs.count) Rückseiten",
                   text: "Vielleicht wurden zwei Blätter gleichzeitig eingezogen. Alle Seiten bleiben erhalten, egal was du wählst.") {
                Button("Abbrechen") { model.cancelScan() }.keyboardShortcut(.cancelAction)
                Button("Trotzdem zusammenführen") { session.mergeAnyway() }
                Button("Durchgang 2 wiederholen") { session.repeatPass(.backs) }.buttonStyle(.borderedProminent)
            }
        case .failed(let message, let pass):
            Banner(icon: "exclamationmark.octagon", tint: .red, title: "Scan unterbrochen",
                   text: "\(message)\nBereits empfangene Seiten bleiben erhalten. Behebe die Störung am Gerät, lege die restlichen Blätter ein und setze fort – oder wiederhole den Durchgang mit dem ganzen Stapel.") {
                Button("Abbrechen") { model.cancelScan() }.keyboardShortcut(.cancelAction)
                Button("Durchgang wiederholen") { session.repeatPass(pass) }
                Button("Fortsetzen") { session.continuePass(pass) }.buttonStyle(.borderedProminent)
            }
        case .finished, .cancelled:
            EmptyView()
        }
    }

    private func row(_ title: String, pages: [Page], live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(title) · \(pages.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                if !pages.isEmpty { Text("Doppelklick vergrößert").font(.caption).foregroundStyle(.tertiary) }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(pages) { page in
                        PageThumbnail(page: page, width: 110)
                            .onTapGesture(count: 2) { zoomed = ViewerStart(id: page.id) }
                            .help("Doppelklick vergrößert")
                    }
                    if live {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                            .foregroundStyle(.secondary)
                            .frame(width: 110, height: 156)
                            .overlay(Text("empfange …").font(.caption).foregroundStyle(.secondary))
                    }
                }
                .padding(2)
            }
        }
    }
}

private struct Banner<Actions: View>: View {
    var icon: String
    var tint: Color = .accentColor
    var title: String
    var text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: icon).font(.system(size: 34, weight: .medium)).foregroundStyle(tint).frame(width: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            HStack(spacing: 10) { actions }
                .controlSize(.large)
        }
        .padding(18)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct StepMarker: View {
    enum State { case done, current, upcoming }
    let number: Int
    let title: String
    let state: State

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(state == .upcoming ? Color.secondary.opacity(0.15) : Color.accentColor)
                if state == .done {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(state == .current ? Color.white : Color.secondary)
                }
            }
            .frame(width: 30, height: 30)
            .overlay {
                if state == .current {
                    Circle().strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 4).padding(-5)
                }
            }
            Text(title)
                .font(.system(size: 14, weight: state == .current ? .semibold : .regular))
                .foregroundStyle(state == .upcoming ? .secondary : .primary)
                .fixedSize()
        }
    }
}
