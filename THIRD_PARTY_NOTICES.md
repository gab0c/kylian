# Third-party notices

## LocalWhisper

`frontend/ios/` is a fork of [LocalWhisper](https://github.com/barronlroth/localwhisper)
at commit `897cde3d49e3c32f8a8070be070d3df0b9fde7a5`. `backend/src/cleanup.rs` and
`frontend/ios/Shared/TranscriptCleanup.swift` are ported from its
`server/postprocess.py`, and `/v1/transcribe` and `/v1/stream` follow its wire
format.

    MIT License

    Copyright (c) 2026 Barron Roth

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

## sherpa-onnx

The backend links [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), under the
Apache License 2.0, which includes ONNX Runtime under the MIT License.

## FluidAudio

`frontend/ios/Packages/Parakeet` uses [FluidAudio](https://github.com/FluidInference/FluidAudio),
under the Apache License 2.0.

## Speech models

`scripts/download-speech-model.sh` downloads NVIDIA Parakeet models converted by
the sherpa-onnx project. They are not part of this repository and have their own
licenses, linked from NVIDIA's model cards.

The iOS app can download Parakeet Ultra, which is
[Moondream's fine-tune](https://huggingface.co/moondream/parakeet-ultra) of
[NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3),
converted to Core ML by FluidInference. It is licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and not part of this
repository.
