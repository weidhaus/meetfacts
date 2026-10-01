# Model weights

Meetfacts **does not redistribute model weights**. They are downloaded by the user,
on first use, directly from Hugging Face into FluidAudio's shared per-machine
cache. This file records what those weights are licensed under, because "the
user downloads it" shrinks the question to *"is commercial use permitted"* — it
does not remove it.

Verified 2026-09-04. Re-check before any release that changes the model set.

| Model | Downloaded from | Licence | Commercial use | Gated |
|---|---|---|---|---|
| Parakeet TDT 0.6B v3 (default) | `FluidInference/parakeet-tdt-0.6b-v3-coreml` | CC-BY-4.0 | Yes — upstream card says "ready for commercial/non-commercial use" | No |
| Parakeet TDT 0.6B v2 | `FluidInference/parakeet-tdt-0.6b-v2-coreml` | CC-BY-4.0 | Yes — same wording | No |
| Speaker diarization | `FluidInference/speaker-diarization-coreml` | CC-BY-4.0 | Yes | No — **but see below** |

Upstream sources: Parakeet weights are NVIDIA's (`nvidia/parakeet-tdt-0.6b-v3`
and `-v2`). The diarization models derive from
`pyannote/speaker-diarization-community-1` — segmentation (Plaquet & Bredin,
2023), WeSpeaker embeddings (Wang et al., 2023), and VBx-style clustering
(Landini et al., 2022) — converted to Core ML by FluidInference.

## What this obliges us to do

**CC-BY-4.0 requires attribution** on every model meetfacts uses. Shipping meetfacts —
paid or free — means crediting NVIDIA and the pyannote/WeSpeaker authors
somewhere the user can see it. The README and `meetfacts doctor` are the
attribution surface. Do not remove it.

## Open item — read this before pricing diarization

Diarization is the feature the pricing plan leans on hardest, and it has the
longest licence chain of anything here:

    pyannote/speaker-diarization-community-1   (CC-BY-4.0, GATED)
        └── FluidInference/speaker-diarization-coreml   (CC-BY-4.0, not gated)
                └── meetfacts

The copy meetfacts downloads is **not** gated and is openly available. The upstream
it derives from **is** gated — Hugging Face requires accepting conditions
before serving its files. CC-BY-4.0 permits the redistribution, so this is
FluidInference's compliance surface rather than ours, and pyannote states the
community pipeline "will always remain freely accessible".

The exposure is availability, not licensing: if that redistribution is ever
pulled, meetfacts's paid tier loses its headline feature overnight. Before taking
money for diarization, either get that in writing from FluidInference or keep
a mirror of the weights you are permitted to serve. pyannoteAI also sells a
paid "Precision-2" pipeline, which is the commercial pressure that makes this
worth watching rather than assuming.
