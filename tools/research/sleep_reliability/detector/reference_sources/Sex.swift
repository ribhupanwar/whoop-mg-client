enum Sex: String, Codable, Equatable, CaseIterable, Identifiable {
    case male, female, unspecified

    var id: String { rawValue }

    var label: String {
        switch self {
        case .female: return "Female"
        case .male: return "Male"
        case .unspecified: return "Not set"
        }
    }
}
