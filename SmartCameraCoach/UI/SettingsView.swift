import SwiftUI

/// Settings screen (spec section 4). Camera controls live in the controls grid.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage("autoApply") private var autoApply = false
    @AppStorage("showGuide") private var showGuide = true
    @AppStorage("tipDetail") private var tipDetail = "beginner"
    @AppStorage("language") private var language = "en"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(tr("Framing guide (yellow frame)", "دليل الزاوية (الإطار الأصفر)"), isOn: $showGuide)
                    Toggle(tr("Auto-apply suggested settings", "تطبيق الإعدادات المقترحة تلقائيا"), isOn: $autoApply)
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
