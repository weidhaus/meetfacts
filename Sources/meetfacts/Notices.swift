import Foundation

/// Attribution required by the licences of what meetfacts is built from.
///
/// Apache-2.0 and CC-BY-4.0 both require attribution to reach the user, not
/// merely to sit in a repository — so this is reachable from the app, not just
/// from GitHub. Apache-2.0 also requires stating whether a component was
/// modified; none are, and it says so.
///
/// The models are downloaded at runtime rather than redistributed, which
/// removes most redistribution obligations but not the attribution.
enum Notices {
    static let text = """
        meetfacts

        Copyright © 2026 Justus-Constantin Weidhaus. All rights reserved.

        Recording other people

        Laws on recording conversations differ by country, state and
        situation, and in many places every participant must consent before
        they are recorded. meetfacts records whatever you point it at and keeps
        it on this Mac; it cannot know where you are or who is on the call.
        Complying with the law that applies to you — including telling the
        other people that you are recording, and asking them — is yours to
        do.

        Open source

        meetfacts uses the following components, unmodified. Their licences are
        reproduced in full at the links given.

        FluidAudio — Apache License 2.0
          https://github.com/FluidInference/FluidAudio

        Sparkle — MIT License
          Copyright © 2006-2013 Andy Matuschak, © 2009-2013 Elgato Systems
          GmbH, © 2011-2014 Kornel Lesiński, © 2015-2017 Mayur Pawashe and
          others. Includes ed25519 by Orson Peters (zlib licence).
          https://github.com/sparkle-project/Sparkle

        swift-argument-parser — Apache License 2.0
          https://github.com/apple/swift-argument-parser

        Speech and speaker models

        Downloaded from Hugging Face when first needed, and stored on this
        Mac. They are not redistributed with meetfacts.

        Parakeet TDT 0.6B v3 (Core ML) — CC BY 4.0
          NVIDIA, converted to Core ML by Fluid Inference.
          https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml

        Speaker diarization (Core ML) — CC BY 4.0
          Modified Core ML conversions of the pyannote Community-1 pipeline.
          Attribution: pyannote, WeSpeaker, BUT Speech@FIT, and Fluid
          Inference. https://creativecommons.org/licenses/by/4.0/
          https://huggingface.co/FluidInference/speaker-diarization-coreml

        Summarization models are supplied by your local oMLX installation and
        carry their own licences. oMLX itself is Apache-2.0, is not bundled
        here, and is not modified. https://github.com/jundot/omlx
        """

    /// Written beside the app's other files so it can be opened, quoted in a
    /// support mail, or read without launching anything.
    static func write(to directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("ACKNOWLEDGEMENTS.txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
