import Foundation

/// The environment Vitro was started with, read once. `ProcessInfo.processInfo.environment` builds a new dictionary
/// of every variable each time it is asked: the render paths' debugging switches (VITRO_…) cost about 0.4 ms a frame
/// that way (Instruments, 2026-12-04, the stack of five parts). Nothing in Vitro changes its environment later.
enum LaunchEnvironment {
    static let values = ProcessInfo.processInfo.environment
}
