import FluidAudio

/// The switch that keeps FluidAudio off the network.
///
/// Every FluidAudio model loader ends in `ModelHub.loadModels`, which
/// downloads from Hugging Face whenever a file is missing, and deletes the
/// folder and downloads it again whenever one fails to load. `offlineMode`
/// turns both into thrown errors. Meetfacts loads only what the person
/// imported (LocalModels.swift) and checks it before asking FluidAudio for
/// anything, so this is the second lock rather than the first — it is what
/// holds if a loader is ever reached with files it does not like.
///
/// Called when the process starts and again immediately before each load.
/// There is deliberately no way to turn it back off.
enum ModelFetch {
    static func forbid() {
        ModelHub.offlineMode = true
    }

    static var isForbidden: Bool { ModelHub.offlineMode }
}
