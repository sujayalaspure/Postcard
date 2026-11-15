# Models (not in git)

On-device models for natural-language search (`tle index`, `tle search`). Everything runs locally;
nothing leaves the Mac. The files are git-ignored because of their size (~110 MB for S0).

| File | Source | Size |
| --- | --- | --- |
| `mobileclip_s0_image.mlpackage` | [apple/coreml-mobileclip](https://huggingface.co/apple/coreml-mobileclip) | 23 MB |
| `mobileclip_s0_text.mlpackage` | [apple/coreml-mobileclip](https://huggingface.co/apple/coreml-mobileclip) | 85 MB |
| `vocab.json`, `merges.txt` | CLIP tokenizer, [openai/clip-vit-base-patch32](https://huggingface.co/openai/clip-vit-base-patch32) | 1.4 MB |

MobileCLIP weights are under Apple's [ASCL license](https://github.com/apple/ml-mobileclip/blob/main/LICENSE_weights_data).
Read it before you distribute the app with the models bundled.

## Download

From `mac_app/Models`:

```bash
B=https://huggingface.co/apple/coreml-mobileclip/resolve/main
for m in mobileclip_s0_image mobileclip_s0_text; do
  for f in Manifest.json Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin; do
    mkdir -p "$m.mlpackage/$(dirname $f)"; curl -fL -o "$m.mlpackage/$f" "$B/$m.mlpackage/$f"
  done
done
curl -fLO https://huggingface.co/openai/clip-vit-base-patch32/resolve/main/vocab.json
curl -fLO https://huggingface.co/openai/clip-vit-base-patch32/resolve/main/merges.txt
```

Other variants (`s1`, `s2`, `blt`) are in the same repo; use them with `--variant s2`. Switching
variants re-indexes, because the embeddings of different variants can't be compared.

`tle` finds this folder automatically from anywhere in the repo, or set `TLE_MODELS_DIR` / pass `--models`.
The first run compiles the models into `~/Library/Caches/Travel Location Extractor/Models` (a few seconds).
