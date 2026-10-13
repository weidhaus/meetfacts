import Foundation

/// The step-by-step that `meetfacts models guide` prints, and that
/// docs/local-models.md says at more length.
///
/// Built from `LocalModel` rather than typed out, so the revision in the
/// download command is always the revision `import` checks against.
enum LocalModelGuide {
    /// The command that downloads exactly the files `import` copies, at the
    /// pinned revision, as real files in a folder of their own.
    ///
    /// `--include` is given once per pattern. Several patterns after a
    /// single flag did not all take effect when this was tried (hf 2.2.0):
    /// one model came back missing with no error.
    static func downloadCommand(for model: LocalModel) -> String {
        let patterns = model.bundles.map { "\"\($0)/*\"" } + [model.parameters] + model.attribution
        var lines = ["hf download \(model.repository)", "--revision \(model.pin.revision)"]
        lines += patterns.map { "--include \($0)" }
        lines.append("--local-dir ~/Downloads/\(model.folder)")
        return lines.joined(separator: " \\\n      ")
    }

    private static func block(for model: LocalModel) -> String {
        """
            \(downloadCommand(for: model))
            meetfacts models import ~/Downloads/\(model.folder)
        """
    }

    static var text: String {
        """
        Meetfacts speech models — setting them up yourself

        Meetfacts transcribes on this Mac with Core ML models. It does not
        include them and it does not download them. You download them once,
        yourself, and import them; from then on Meetfacts reads its own copy
        and transcribes with no network at all.

        Downloading and loading are two different things. The download below
        is yours: your Mac asks Hugging Face for the files, and Hugging Face
        sees that request as it sees any other, under its own terms and
        privacy policy. Loading is what Meetfacts does afterwards, from disk.

        1. Decide what you need

           Speech, required — one of:
             \(LocalModel.parakeetV3.repository)   CC BY 4.0, \(LocalModel.parakeetV3.approximateSize)
               25 European languages. The default.
             \(LocalModel.parakeetV2.repository)   CC BY 4.0, \(LocalModel.parakeetV2.approximateSize)
               English only. Used when the config says "engine": "parakeet-v2".
           Speakers, optional:
             \(LocalModel.diarization.repository)   CC BY 4.0 for the files used, \(LocalModel.diarization.approximateSize)
               Labels the other side of a call as them 1, them 2, … Without
               it every remote voice is "them".

           Read each licence on its page at https://huggingface.co/<name>
           before you download. Attribution is under Settings › Acknowledgements
           in Meetfacts.

        2. Download and import the speech model

           With the Hugging Face CLI (https://huggingface.co/docs/huggingface_hub/guides/cli):

        \(block(for: .parakeetV3))

           `--revision` is the exact revision this version of Meetfacts
           recognises. `--local-dir` matters: without it the folder holds
           links into a cache, and Meetfacts copies real files only.

        3. Download and import the speaker models (optional)

        \(block(for: .diarization))

        4. Check the folder if an import is refused

           A speech download looks like this, and nothing else is needed:

             \(LocalModel.parakeetV3.folder)/
               Preprocessor.mlmodelc/   coremldata.bin  model.mil  weights/weight.bin
               Encoder.mlmodelc/        (the same three)
               Decoder.mlmodelc/        (the same three)
               JointDecisionv3.mlmodelc/ (the same three)
               parakeet_vocab.json

           Nothing needs unpacking or converting: these are compiled Core ML
           models already. `import` copies those files and nothing else,
           checks each against the pinned revision, and refuses the folder
           whole if one is missing, empty, a link, or different.

        5. Confirm

             meetfacts models status
             meetfacts doctor

        6. Prove it works with the network off

           Turn Wi-Fi off, then:

             meetfacts models check

           It speaks a sentence with the macOS voice, transcribes it, and
           runs the speaker models over it. No recording of yours is used.

        7. Reopen Meetfacts

           Recordings made while the models were missing were kept. They are
           transcribed the next time Meetfacts starts.

        If something is refused

           "not installed"        Nothing has been imported. Steps 2 and 3.
           "incomplete"           The download stopped early. Run it
                                  again, then import again.
           "a link or not a plain file"
                                  Downloaded without --local-dir. Step 2.
           "not the files of … at revision …"
                                  A damaged download or a different revision.
                                  Delete the folder and download again.
           "changed since they were imported" / "would not load"
                                  The installed copy was altered or damaged.
                                  `meetfacts models verify`, then import again.

           Meetfacts never repairs any of these by downloading. To remove a
           model, delete its folder in
           ~/Library/Application Support/Meetfacts/Models.

        Summaries are a separate thing

           oMLX (https://github.com/jundot/omlx) can write the summary of a
           transcript. It does not transcribe and it does not label speakers:
           the models above do that whether or not oMLX is installed.

           Install oMLX, add a text model in its dashboard, then:

             meetfacts summarize --models          # what oMLX is serving
             meetfacts summarize --model <name>    # choose one
             meetfacts summarize                   # summarize the last session

           On this Mac, oMLX is reached over loopback and nothing leaves it.
           If you point `omlx_host` at another machine, the transcript text,
           the meeting title and the attendees' names are sent to that
           machine. Meetfacts uses HTTPS for any address that is not this
           Mac, and sends nothing over plain http:// to another machine
           until you allow that one address in Settings › Model.
        """
    }
}
