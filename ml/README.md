# Phase C: On-Device CoreML Math OCR

Zero-cost training on Google Colab (free T4 GPU) + on-device Neural Engine inference on iPad.

## Workflow
1. **(Optional, recommended) Pull & export real iPad samples from Phase B:**
   ```bash
   .venv/bin/python -I backend/tools/dataset_tools.py pull --device 00008103-000A50590A6A201E --out var/handwriting_dataset
   .venv/bin/python -I backend/tools/dataset_tools.py export --dataset var/handwriting_dataset --out var/export
   zip -r export.zip var/export/*
   ```
2. **Train in Google Colab (Free T4 GPU, ~5 mins):**
   - Open `ml/colab_train.ipynb` in Colab, optionally upload `export.zip`, and run all cells.
   - Download `math_ocr_coreml.zip` (`MathLineOCR.mlpackage` + `vocab.json`).
3. **Compile & deploy directly to your iPad:**
   ```bash
   unzip math_ocr_coreml.zip -d var/math_ocr_coreml
   .venv/bin/python -I backend/tools/deploy_coreml_model.py \
     --model var/math_ocr_coreml/MathLineOCR.mlpackage \
     --vocab var/math_ocr_coreml/vocab.json \
     --device 00008103-000A50590A6A201E
   ```
   Once deployed, Pass 0 automatically runs `MathLineOCR.mlmodelc` on the iPad Neural Engine and Pass 1 runs Apple Vision `VNRecognizeTextRequest`. Without a model file on device, the app falls back transparently to two-pass Apple Vision.
