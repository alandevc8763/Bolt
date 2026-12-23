import Foundation
// Bolt builds with swiftc instead of SwiftPM, so SwiftPM does not synthesise this accessor.
extension Bundle { static var module: Bundle { .main } }
