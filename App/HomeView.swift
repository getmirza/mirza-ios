import MirzaCore
import SwiftUI
import UIKit

struct HomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController

    @AppStorage(AppSettings.cleanupKey) private var cleanup = CleanupMode.speed.rawValue
    @AppStorage(AppSettings.languagesKey) private var languages = LanguageChoice.both.rawValue
    @AppStorage(AppSettings.idleMinutesKey) private var idleMinutes = AppSettings.defaultIdleMinutes
    @State private var trial = ""
    @State private var copied: String?

    var body: some View {
        NavigationStack {
            Form {
                if model.showReturnHint, session.active {
                    Section {
                        Label("حالا به برنامهٔ قبلی برگردید و دوباره روی میکروفون بزنید", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.tint)
                    }
                }
                accountSection
                if model.account != nil {
                    sessionSection
                    subscriptionSection
                }
                settingsSection
                recentSection
                guideSection
            }
            .navigationTitle("صفحه‌کلید میرزا")
        }
    }

    // MARK: account

    private var accountSection: some View {
        Section("حساب") {
            if let account = model.account {
                LabeledContent("وارد شده‌اید", value: account)
                Button("خروج از حساب", role: .destructive) { model.signOut() }
            } else {
                Text("برای دیکته با حساب میرزا وارد شوید.")
                Button {
                    Task { await model.signIn() }
                } label: {
                    if model.signingIn {
                        ProgressView()
                    } else {
                        Text("ورود به حساب میرزا")
                    }
                }
                .disabled(model.signingIn)
            }
            if let error = model.signInError {
                Text(error).foregroundStyle(.red)
            }
        }
    }

    // MARK: session

    private var sessionSection: some View {
        Section {
            Toggle("دیکته روشن است", isOn: Binding(
                get: { session.active },
                set: { model.setSession(on: $0) }
            ))
            if session.phase != .idle {
                Label("در حال دیکته…", systemImage: "waveform")
            }
            if let message = session.message {
                Text(message).foregroundStyle(.secondary)
            }
        } header: {
            Text("دیکته")
        } footer: {
            Text("تا وقتی دیکته روشن است، کلید میکروفون صفحه‌کلید میرزا در هر برنامه‌ای کار می‌کند و میرزا در پشت صحنه آماده می‌ماند. فقط وقتی روی میکروفون می‌زنید صدایتان فرستاده می‌شود. اگر \(PersianText.persianDigits(String(idleMinutes))) دقیقه دیکته نکنید، خودش خاموش می‌شود.")
        }
    }

    private var subscriptionSection: some View {
        Section("اشتراک دیکتهٔ آنلاین") {
            Text(model.subscriptionLine ?? "در حال خواندن…")
        }
    }

    // MARK: settings

    private var settingsSection: some View {
        Section {
            Picker("مرتب‌سازی متن", selection: $cleanup) {
                ForEach(CleanupMode.allCases, id: \.rawValue) { mode in
                    Text(mode.titleFa).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            Picker("زبان گفتار", selection: $languages) {
                ForEach(LanguageChoice.allCases, id: \.rawValue) { choice in
                    Text(choice.title).tag(choice.rawValue)
                }
            }
            Picker("خاموش شدن خودکار", selection: $idleMinutes) {
                ForEach(AppSettings.idleMinuteChoices, id: \.self) { minutes in
                    Text("پس از \(PersianText.persianDigits(String(minutes))) دقیقه").tag(minutes)
                }
            }
        } header: {
            Text("تنظیمات")
        } footer: {
            Text("مرتب‌سازی متن، نگارش و جمله‌بندی را پس از دیکته درست می‌کند.")
        }
    }

    // MARK: recent writings

    private var recentSection: some View {
        Section {
            if model.recent.items.isEmpty {
                Text("هنوز چیزی دیکته نکرده‌اید.").foregroundStyle(.secondary)
            }
            ForEach(model.recent.items) { item in
                Button {
                    UIPasteboard.general.string = item.text
                    copied = item.id
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text).lineLimit(3).foregroundStyle(.primary)
                        Text(copied == item.id ? "کپی شد" : "برای کپی بزنید")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("نوشته‌های اخیر")
        } footer: {
            Text("ده نوشتهٔ آخر فقط روی همین گوشی نگه داشته می‌شود.")
        }
    }

    // MARK: guide

    private var guideSection: some View {
        Section {
            Text("۱. در تنظیمات آیفون به «عمومی › صفحه‌کلید › صفحه‌کلیدها › افزودن صفحه‌کلید جدید» بروید و «میرزا» را انتخاب کنید.")
            Text("۲. روی «میرزا» بزنید و «اجازهٔ دسترسی کامل» را روشن کنید. بدون آن، صفحه‌کلید نمی‌تواند با این برنامه حرف بزند.")
            Text("۳. در هر برنامه‌ای، با کلید کرهٔ زمین صفحه‌کلید میرزا را بیاورید و روی میکروفون بزنید. بار اول این برنامه باز می‌شود؛ به برنامهٔ قبلی برگردید و دوباره روی میکروفون بزنید.")
            Button("باز کردن تنظیمات") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            TextField("اینجا امتحان کنید", text: $trial, axis: .vertical)
                .lineLimit(2...5)
        } header: {
            Text("راه‌اندازی")
        }
    }
}
