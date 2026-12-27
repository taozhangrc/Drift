/// Keep the existing integer values in Library.json. Unknown values must
/// leave display sleep under system control.
enum LockDisplayTime: Int, CaseIterable, Sendable {
    case system = 0, fiveMinutes = 5, fifteenMinutes = 15, acPower = -1

    init(minutes: Int?) {
        self = minutes.flatMap(Self.init(rawValue:)) ?? .system
    }

    /// No assertion for system timing. AC mode releases on power changes.
    var timeout: Double? {
        switch self {
        case .system: nil
        case .acPower: 0
        case .fiveMinutes, .fifteenMinutes: Double(rawValue * 60)
        }
    }
}

struct DesktopPlan: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case system, perVideo, fixed }
    var mode = Mode.system
    var images = [String: String]()
    var fixed: String?

    var names: Set<String> { Set(images.values).union([fixed].compactMap { $0 }) }
    func image(for activeID: String?) -> String? {
        // Never cover an unrelated desktop when the user switches away from Aerials.
        guard let activeID else { return nil }
        switch mode {
        case .system: return nil
        case .fixed: return fixed
        case .perVideo: return images[activeID]
        }
    }

    mutating func assign(_ name: String?, to id: String?) {
        if let id {
            images[id] = name
            if name != nil { mode = .perVideo }
            else if mode == .perVideo && images.isEmpty { mode = .system }
        } else {
            fixed = name
            if name != nil { mode = .fixed }
            else if mode == .fixed { mode = .system }
        }
    }
}
