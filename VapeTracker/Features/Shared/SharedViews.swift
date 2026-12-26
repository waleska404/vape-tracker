import SwiftUI

extension View {
    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }
}

/// Marks screens whose data is not real.
struct DemoLabel: View {
    let profile: DeviceProfile

    var body: some View {
        if profile.source == .demo {
            Label("Demo with invented data", systemImage: "testtube.2")
        }
    }
}

/// Who a puff belongs to, never by color alone.
struct UserLabel: View {
    let userMode: UserMode

    var body: some View {
        // Not a Label: inside a list, it would leave a wide gap after the icon.
        HStack(spacing: 6) {
            Image(systemName: userMode == .personal ? "person.fill" : "person.2.fill")
                .foregroundStyle(userMode.color)
                .accessibilityHidden(true)
            Text(userMode.name)
        }
    }
}

struct PeriodPicker: View {
    @Binding var period: UsagePeriod

    var body: some View {
        Picker("Period", selection: $period) {
            Text("Today").tag(UsagePeriod.today)
            Text("7 days").tag(UsagePeriod.last7Days)
            Text("30 days").tag(UsagePeriod.last30Days)
            Text("All").tag(UsagePeriod.all)
        }
    }
}

struct UserPicker: View {
    @Binding var filter: UserFilter

    var body: some View {
        Picker("User", selection: $filter) {
            Text("Personal").tag(UserFilter.personal)
            Text("Guests").tag(UserFilter.guest)
            Text("Both").tag(UserFilter.both)
        }
    }
}

struct DateQualityPicker: View {
    @Binding var quality: TimeQuality?

    var body: some View {
        Picker("Date", selection: $quality) {
            Text("Any").tag(TimeQuality?.none)
            Text("Recorded").tag(TimeQuality?.some(.synced))
            Text("Estimated").tag(TimeQuality?.some(.backfilled))
            Text("No date").tag(TimeQuality?.some(.unknown))
        }
    }
}

enum DurationText {
    /// Hours, minutes and whole seconds.
    static func long(_ milliseconds: Int64) -> String {
        Duration.milliseconds(milliseconds)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    /// Seconds with one decimal.
    static func seconds(_ milliseconds: Double) -> String {
        Duration.milliseconds(milliseconds)
            .formatted(.units(allowed: [.seconds], width: .abbreviated, fractionalPart: .show(length: 1)))
    }

    static func seconds(_ milliseconds: Int64) -> String { seconds(Double(milliseconds)) }
}

/// The gap that separates sessions in the app. It never changes the accessory.
enum SessionGapSetting: Int, CaseIterable {
    static let key = "sessionGapMinutes"

    /// Whatever the accessory uses.
    case accessory = 0
    case oneMinute = 1
    case twoMinutes = 2
    case fiveMinutes = 5
    case tenMinutes = 10
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60

    var overrideMs: Int64? {
        self == .accessory ? nil : Int64(rawValue) * 60_000
    }
}
