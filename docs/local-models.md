# Setting up the speech models

Meetfacts transcribes on your Mac with Core ML models. It **does not include
them, and downloads them only when you ask it to**. You install them once. From
then on Meetfacts reads its own copy and transcribes with no network at all.

## The easy way: in the app

Settings › Models lists each model, whether it is installed, and its licence.
**Download** fetches exactly the files of the revision this version of
Meetfacts recognises, from Hugging Face, checks every one against the hashes
built into the app, and installs them — the same checks and copy as `import`
below. Nothing is downloaded until you press it, and nothing is ever downloaded
to repair or replace a model on its own. The same pane imports a folder you
downloaded yourself, verifies what is installed, removes a model, and runs the
offline test. While the speech model is missing, the menu bar offers *Set Up…*
to get there.

In Terminal, `meetfacts models download` does the same as the button.

The rest of this page is the manual route, for when you would rather fetch the
files yourself. `meetfacts models guide` prints a shorter version of it, with
the same commands.

## Downloading is not loading

Two different things happen.

- **Downloading** fetches the files from Hugging Face — by Meetfacts when you
  press Download, or by you with the steps below. Either way your Mac makes the
  request, and Hugging Face sees it as it sees any other download — your IP
  address, the time, what was asked for — under its own terms and privacy
  policy. Large files are sent from Hugging Face's download servers on another
  host. Nothing about you, your recordings or your transcripts is part of the
  request. Doing it yourself means you choose the tool, when and from where;
  either way the request is made to a company based in the United States.
- **Loading** is what Meetfacts does afterwards: it reads the copy it made at
  install, from your disk. No request is made for it, by Meetfacts or by the
  library it uses to run the models.

## What you need

| | Repository | Licence | Size | |
|---|---|---|---|---|
| Speech (required) | `FluidInference/parakeet-tdt-0.6b-v3-coreml` | CC BY 4.0 | ~480 MB | 25 European languages. The default. |
| Speech, English only | `FluidInference/parakeet-tdt-0.6b-v2-coreml` | CC BY 4.0 | ~465 MB | Instead of v3, with `"transcription": { "engine": "parakeet-v2" }` in the config. |
| Speech, quality | `FluidInference/cohere-transcribe-2.0-nano-coreml`, folder `f16` | Apache 2.0 | ~943 MB | 14 languages, slower and more accurate. Instead of v3, with `"engine": "cohere-nano"`, or Quality in Settings › Models. The live transcript still comes from Parakeet v3 when it is installed. |
| Speakers (optional) | `FluidInference/speaker-diarization-coreml` | CC BY 4.0 for the files used | ~22 MB | Labels the far side of a call as `them 1`, `them 2`, … Without it every remote voice is `them`. |

Each repository page (`https://huggingface.co/<repository>`) carries its
licence; read it before you download. Parakeet is NVIDIA's model and Cohere
Transcribe 2.0 Nano is Cohere Labs'; the speaker
models derive from pyannote's Community-1 pipeline, WeSpeaker and BUT
Speech@FIT; all were converted to Core ML by Fluid Inference. The speaker
repository is mixed: its `NOTICE.md` says which files CC BY 4.0 covers, and the
five Meetfacts uses are among them. [MODELS.md](../MODELS.md) has the detail,
and Settings › Acknowledgements in the app has the attribution.

These are the only models Meetfacts supports, at the revisions in the commands
below.

## Step 1 — Download

With the [Hugging Face CLI](https://huggingface.co/docs/huggingface_hub/guides/cli)
(`hf`):

```sh
hf download FluidInference/parakeet-tdt-0.6b-v3-coreml \
  --revision 7dd20fe6b1797d35f5e3307e8b1732d9a178edfe \
  --include "Preprocessor.mlmodelc/*" \
  --include "Encoder.mlmodelc/*" \
  --include "Decoder.mlmodelc/*" \
  --include "JointDecisionv3.mlmodelc/*" \
  --include parakeet_vocab.json \
  --include README.md \
  --local-dir ~/Downloads/parakeet-tdt-0.6b-v3
```

and, if you want speaker labels:

```sh
hf download FluidInference/speaker-diarization-coreml \
  --revision 7eab74f3463c736418d0eb10296261ae581146c9 \
  --include "Segmentation.mlmodelc/*" \
  --include "FBank.mlmodelc/*" \
  --include "Embedding.mlmodelc/*" \
  --include "PldaRho.mlmodelc/*" \
  --include plda-parameters.json \
  --include LICENSE \
  --include NOTICE.md \
  --include README.md \
  --local-dir ~/Downloads/speaker-diarization
```

For the English-only v2 model, `meetfacts models guide` does not print a
command; it is the first one above with the repository
`FluidInference/parakeet-tdt-0.6b-v2-coreml`, the revision
`ee09c569f73759e6d44c9bd16766f477b2b36d39`, and `JointDecision.mlmodelc`
in place of `JointDecisionv3.mlmodelc`. `meetfacts models guide` prints the
command for Cohere 2 Nano, whose files are in the `f16` folder of its
repository: import that folder.

Three things in those commands matter:

- **`--revision`** names one exact, unchangeable revision of the repository.
  It is the revision this version of Meetfacts recognises.
- **`--local-dir`** puts the real files in the folder. Without it, the CLI
  leaves links into a cache, and Meetfacts refuses links.
- **One `--include` per pattern.** Several patterns after a single `--include`
  did not all take effect when this was tested with `hf` 2.2.0 — one model was
  skipped without an error.

You do not need the CLI. Any way of getting those files at that revision works
— `git clone` with Git LFS and `git checkout <revision>`, or the repository's
"Files and versions" page in a browser — as long as the folder ends up with the
layout below.

## Step 2 — Check the layout

Nothing needs unpacking, converting or compiling: these are compiled Core ML
models already, and Meetfacts runs no script from the download. A speech folder
needs exactly this:

```
parakeet-tdt-0.6b-v3-coreml/
  Preprocessor.mlmodelc/     coremldata.bin   model.mil   weights/weight.bin
  Encoder.mlmodelc/          coremldata.bin   model.mil   weights/weight.bin
  Decoder.mlmodelc/          coremldata.bin   model.mil   weights/weight.bin
  JointDecisionv3.mlmodelc/  coremldata.bin   model.mil   weights/weight.bin
  parakeet_vocab.json
```

and a speaker folder this:

```
speaker-diarization-coreml/
  Segmentation.mlmodelc/     coremldata.bin   model.mil   weights/weight.bin
  FBank.mlmodelc/            coremldata.bin   model.mil   weights/weight.bin
  Embedding.mlmodelc/        coremldata.bin   model.mil   weights/weight.bin
  PldaRho.mlmodelc/          coremldata.bin   model.mil   weights/weight.bin
  plda-parameters.json
  LICENSE   NOTICE.md
```

Each `.mlmodelc` also has a `metadata.json` and an `analytics/coremldata.bin`;
they are copied when present. Anything else in the folder is ignored.

## Step 3 — Import

```sh
meetfacts models import ~/Downloads/parakeet-tdt-0.6b-v3
meetfacts models import ~/Downloads/speaker-diarization
```

`import` works out which model a folder holds, then:

1. checks that every required file is there, is a plain file rather than a
   link, and is not empty;
2. copies those files — and only those files — into
   `~/Library/Application Support/Meetfacts/Models`, computing each one's
   SHA-256 as it goes;
3. checks that the vocabulary or PLDA file is what that model needs (this is
   also what tells a v2 folder from a v3 one);
4. compares every SHA-256 with the value that file has at the revision above;
5. only then puts the copy in place, with a receipt beside it
   (`meetfacts-import.json`) listing each file's size and hash.

If any step fails, nothing is installed and a model you already had stays as
it was. You can delete the downloaded folder afterwards.

**What the comparison in step 4 does and does not tell you.** A match means the
files are byte-for-byte that revision of that repository. It does not mean the
revision is trustworthy — nobody independent signs these repositories, and
Meetfacts does not pretend to. If you have a reason to use different files,
`--allow-unpinned` imports a folder that passes steps 1–3 but matches no
revision Meetfacts recognises; it is recorded as unpinned and
`meetfacts models status` says so.

## Step 4 — Confirm it is ready

```sh
meetfacts models status
meetfacts doctor
```

`status` lists each model with the revision it matched and when it was
imported. `doctor` reports `transcription: ok` and `diarization: ok`.

## Step 5 — Transcribe a synthetic clip with the network off

Turn Wi-Fi off (and unplug Ethernet), then:

```sh
meetfacts models check
```

It has macOS speak one sentence into a temporary file, transcribes that file
with the speech model, runs the speaker models over it, and prints the result:

```
✓ parakeet-v3 loaded from disk and transcribed the clip:
    Meetfacts transcribes this sentence on this Mac, without the network.
✓ diarization loaded from disk and found 1 speaker(s) in the clip
```

No recording of yours is involved. To use a clip of your own instead:
`say -o ~/Desktop/clip.aiff "Any sentence."` and
`meetfacts models check --audio ~/Desktop/clip.aiff`.

## Step 6 — Reopen Meetfacts

Recordings made while the models were missing were kept, untranscribed. They
are transcribed the next time Meetfacts starts — quit it from the menu bar and
open it again.

## When something is refused

Meetfacts never repairs any of these by downloading something. Each one stops,
says why, and leaves your recordings where they are.

| Message | What it means | What to do |
|---|---|---|
| `… are not installed` | Nothing has been installed for that model. A folder placed in the models directory by hand does not count: only Download or `import` installs. | Settings › Models › Download, or steps 1 and 3. |
| `… are incomplete. Missing: …` | The download stopped early; the files named are not there. | Run the download again, then import again. |
| `… is a link or not a plain file` | Downloaded without `--local-dir`, or the folder contains symlinks. | Download again with `--local-dir`. |
| `… is empty — an interrupted download` | A file of zero bytes. | Download again. |
| `… cannot be used: it is not JSON` | Something else was saved under that name — usually an error page. | Download again. |
| `… it is the v2 vocabulary, so this is not parakeet-v3` | The folder mixes v2 and v3 files. | Download one repository into an empty folder. |
| `these are not the files of … at revision …` | A damaged download, or a different revision. | Delete the folder and download again with `--revision`. |
| `… have changed since they were imported` | The installed copy was altered, truncated or partly deleted. | Verify in Settings › Models (or `meetfacts models verify`), then download or import again. |
| `could not download … from Hugging Face` | The connection failed, Hugging Face refused a file, or a file arrived different from the pinned revision. | Try Download again. A model you already had is still in place. |
| `… were imported as revision …, and this version of Meetfacts loads revision …` | The app was updated to a newer model revision. | Download the revision `meetfacts models guide` names, then import it. |
| `… is a link to a folder` | The folder given to `import` is a symlink. | Give `import` the real folder. |
| `could not copy … Nothing was installed or replaced` | The copy or the final move failed. A model you already had is still in place. | Fix what the message names (disk space, permissions), then import again. |
| `could not replace … is now in …/.replaced-…` | See below. | Import again, then delete the `.replaced-…` folder. |
| `… would not load` | The files are as imported, but Core ML could not load them. | `meetfacts models verify`; import again; if it persists, the files do not suit this macOS version. |

Every time a model is loaded, Meetfacts re-reads every installed file and
compares its SHA-256 with what was imported — and, when the import record
names a revision, with the list built into the app — so an altered file is
refused even when its size has not changed. This takes about a second for the speech model. `meetfacts
models verify` runs the same check on request. `models status` and `doctor`
only look at names and sizes, so they can report a damaged model as installed;
`verify` and the next load will not.

What this does not cover: the import record sits beside the models and
nothing signs it, and it is the record that says whether an import was pinned.
So the check catches files that changed while the record did not. A program
that can rewrite both gets past it, however the models were imported: it can
rewrite the record of a pinned import to say unpinned, with hashes that match
its own files. And Core ML opens the files by name a moment after they are
checked. Neither check protects against other software running as you.

Replacing a model you already have is one step on APFS, which is what a Mac's
own disk uses: the new copy and the old one change places, and there is no
moment without a model. If `MEETFACTS_MODELS` is on a volume that cannot do
that, Meetfacts moves the old copy aside to `.replaced-…` in the models folder
and then moves the new one in. If the second move fails and the old copy cannot
be put back, or the Mac loses power between the two, the model counts as not
installed until you import again; nothing downloads in the meantime, and
recordings wait. A `.replaced-…` folder left behind is the previous copy and
can be deleted once an import has succeeded. Any other failure to replace
stops with the installed copy untouched.

Meetfacts does not look through links: not the folder you import from, not
the model folder, not `Models` itself. If you keep models on another volume,
set `MEETFACTS_MODELS` to the folder itself.

To remove a model, delete its folder in
`~/Library/Application Support/Meetfacts/Models`.

If you used an earlier version of Meetfacts, it downloaded models into
`~/Library/Application Support/FluidAudio/Models`. Meetfacts no longer reads
that folder. You may import from it — `meetfacts models import
"~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3"`
— and it is accepted if the files are the recognised revision. Other apps,
HoldFn among them, may use that folder; do not delete it on Meetfacts'
account.

## Summaries are a separate thing: oMLX

[oMLX](https://github.com/jundot/omlx) is a model server for Apple Silicon.
Meetfacts can ask it to write the **summary** of a transcript. That is all it
does here: **oMLX does not transcribe and does not label speakers.** The speech
and speaker models above are needed whether or not you use oMLX, and no oMLX
setting replaces them.

Summaries are optional. Without oMLX, Meetfacts uses Apple's on-device model
when Apple Intelligence is on.

1. **Set up the model outside Meetfacts.** Install oMLX, start it, and add a
   text model in its dashboard (`http://localhost:8000/admin`). Meetfacts does
   not download summary models either.
2. **Point Meetfacts at the server.** On the same Mac there is nothing to do:
   the address is `http://127.0.0.1:8000`, loopback, and nothing leaves the
   machine. oMLX checks an API key even on loopback; Meetfacts reads the one
   oMLX generated from oMLX's own settings file, so there is nothing to copy.
   For oMLX on another machine, set the address in Settings › Model and type
   that server's API key there; it is stored in the keychain, not in the
   config file, and this Mac's own oMLX key is never offered to another
   machine. Do not put a key in a command, a config file or a support mail.
   An address that is not this Mac is contacted over **HTTPS**. Plain `http://` to another
   machine is refused until you allow that one exact address in Settings ›
   Model, under a warning that says what would cross the network unencrypted;
   the permission is withdrawn if the address changes.
3. **List and choose a model.**

   ```sh
   meetfacts summarize --models          # what the server is serving
   meetfacts summarize --model <name>    # choose one
   ```

4. **Try it on synthetic text.** Record half a minute of yourself, or of
   `say`, reading something that is not a real meeting — a newspaper
   paragraph will do — and let it transcribe. Then `meetfacts summarize`
   summarizes that most recent session. Check the summary and the address it
   went to before you use it on a meeting.

**A remote oMLX receives your meeting.** When the address is another machine,
every summary sends that machine the transcript text, the meeting title and the
attendees' names. Meetfacts cannot tell where that server is or who runs it.
On this Mac, over loopback, none of that leaves the machine.
