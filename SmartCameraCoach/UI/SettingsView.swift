import SwiftUI

/// Settings screen (spec section 4).
struct SettingsView: View {
    @ObservedObject var camera: CameraManager
    @Environment(\.dismiss) private var dismiss

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("rawOn") private var rawOn = false
    @AppStorage("tipDetail") private var tipDetail = "beginner"
    @AppStorage("language") private var language = "en"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(tr("Auto-apply suggestions", "تطبيق الاقتراحات تلقائيا"), isOn: $autoApply)
                    Toggle(tr("Rule-of-thirds grid", "شبكة الأثلاث"), isOn: $showGrid)
                    Toggle(tr("Save RAW with each photo", "حفظ RAW مع كل صورة"), isOn: $rawOn)
                        .disabled(!camera.rawSupported)
                    if !camera.rawSupported {
                        Text(tr("RAW is not available on this camera.", "RAW غير متوفر في هذي الكاميرا."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker(tr("Tip detail", "مستوى التفاصيل"), selection: $tipDetail) {
                        Text(tr("Beginner", "مبتدئ")).tag("beginner")
                        Text(tr("Advanced", "متقدم")).tag("advanced")
                    }
                    Picker(tr("Language", "اللغة"), selection: $language) {
                        Text("English").tag("en")
                        Text("العربية").tag("ar")
                    }
                }
            }
            .navigationTitle(tr("Settings", "الإعدادات"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done", "تم")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
