import ContextGuardCore
import SwiftUI

/// The question: "Context at 302k … Compact this session?" with Turn Off, Wait, Compact. A Codex
/// session's sizes are shares of its window first: "Context at 62% (160k)".
struct QuestionView: View {
    let model: AppModel
    let sessionID: String

    var body: some View {
        if let info = model.session(sessionID) {
            content(info)
        }
    }

    private func content(_ info: SessionInfo) -> some View {
        let progress = model.progress(info)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                AppBadge(size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.questionHeading)
                        .font(Theme.font(14, .bold))
                        .foregroundStyle(Theme.heading)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        ToolMarkView(host: info.host)
                        Text(info.title)
                            .font(Theme.font(13))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Theme.text)
                    let subtitle = info.toolSubtitle
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Theme.font(12))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                // Hiding a question that's about to compact by itself would hide that. Once you've
                // answered, the popup only shows how it's going, and ✕ closes it early.
                if progress != .question {
                    CloseButton(help: Words.Popup.closeProgressHelp) { model.hideQuestion(sessionID) }
                } else if info.autoYesDeadline(model.config, now: Date()) == nil {
                    CloseButton(help: Words.Popup.hideHelp) { model.hideQuestion(sessionID) }
                }
            }
            if progress == .question {
                question(info)
            } else {
                status(progress, info)
            }
        }
        .panelCard()
    }

    @ViewBuilder
    private func question(_ info: SessionInfo) -> some View {
        let deferral = info.deferral(model.config)
        VStack(alignment: .leading, spacing: 6) {
            Text(info.questionText)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .help(model.config.message)
            if let deadline = info.autoYesDeadline(model.config, now: Date()) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 6) {
                        Image(systemName: "timer")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .accessibilityHidden(true)
                        Text(info.countdownText(deadline: deadline, now: context.date))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .font(Theme.font(12))
        HStack(spacing: 8) {
            Button(Words.Popup.turnOff) { model.turnOffFromPopup() }
                .buttonStyle(BrandButtonStyle(kind: .ghost))
                .help(Words.Popup.turnOffHelp)
            Spacer(minLength: 0)
            Button(info.label(for: deferral)) { model.answer(sessionID, deferral.action, from: .popup) }
                .buttonStyle(BrandButtonStyle(kind: .secondary))
                .help(info.help(for: deferral))
            Button(Words.Popup.compact) { model.answer(sessionID, .yes, from: .popup) }
                .buttonStyle(BrandButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .help(Words.Popup.compactHelp(model.config.message))
        }
    }

    private func status(_ progress: QuestionProgress, _ info: SessionInfo) -> some View {
        HStack(spacing: 8) {
            // One fixed slot, so the text stays put as the spinner turns into a check.
            Group {
                switch progress.mark {
                case .working:
                    Spinner()
                case .icon(let symbol, let tone):
                    Image(systemName: symbol.systemName).foregroundStyle(Theme.color(tone))
                case .none:
                    EmptyView()
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 18, height: 18)
            Text(progress.text(info))
                .foregroundStyle(Theme.text)
        }
        .font(Theme.font(12))
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
    }
}

/// A short message that closes by itself: an automatic send, a compaction, turning off.
struct NoticeView: View {
    let notice: NoticeContent
    var close: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppBadge(size: 38, symbol: notice.symbol.systemName, color: Theme.color(notice.tone))
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(Theme.font(14, .bold))
                    .foregroundStyle(Theme.heading)
                // About a session: its tool's mark, then its title.
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let tool = notice.tool { ToolMarkView(host: tool) }
                    Text(notice.detail)
                        .font(Theme.font(13))
                        .lineLimit(2)
                }
                .foregroundStyle(Theme.text)
                if !notice.caption.isEmpty {
                    Text(notice.macCaption)
                        .font(Theme.font(12))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(notice.captionWraps ? 3 : 1)
                        .truncationMode(notice.captionWraps ? .tail : .middle)
                        .fixedSize(horizontal: false, vertical: notice.captionWraps)
                }
            }
            Spacer(minLength: 0)
            CloseButton(help: Words.Popup.close, action: close)
        }
        .panelCard()
    }
}

extension View {
    /// The popups' and notices' card: an overlay panel, a flat fill with a 1 px edge. The
    /// window draws the one shadow overlays get.
    func panelCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.panel)
        return padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(width: PanelController.width, alignment: .leading)
            .background(Theme.panel, in: shape)
            .overlay(shape.strokeBorder(Theme.borderStrong, lineWidth: 1))
            .tint(Theme.primary)
    }
}

/// The app's icon in miniature: the gauge on the brand's tile, or a notice's symbol in its tone.
struct AppBadge: View {
    var size: CGFloat
    var symbol = "gauge.with.needle.fill"
    var color: Color = Theme.planet

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        shape
            .fill(Theme.bg)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
    }
}

/// A lavender arc that turns: the system spinner on macOS is gray whatever its tint.
struct Spinner: View {
    var size: CGFloat = 14
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityLabel("Working")
    }
}

struct CloseButton: View {
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovering ? Theme.heading : Theme.muted)
                .frame(width: 22, height: 22)
                .background(hovering ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.badge))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("Close")
    }
}
