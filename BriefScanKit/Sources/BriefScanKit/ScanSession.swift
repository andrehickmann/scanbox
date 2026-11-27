import Foundation

public struct ScanOptions: Sendable {
    public var settings = ScanSettings()
    public var detectBlankPages = true
    public var blankThreshold = BlankPageDetector.defaultThreshold
    public var deskew = true
    /// Extra rotation for backs, 0 or 180 depending on how the stack is flipped.
    public var backRotation = 0
    /// How long paper must sit in the ADF before a pass starts.
    public var paperSettleTime: Duration = .seconds(3)

    public init() {}
}

/// Runs a guided scan: one pass for simplex/platen, two passes plus merge for duplex.
/// Pages received so far are never discarded by errors or a page count mismatch.
@MainActor @Observable
public final class ScanSession {
    public enum Mode: Sendable { case duplex, simplex, platen }
    public enum Pass: Sendable { case fronts, backs }

    public enum Phase: Equatable {
        /// Polling the ADF until paper is detected (for backs: after flipping the stack).
        case waitingForPaper(Pass)
        case scanning(Pass)
        /// Duplex passes delivered different page counts; the user decides.
        case mismatch
        case failed(String, Pass)
        case finished
        case cancelled
    }

    public let mode: Mode
    public let options: ScanOptions
    public private(set) var phase: Phase
    public private(set) var fronts: [Page] = []
    public private(set) var backs: [Page] = []

    private let client: any ScannerClient
    private var task: Task<Void, Never>?

    public init(client: any ScannerClient, mode: Mode, options: ScanOptions) {
        self.client = client
        self.mode = mode
        var options = options
        options.settings.source = mode == .platen ? .platen : .feeder
        self.options = options
        phase = .waitingForPaper(.fronts)
    }

    public func start() { run(.fronts, waitForPaper: mode != .platen) }

    /// Starts the waiting pass right away, without waiting for the ADF sensor.
    public func scanNow() {
        guard case .waitingForPaper(let pass) = phase else { return }
        run(pass, waitForPaper: false)
    }

    /// Discards the pages of `pass` and scans it again.
    public func repeatPass(_ pass: Pass) {
        if pass == .fronts { fronts = [] } else { backs = [] }
        run(pass, waitForPaper: mode != .platen)
    }

    /// After an error: keeps the pages of `pass` and scans the rest of the stack into it.
    public func continuePass(_ pass: Pass) { run(pass, waitForPaper: mode != .platen) }

    /// Accepts a duplex scan despite different page counts.
    public func mergeAnyway() {
        if phase == .mismatch { phase = .finished }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        phase = .cancelled
    }

    /// Final page order. Duplex: F1, B1, F2, B2 … (backs arrive last sheet first);
    /// blank backs are marked and hidden, never fronts.
    public var result: [Page] {
        guard mode == .duplex else { return fronts }
        let labeledFronts = fronts.enumerated().map { index, page in
            var page = page
            page.label = "V\(index + 1)"
            return page
        }
        let labeledBacks = backs.enumerated().map { index, page in
            var page = page
            page.label = "R\(backs.count - index)"
            return page
        }
        return interleave(fronts: labeledFronts, backs: labeledBacks)
    }

    private func run(_ pass: Pass, waitForPaper: Bool) {
        task?.cancel()
        task = Task { [weak self] in await self?.scan(pass, waitForPaper: waitForPaper) }
    }

    private func scan(_ pass: Pass, waitForPaper: Bool) async {
        do {
            if waitForPaper {
                phase = .waitingForPaper(pass)
                try await waitForLoadedFeeder(client, stableFor: options.paperSettleTime)
            }
            phase = .scanning(pass)
            for try await document in client.documents(options.settings) {
                let processed = await PageProcessor.process(document, resolution: options.settings.resolution, deskew: options.deskew)
                try Task.checkCancellation()
                for item in processed {
                    guard var page = Page(item) else { continue }
                    if pass == .backs {
                        page.rotation = options.backRotation
                        if options.detectBlankPages && item.inkRatio < options.blankThreshold {
                            page.isBlank = true
                            page.isHidden = true
                        }
                        backs.append(page)
                    } else {
                        fronts.append(page)
                    }
                }
            }
            finish(pass)
        } catch is CancellationError {
            // cancel() already set the phase, or a new pass replaced this one.
        } catch {
            if !Task.isCancelled { phase = .failed(error.localizedDescription, pass) }
        }
    }

    private func finish(_ pass: Pass) {
        switch (mode, pass) {
        case (.duplex, .fronts):
            run(.backs, waitForPaper: true)
        case (.duplex, .backs):
            phase = fronts.count == backs.count ? .finished : .mismatch
        default:
            phase = .finished
        }
    }
}
