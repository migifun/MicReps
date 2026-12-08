import SwiftUI

/// つなげる録音を選ぶ。録った日時の順につなげる。
struct MergeSheet: View {
    let model: AppModel
    let recordings: [Recording]
    let initial: Recording
    @State private var chosen: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss

    /// 一覧に出ていて、保存が終わっているもの。古い順。
    private var candidates: [Recording] {
        let hidden = Recording.hiddenIDs(in: recordings)
        return recordings
            .filter { $0.trashedAt == nil && $0.state == .ready && !hidden.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var ordered: [Recording] { candidates.filter { chosen.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("録音をつなげる").font(.headline)
            Text("録った日時の順に、\(Int(AudioMerger.gap))秒の間を挟んでつなげ、新しい録音を作ります。元の録音は消さずに残し、つなぎを解除すると一覧に戻ります。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(candidates) { recording in
                Toggle(isOn: binding(recording.id)) {
                    HStack {
                        if let index = ordered.firstIndex(where: { $0.id == recording.id }) {
                            Text("\(index + 1)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                        } else {
                            Spacer().frame(width: 18)
                        }
                        if recording.isMerged { Image(systemName: "link").foregroundStyle(.secondary) }
                        Text(recording.title).lineLimit(1)
                        Spacer()
                        Text(recording.createdAt, format: .dateTime.month().day().hour().minute())
                            .foregroundStyle(.secondary)
                        Text(TimeText.short(recording.duration))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .frame(minHeight: 240)
            HStack {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("つなげる") {
                    model.merge(ordered)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ordered.count < 2)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { chosen = [initial.id] }
    }

    private var summary: String {
        let pieces = ordered
        guard pieces.count >= 2 else { return "2つ以上選んでください" }
        let total = pieces.reduce(0) { $0 + $1.duration } + AudioMerger.gap * Double(pieces.count - 1)
        return "\(pieces.count)つ・合わせて\(TimeText.short(total))"
    }

    private func binding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { chosen.contains(id) },
            set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } }
        )
    }
}
