import Foundation

/// What this Mac can reasonably be asked to do.
enum Hardware {
    /// Installed memory, in gigabytes.
    static var ramGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    }

    /// Short description for the menu, e.g. "36 GB".
    static var ramLabel: String {
        String(format: "%.0f GB", ramGB)
    }
}
