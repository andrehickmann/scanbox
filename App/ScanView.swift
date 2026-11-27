import BriefScanKit
import SwiftUI

struct ScanView: View {
    @Environment(AppModel.self) private var model
    let session: ScanSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if session.mode == .duplex { progress }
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
        return HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Text(index < current ? "✓ \(step)" : step)
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .foregroundStyle(index == current ? Color.white : index < current ? Color.green : Color.secondary)
                    .background(index == current ? Color.accentColor : Color.clear)
                    .overlay(Rectangle().strokeBorder(.separator))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private var banner: some View {
        switch session.phase {
        case .waitingForPaper(.fronts):
            Banner(icon: "tray.and.arrow.down", title: session.mode == .duplex
                   ? "Stapel mit der Vorderseite nach oben einlegen"
                   : "Blätter mit der bedruckten Seite nach oben einlegen",
                   text: "Sobald der Einzug Papier erkennt, startet der Scan nach drei Sekunden von selbst.") {
                Button("Abbrechen") { model.cancelScan() }
                Button("Jetzt scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
            }
        case .waitingForPaper(.backs):
            Banner(icon: "arrow.uturn.left", title: "Stapel herausnehmen, wie eine Buchseite wenden, wieder einlegen",
                   text: "\(session.fronts.count) Vorderseiten empfangen. Durchgang 2 startet, sobald wieder Papier im Einzug liegt. Lass den Stapel los, bevor er eingezogen wird.") {
                Button("Abbrechen") { model.cancelScan() }
                Button("Durchgang 1 wiederholen") { session.repeatPass(.fronts) }
                Button("Rückseiten scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
            }
        case .waitingForPaper:
            EmptyView()
        case .scanning:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(session.mode == .platen ? "Scanne vom Glas …" : "Scanne … jede Seite erscheint, sobald sie empfangen ist.")
                Spacer()
                Button("Abbrechen") { model.cancelScan() }
            }
        case .mismatch:
            Banner(icon: "exclamationmark.triangle", tint: .orange,
                   title: "\(session.fronts.count) Vorderseiten, aber \(session.backs.count) Rückseiten",
                   text: "Vielleicht wurden zwei Blätter gleichzeitig eingezogen. Alle Seiten bleiben erhalten, egal was du wählst.") {
                Button("Abbrechen") { model.cancelScan() }
                Button("Trotzdem zusammenführen") { session.mergeAnyway() }
                Button("Durchgang 2 wiederholen") { session.repeatPass(.backs) }.buttonStyle(.borderedProminent)
            }
        case .failed(let message, let pass):
            Banner(icon: "exclamationmark.octagon", tint: .red, title: "Scan unterbrochen",
                   text: "\(message)\nBereits empfangene Seiten bleiben erhalten. Behebe die Störung am Gerät, lege die restlichen Blätter ein und setze fort – oder wiederhole den Durchgang mit dem ganzen Stapel.") {
                Button("Abbrechen") { model.cancelScan() }
                Button("Durchgang wiederholen") { session.repeatPass(pass) }
                Button("Fortsetzen") { session.continuePass(pass) }.buttonStyle(.borderedProminent)
            }
        case .finished, .cancelled:
            EmptyView()
        }
    }

    private func row(_ title: String, pages: [Page], live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title) · \(pages.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(pages) { PageThumbnail(page: $0, width: 90) }
                    if live {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                            .foregroundStyle(.secondary)
                            .frame(width: 90, height: 128)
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
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(tint).frame(width: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            HStack { actions }
        }
        .padding(16)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}
