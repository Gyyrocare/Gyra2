import AppIntents

/// Phrases Siri (appli uniquement ; l’extension widgets réutilise les mêmes intents).
struct GyraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleLightIntent(), phrases: ["Phare \(.applicationName)", "Koplamp \(.applicationName)", "Headlight \(.applicationName)"],
                    shortTitle: "Phare", systemImageName: "headlight.high.beam.fill")
        AppShortcut(intent: BatteryIntent(), phrases: ["Batterie de ma roue \(.applicationName)", "Batterij \(.applicationName)", "Wheel battery \(.applicationName)"],
                    shortTitle: "Batterie", systemImageName: "battery.75percent")
        AppShortcut(intent: ReportHazardIntent(), phrases: ["Signale un danger \(.applicationName)", "Meld een gevaar \(.applicationName)", "Report a hazard \(.applicationName)"],
                    shortTitle: "Danger", systemImageName: "exclamationmark.triangle.fill")
        AppShortcut(intent: PanicIntent(), phrases: ["Alerte panique \(.applicationName)", "Paniekalarm \(.applicationName)", "Panic alert \(.applicationName)"],
                    shortTitle: "Panique", systemImageName: "light.beacon.max.fill")
        AppShortcut(intent: LimitStatusIntent(), phrases: ["État du bridage \(.applicationName)", "Status begrenzing \(.applicationName)", "Limit status \(.applicationName)"],
                    shortTitle: "Bridage", systemImageName: "lock.fill")
        AppShortcut(intent: IntercomIntent(), phrases: ["Intercom \(.applicationName)", "Intercom met \(.applicationName)", "Group intercom \(.applicationName)"],
                    shortTitle: "Intercom", systemImageName: "waveform")
    }
}
