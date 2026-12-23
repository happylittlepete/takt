import Foundation

/// What you typed outside the log. It says as much about you as an entry does, so it
/// lives in the encrypted database and not in the app's settings file.
struct PrivateSettings: Codable, Sendable, Equatable {
    static let storageID = UUID(uuidString: "00000000-0000-0000-0000-000000005E77")!

    /// What usually starts the day, logged together with one click.
    var usualStarters: [StarterPreset] = []
    /// Free text printed on page 1 of the report.
    var reportQuestions = ""

    /// Keys used by versions that kept these in the settings file.
    private static let formerKeys = ["usualStarters", "reportQuestions", "lastPreparation", "lastDoseMg"]

    /// Reads the settings; moves them out of the settings file the first time.
    static func load(from database: Database, movingFrom defaults: UserDefaults) throws -> PrivateSettings {
        if let stored = try database.fetch(PrivateSettings.self, from: .setting, since: .distantPast).last {
            return stored
        }
        let former = PrivateSettings(former: defaults)
        // Gone from the settings file only once they are safely stored.
        if try database.insert(former, id: storageID, time: Date(), into: .setting) { removeFormer(from: defaults) }
        return former
    }

    func save(to database: Database) throws {
        try database.upsert(self, id: Self.storageID, time: Date(), into: .setting)
    }

    static func removeFormer(from defaults: UserDefaults) {
        for key in formerKeys { defaults.removeObject(forKey: key) }
    }
}

private extension PrivateSettings {
    init(former d: UserDefaults) {
        reportQuestions = d.string(forKey: "reportQuestions") ?? ""
        if let data = d.data(forKey: "usualStarters") {
            usualStarters = (try? JSONDecoder().decode([StarterPreset].self, from: data)) ?? []
        } else if let name = d.string(forKey: "lastPreparation"), !name.isEmpty {
            // The earliest versions remembered a single entry.
            usualStarters = [StarterPreset(name: name, amount: d.object(forKey: "lastDoseMg") as? Double ?? 0)]
        }
    }
}
