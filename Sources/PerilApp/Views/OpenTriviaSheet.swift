import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct OpenTriviaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var boardStore: BoardStore
    @ObservedObject public var questionBank: QuestionBankStore
    public var onBoardSelected: (GameBoard) -> Void

    @State private var errorMessage: String?

    public var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Trivia sources", subtitle: "Deal a board offline, fetch an open set, or import a file.") {
                Button("Done") { dismiss() }
                    .buttonStyle(StudioGoldButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
            // Hero card: 100% Offline Pre-Translated Jeopardy Bank
            HStack(spacing: 14) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Deal Fresh 61-Clue Offline Board")
                        .font(.headline)
                    Text("\(questionBank.totalCount) pre-translated Jeopardy clues across \(questionBank.categoryCount) categories (\(questionBank.unplayedCount) unplayed) — works 100% offline with zero API calls.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dealOffline()
                } label: {
                    Label("Deal Offline", systemImage: "shuffle.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))

            // Optional Online Sync card
            HStack(spacing: 14) {
                Image(systemName: "globe.americas.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Fetch Live Online Trivia Sets (Optional)")
                        .font(.headline)
                    Text("Pull 3 extra 61-clue boards from The Trivia API, OpenTriviaQA & OpenTDB and cache them translated locally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    loadAll()
                } label: {
                    Label(boardStore.isSyncingOpenSets ? "Loading..." : "Fetch Online", systemImage: "arrow.down.circle")
                }
                .disabled(boardStore.isSyncingOpenSets)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            // Individual Open Sources
            VStack(spacing: 10) {
                ForEach(OpenTriviaSource.allCases) { source in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.displayName).font(.headline)
                            Text(source.licenseNote).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Fetch Fresh 61-Clue Board") {
                            loadSingle(source)
                        }
                        .disabled(boardStore.isSyncingOpenSets)
                    }
                    .padding(12)
                    .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            // Bulk-Grow Local Question Bank for Hybrid AI Curation
            HStack(spacing: 12) {
                Image(systemName: "books.vertical.fill")
                    .font(.title2)
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Local Verified Question Bank (\(questionBank.totalCount) clues)")
                        .font(.headline)
                    Text("Bulk-index hundreds of pre-validated open clues so Hybrid AI board curation can pick verified facts instead of inventing them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(questionBank.isGrowingBank ? "Indexing..." : "Index +500 Clues") {
                    Task { _ = await questionBank.growBankFromOpenSources() }
                }
                .disabled(questionBank.isGrowingBank || boardStore.isSyncingOpenSets)
            }
            .padding(12)
            .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 10))

            // Local Dataset Import Box
            HStack(spacing: 12) {
                Image(systemName: "doc.badge.plus")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Local Open Dataset File")
                        .font(.headline)
                    Text("Supports Peril JSON, classic Jeopardy JSON (JEOPARDY_QUESTIONS1.json), jwolle1 TSV, OpenTDB JSON & OpenTriviaQA text.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose File...") {
                    importFile()
                }
                .disabled(boardStore.isSyncingOpenSets)
            }
            .padding(12)
            .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 10))

            if boardStore.isSyncingOpenSets {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(boardStore.openSyncStatus ?? "Loading open trivia sets...")
                        .font(.callout.bold())
                }
            } else if let status = boardStore.openSyncStatus {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            }

            if let err = errorMessage {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            Spacer()

            Text("Attribution: Open Trivia DB (opentdb.com) & OpenTriviaQA (github.com/uberspot/OpenTriviaQA) are licensed under CC BY-SA 4.0. Multiple-choice-only prompts are automatically filtered out for spoken buzz-in play.")
                .font(.caption2)
                .foregroundStyle(StudioPalette.workspaceMuted)
                }
                .padding(24)
            }
        }
        .foregroundStyle(StudioPalette.workspaceText)
        .background(StudioPalette.workspace)
        .tint(StudioPalette.boardBlueTop)
        .preferredColorScheme(.dark)
        .frame(width: 640, height: 560)
    }

    private func dealOffline() {
        errorMessage = nil
        do {
            let board = try boardStore.dealOfflineBoard()
            onBoardSelected(board)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadAll() {
        errorMessage = nil
        Task {
            let added = await boardStore.loadAllOpenSources(quiet: false)
            if let first = added.first {
                onBoardSelected(first)
            }
        }
    }

    private func loadSingle(_ source: OpenTriviaSource) {
        errorMessage = nil
        Task {
            do {
                let board = try await boardStore.loadSingleOpenSource(source)
                onBoardSelected(board)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importFile() {
        errorMessage = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let imported = try boardStore.importDataset(from: url)
                if let first = imported.first {
                    onBoardSelected(first)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
