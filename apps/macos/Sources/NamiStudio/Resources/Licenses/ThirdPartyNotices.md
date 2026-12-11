# Third-party notices

## Hex

Nami's Labs cleanup includes code adapted from Hex (https://github.com/anomalyco/hex),
the CleanupTagger v3 decoder in `Sources/HexCleanupTagger`.

MIT License

Copyright (c) 2026 Christopher Langton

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

## Models downloaded in Labs

Nami does not ship these models. Labs downloads them on request and checks each file's SHA-256.

- Hex CleanupTagger v3.1, from Hex's release `model-cleanup-tagger-3`
  (https://github.com/anomalyco/hex/releases/tag/model-cleanup-tagger-3).
- Spokenly Cleanup 1 by Spokenly, the 8-bit MLX conversion `cserb/Spokenly-Cleanup-1-MLX-8bit`,
  licensed under the Apache License, Version 2.0. Its LICENSE and NOTICE are downloaded with the model.
  The NOTICE reads:

  > Spokenly Cleanup 1
  > Copyright 2026 Spokenly (https://spokenly.app)
  >
  > Spokenly Cleanup 1 is a fine-tune of Qwen3-0.6B-Base
  > (https://huggingface.co/Qwen/Qwen3-0.6B-Base), Copyright 2024 Alibaba Cloud,
  > licensed under the Apache License, Version 2.0.
  >
  > Changes by Spokenly: LoRA fine-tuning for the cleanup of dictated text, merged
  > into the weights.
  >
  > If you distribute this model or a model made from it, keep this notice, as the
  > Apache License requires. Please name the model "Spokenly Cleanup 1 by Spokenly".
