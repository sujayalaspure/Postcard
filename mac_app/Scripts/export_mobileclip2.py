#!/usr/bin/env python3
"""Export apple/MobileCLIP2-S2 (512-d image and text encoders) to Core ML .mlpackage files.

Outputs into mac_app/Models/ (or --output):
  - mobileclip2_s2_image.mlpackage
  - mobileclip2_s2_text.mlpackage
  - vocab.json
  - merges.txt

Requires Python packages: torch, open_clip_torch, coremltools, huggingface_hub (optional for tokenizer).
"""

import argparse
import sys
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUTPUT = REPO_ROOT / "mac_app" / "Models"
TOKENIZER_BASE = "https://huggingface.co/openai/clip-vit-base-patch32/resolve/main"


def ensure_tokenizer_files(output_dir: Path) -> None:
    for name in ("vocab.json", "merges.txt"):
        dest = output_dir / name
        if dest.exists():
            continue
        url = f"{TOKENIZER_BASE}/{name}"
        print(f"Downloading {name} -> {dest}", file=sys.stderr)
        urllib.request.urlretrieve(url, dest)


def export_models(output_dir: Path, model_name: str, pretrained: str, image_size: int) -> None:
    import coremltools as ct
    import numpy as np
    import open_clip
    import torch
    import torch.nn as nn
    import torch.nn.functional as F

    class ImageEncoder(nn.Module):
        def __init__(self, clip_model: nn.Module) -> None:
            super().__init__()
            self.clip = clip_model

        def forward(self, image: torch.Tensor) -> torch.Tensor:
            features = self.clip.encode_image(image)
            return F.normalize(features, dim=-1)

    class TextEncoder(nn.Module):
        def __init__(self, clip_model: nn.Module) -> None:
            super().__init__()
            self.clip = clip_model

        def forward(self, text: torch.Tensor) -> torch.Tensor:
            features = self.clip.encode_text(text)
            return F.normalize(features, dim=-1)

    output_dir.mkdir(parents=True, exist_ok=True)
    ensure_tokenizer_files(output_dir)

    print(f"Loading {model_name} ({pretrained})...", file=sys.stderr)
    model, _, _ = open_clip.create_model_and_transforms(model_name, pretrained=pretrained)
    model.eval()

    # Re-parameterize MobileOne / FastViT blocks when available for Core ML inference speed.
    for module in model.modules():
        if hasattr(module, "reparameterize"):
            module.reparameterize()

    dummy_image = torch.randn(1, 3, image_size, image_size)
    image_wrapper = ImageEncoder(model).eval()
    with torch.no_grad():
        traced_image = torch.jit.trace(image_wrapper, dummy_image)

    image_mlmodel = ct.convert(
        traced_image,
        inputs=[
            ct.ImageType(
                name="image",
                shape=(1, 3, image_size, image_size),
                scale=1.0 / 255.0,
                bias=[0.0, 0.0, 0.0],
                color_layout=ct.colorlayout.RGB,
            )
        ],
        outputs=[ct.TensorType(name="embedding", dtype=np.float16)],
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT16,
    )
    image_path = output_dir / "mobileclip2_s2_image.mlpackage"
    image_mlmodel.save(str(image_path))
    print(f"Saved {image_path}", file=sys.stderr)

    dummy_text = torch.zeros((1, 77), dtype=torch.int32)
    text_wrapper = TextEncoder(model).eval()
    with torch.no_grad():
        traced_text = torch.jit.trace(text_wrapper, dummy_text)

    text_mlmodel = ct.convert(
        traced_text,
        inputs=[ct.TensorType(name="text", shape=(1, 77), dtype=np.int32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float16)],
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT16,
    )
    text_path = output_dir / "mobileclip2_s2_text.mlpackage"
    text_mlmodel.save(str(text_path))
    print(f"Saved {text_path}", file=sys.stderr)


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Destination Models directory")
    parser.add_argument("--model", default="MobileCLIP2-S2", help="open_clip model architecture")
    parser.add_argument("--pretrained", default="dfndr2b", help="open_clip pretrained checkpoint or hf-hub:... tag")
    parser.add_argument("--image-size", type=int, default=256, help="Input image square dimension")
    args = parser.parse_args(argv)
    export_models(args.output, args.model, args.pretrained, args.image_size)


if __name__ == "__main__":
    main()
