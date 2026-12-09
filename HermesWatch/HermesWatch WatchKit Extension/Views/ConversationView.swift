// ConversationView.swift
//
// The transcript: every saved exchange, oldest at the top, plus whatever is
// streaming right now. Your prompts are quiet and right-aligned; Hermes' answers
// are bright and left-aligned. Tappable openers when there's no history yet.
//
// This is a *pushed* screen, not a page (see MainScreenView): leaving it is the
// Back button in the navigation bar — one tap from any scroll position — so a
// long conversation can never trap you inside it the way it did when this was
// the middle page of a pager.
//
// It also opens windowed: the last few exchanges are drawn, with a "show
// earlier" row above them. Scrolling back through months of history to find the
// newest answer was the other half of that complaint.

import SwiftUI

struct ConversationView: View {
    @EnvironmentObject var conversation: HermesConversation

    /// How many exchanges are rendered up front. "Show earlier" grows it.
    @State private var visibleTurns = 6

    private let suggestions = [
        "What are you working on?",
        "Summarise today",
        "Check my calendar",
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if conversation.turns.isEmpty && conversation.displayText.isEmpty {
                emptyState
            } else {
                transcript
            }
        }
        .navigationTitle("Chat")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Try asking")
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)

            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    HermesHapticService.shared.play(.notification)
                    conversation.send(suggestion)
                } label: {
                    HStack(spacing: 5) {
                        Text(suggestion)
                            .font(.footnote)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(7)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill(Color.white.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private var transcript: some View {
        let turns = conversation.turns
        let hidden = max(0, turns.count - visibleTurns)

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if hidden > 0 {
                        Button {
                            HermesHapticService.shared.play(.heartbeat)
                            visibleTurns += 12
                        } label: {
                            Label("\(hidden) earlier", systemImage: "arrow.up")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.09)))
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(turns.suffix(visibleTurns)) { turn in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(turn.prompt)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .multilineTextAlignment(.trailing)

                            Text(turn.reply)
                                .font(.footnote)
                                .foregroundColor(.white.opacity(0.92))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // The live answer, marked so it's obvious which one is newest.
                    if !conversation.displayText.isEmpty || conversation.mode == .running {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(conversation.lastPrompt)
                                    .font(.caption2)
                                    .foregroundColor(.accentColor)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                                Text("latest")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundColor(.accentColor.opacity(0.8))
                                    .textCase(.uppercase)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)

                            if conversation.displayText.isEmpty {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("Thinking…")
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                }
                            } else {
                                Text(conversation.displayText)
                                    .font(.body)
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    if let error = conversation.lastError {
                        Text(error)
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }

                    // Suggestions stay reachable once there is history, too.
                    if !conversation.isBusy {
                        suggestionRow
                    }

                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 4)
            }
            .onChange(of: conversation.displayText) { _, _ in scrollToBottom(proxy) }
            .onChange(of: conversation.turns.count) { _, _ in scrollToBottom(proxy) }
            .onChange(of: conversation.mode) { _, _ in scrollToBottom(proxy) }
            .onAppear { scrollToLatest(proxy, animated: false) }
        }
    }

    private var suggestionRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Suggestions")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)

            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    HermesHapticService.shared.play(.notification)
                    conversation.send(suggestion)
                } label: {
                    Text(suggestion)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// New text arriving is the only reason to move the view: if the wearer has
    /// scrolled up to read, don't yank them back down on every token.
    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        scrollToLatest(proxy)
    }
}
