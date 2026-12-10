import ScanboxKit
import SwiftUI
import VisionKit

/// A running printer scan: waiting for paper, scanning, turning the stack, errors.
struct ScanFlowView: View {
    @Environment(PhoneModel.self) private var model
    let session: ScanSession

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if session.mode == .duplex {
                        passRow(1, "Vorderseiten", pages: session.fronts, done: isDone(.fronts))
                    }
                    stepCard
                    if session.mode == .duplex, !session.backs.isEmpty || session.phase == .scanning(.backs) {
                        passRow(2, "Rückseiten", pages: session.backs, done: false)
                    } else if session.mode != .duplex, !session.fronts.isEmpty {
                        passRow(1, "Seiten", pages: session.fronts, done: false)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.cancelScan() } }
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .finished { model.finishScan() }
        }
    }

    private var title: String {
        switch session.mode {
        case .duplex: "Beidseitig scannen"
        case .simplex: "Einseitig scannen"
        case .platen: "Vom Glas scannen"
        }
    }

    private func isDone(_ pass: ScanSession.Pass) -> Bool {
        switch session.phase {
        case .waitingForPaper(.backs), .scanning(.backs), .failed(_, .backs), .mismatch, .finished: pass == .fronts
        default: false
        }
    }

    private func passRow(_ number: Int, _ title: String, pages: [Page], done: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill")
                .font(.title2).foregroundStyle(done ? .green : .accentColor)
            VStack(alignment: .leading) {
                Text(title).fontWeight(.semibold)
                Text("\(pages.count) Seiten empfangen").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: -12) {
                ForEach(pages.suffix(4)) { PageImage(page: $0, width: 28) }
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var stepCard: some View {
        switch session.phase {
        case .waitingForPaper(.fronts):
            card(icon: "tray.and.arrow.down",
                 title: session.mode == .duplex ? "Stapel mit der Schrift nach oben einlegen" : "Blätter mit der bedruckten Seite nach oben einlegen",
                 text: "Sobald der Einzug Papier erkennt, startet der Scan nach drei Sekunden von selbst.", waiting: true) {
                Button("Jetzt scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
            }
        case .waitingForPaper(.backs):
            card(icon: "arrow.uturn.left", title: "Stapel wenden und wieder einlegen",
                 text: "Wie eine Buchseite umblättern. Scanbox startet, sobald Papier im Einzug liegt.", waiting: true) {
                Button("Rückseiten jetzt scannen") { session.scanNow() }.buttonStyle(.borderedProminent)
                Button("Nur Vorderseiten verwenden") { model.finishScan() }
                Button("Vorderseiten wiederholen") { session.repeatPass(.fronts) }
            }
        case .scanning:
            card(icon: "printer", title: session.mode == .platen ? "Scanne vom Glas …" : "Scanne …",
                 text: "Jede Seite erscheint, sobald sie empfangen ist. Lass Scanbox dabei geöffnet.", waiting: true) { EmptyView() }
        case .mismatch:
            card(icon: "exclamationmark.triangle", tint: .orange,
                 title: "\(session.fronts.count) Vorderseiten, aber \(session.backs.count) Rückseiten",
                 text: "Vielleicht wurden zwei Blätter gleichzeitig eingezogen. Alle Seiten bleiben erhalten.", waiting: false) {
                Button("Rückseiten wiederholen") { session.repeatPass(.backs) }.buttonStyle(.borderedProminent)
                Button("Trotzdem zusammenführen") { session.mergeAnyway() }
            }
        case .failed(let message, let pass):
            card(icon: "exclamationmark.octagon", tint: .red, title: "Scan unterbrochen",
                 text: "\(message)\nEmpfangene Seiten bleiben erhalten. Störung beheben, restliche Blätter einlegen und fortsetzen.", waiting: false) {
                Button("Fortsetzen") { session.continuePass(pass) }.buttonStyle(.borderedProminent)
                Button("Durchgang wiederholen") { session.repeatPass(pass) }
            }
        case .finished, .cancelled:
            ProgressView()
        }
    }

    private func card<Actions: View>(icon: String, tint: Color = .accentColor, title: String, text: String, waiting: Bool,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 44, weight: .medium)).foregroundStyle(tint)
            Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if waiting { ProgressView() }
            VStack(spacing: 10) { actions() }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.6), lineWidth: 2))
    }
}

/// Apple's document camera: finds the sheet's edges, shoots by itself and straightens the page.
struct DocumentCamera: UIViewControllerRepresentable {
    /// Called with the pages taken, empty if cancelled.
    let done: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        guard VNDocumentCameraViewController.isSupported else {
            let alert = UIAlertController(title: "Keine Kamera", message: "Dieses Gerät kann keine Dokumente fotografieren.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done([]) })
            return alert
        }
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: ([UIImage]) -> Void
        init(done: @escaping ([UIImage]) -> Void) { self.done = done }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            done((0..<scan.pageCount).map(scan.imageOfPage(at:)))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done([]) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { done([]) }
    }
}
