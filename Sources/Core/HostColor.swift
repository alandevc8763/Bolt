import Foundation

/// Marks a host or group, so that production is not mistaken for a test machine.
enum HostColor: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, teal, blue, purple, pink
    var id: String { rawValue }

    var label: String {
        switch self {
        case .red: return L("Red", "紅色")
        case .orange: return L("Orange", "橘色")
        case .yellow: return L("Yellow", "黃色")
        case .green: return L("Green", "綠色")
        case .teal: return L("Teal", "青色")
        case .blue: return L("Blue", "藍色")
        case .purple: return L("Purple", "紫色")
        case .pink: return L("Pink", "粉紅色")
        }
    }

    /// 0xRRGGBB
    var rgb: UInt32 {
        switch self {
        case .red: return 0xE5484D
        case .orange: return 0xF08C2E
        case .yellow: return 0xE2B714
        case .green: return 0x3FA45B
        case .teal: return 0x1FA7A0
        case .blue: return 0x3B82F6
        case .purple: return 0x8B5CF6
        case .pink: return 0xE05599
        }
    }

    /// A terminal background that hints at the color and keeps text readable.
    func tint(_ background: UInt32) -> UInt32 {
        [16, 8, 0].reduce(UInt32(0)) { out, shift in
            let a = Double(background >> UInt32(shift) & 255), b = Double(rgb >> UInt32(shift) & 255)
            return out | UInt32((a * 0.86 + b * 0.14).rounded()) << UInt32(shift)
        }
    }
}
