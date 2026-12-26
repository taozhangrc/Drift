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
