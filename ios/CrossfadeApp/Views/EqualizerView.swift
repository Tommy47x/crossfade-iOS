import SwiftUI

struct EqualizerSheetView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var eq = EQEngine.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                Form {
                    Section {
                        Toggle("Enable 5-Band Equalizer", isOn: $eq.isEnabled)
                    } footer: {
                        Text("Applies real-time Accelerate biquad filters to downloaded and progressive audio streams.")
                    }

                    Section("Presets") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(EQPreset.allCases) { preset in
                                    let selected = (eq.preset == preset)
                                    Button {
                                        eq.applyPreset(preset)
                                    } label: {
                                        Text(preset.rawValue)
                                            .font(.system(size: 13, weight: .semibold))
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(
                                                selected
                                                    ? AnyShapeStyle(library.accent.primary)
                                                    : AnyShapeStyle(Color.white.opacity(0.08))
                                            )
                                            .foregroundColor(selected ? .black : .white)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }

                    Section("Frequency Bands") {
                        ForEach(0..<EQEngine.bandCount, id: \.self) { idx in
                            let gain = idx < eq.gains.count ? eq.gains[idx] : 0.0
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(EQEngine.bandLabels[idx])
                                        .font(.system(size: 14, weight: .semibold))
                                    Spacer()
                                    Text(formatDb(gain))
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .foregroundColor(abs(gain) < 0.05 ? CrossfadeTheme.textSecondary : library.accent.primary)
                                }
                                Slider(
                                    value: Binding(
                                        get: { idx < eq.gains.count ? eq.gains[idx] : 0.0 },
                                        set: { eq.setBand(idx, gainDb: $0) }
                                    ),
                                    in: -12...12,
                                    step: 0.5
                                )
                                .tint(library.accent.primary)
                                .disabled(!eq.isEnabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section {
                        Button("Reset to Flat") {
                            eq.resetToFlat()
                        }
                        .foregroundColor(library.accent.primary)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func formatDb(_ val: Double) -> String {
        if abs(val) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", val)
    }
}
