# Local AI models

## Optional AI models

The app does not download these. Without them, indexing still finishes and shows a notice:

> WhisperKit weights not installed… VLM model files missing at…

| Model | Without it | Folder the app checks |
|---|---|---|
| WhisperKit | Sound tags work, but no speech transcription | `~/Library/Application Support/Postcard/Models/Whisper/large-v3-turbo/` |
| VLM (Qwen3-VL) | No AI-written stories or captions | `~/Library/Application Support/Postcard/Models/VLM/Qwen3-VL-4B-Instruct-4bit/` (the `Qwen3-VL-2B-Instruct-4bit` folder also works) |

The paths are defined in `mac_app/TLECore/Sources/TLEVision/LocalAIModels.swift`.

### Install

Run these as your normal user (no `sudo`), from any folder.

1. Install the Hugging Face CLI:
   ```bash
   brew install huggingface-cli
   ```
   The command may be named `hf` or `huggingface-cli`. The arguments are the same.

2. Download the VLM (about 3 GB):
   ```bash
   hf download mlx-community/Qwen3-VL-4B-Instruct-4bit --local-dir ~/Library/Application\ Support/Postcard/Models/VLM/Qwen3-VL-4B-Instruct-4bit
   ```

3. Download WhisperKit (about 1.6 GB):
   ```bash
   hf download argmaxinc/whisperkit-coreml --include "openai_whisper-large-v3-v20240930_turbo/*" --local-dir /tmp/wk
   ```

4. Move WhisperKit into place:
   ```bash
   mkdir -p ~/Library/Application\ Support/Postcard/Models/Whisper && mv /tmp/wk/openai_whisper-large-v3-v20240930_turbo ~/Library/Application\ Support/Postcard/Models/Whisper/large-v3-turbo
   ```

5. Check the WhisperKit folder. It should contain `AudioEncoder.mlmodelc`, `TextDecoder.mlmodelc` and `config.json`:
   ```bash
   ls ~/Library/Application\ Support/Postcard/Models/Whisper/large-v3-turbo
   ```

6. Restart the app and run indexing again. Settings should show both models as installed.
