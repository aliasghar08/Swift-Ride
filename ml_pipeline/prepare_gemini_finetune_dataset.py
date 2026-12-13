#!/usr/bin/env python3
"""
Vertex AI / Gemini Supervised Fine-Tuning (SFT) Dataset Builder for Pakistani NADRA CNICs.

Exports verified and admin-corrected (MANUAL_ADMIN) CNIC Front & Back examples from
Firestore (`drivers/*/documents`), anonymizing PII while preserving card layout,
Cloud Storage GCS URI (`gs://...`), and verified ground-truth JSON into Vertex AI
multimodal `train.jsonl` and `validation.jsonl` files.

Also supports generating synthetic Pakistani NADRA Smart NIC & laminated NIC training pairs
via `--synthetic-count 500` for bootstrapping fine-tuning before production volume grows.
"""

import argparse
import hashlib
import json
import os
import random
from pathlib import Path
from typing import Any, Dict, List

DEFAULT_BUCKET = os.environ.get("FIREBASE_STORAGE_BUCKET", "swift-ride-5ab75.firebasestorage.app")

FRONT_PROMPT = (
    "Analyze this Pakistani NADRA CNIC FRONT image and return schema-compliant JSON "
    "with isPakistaniCnic, detectedSide, cardGeneration, hasNadraEmblemOrQr, cnicNumber, "
    "fullName, fatherName, gender, dateOfBirth, issueDate, expiryDate, isLifetime, "
    "isExpired, isPhysicalCard, glareOrBlurDetected, confidence."
)

BACK_PROMPT = (
    "Analyze this Pakistani NADRA CNIC BACK image and return schema-compliant JSON "
    "with isPakistaniCnic, detectedSide, cardGeneration, hasNadraEmblemOrQr, cnicNumber, "
    "presentAddress, permanentAddress, hasQrOrBarcode, isPhysicalCard, "
    "glareOrBlurDetected, confidence."
)


def anonymize_cnic(raw: str | None) -> str | None:
    """Preserves province prefix (1-7) and 13th gender parity while hashing middle digits."""
    if not raw or len(raw) != 15:
        return raw
    prefix = raw[0]
    last = raw[-1]
    digest = hashlib.sha256(raw.encode("utf-8")).hexdigest()
    nums = "".join(str(int(c, 16) % 10) for c in digest[:11])
    return f"{prefix}{nums[:4]}-{nums[4:11]}-{last}"


def to_vertex_sft_record(
    gcs_uri: str,
    mime_type: str,
    doc_type: str,
    ground_truth: Dict[str, Any],
) -> Dict[str, Any]:
    prompt = FRONT_PROMPT if doc_type == "cnic_front" else BACK_PROMPT
    return {
        "contents": [
            {
                "role": "user",
                "parts": [
                    {"fileData": {"mimeType": mime_type, "fileUri": gcs_uri}},
                    {"text": prompt},
                ],
            },
            {
                "role": "model",
                "parts": [{"text": json.dumps(ground_truth, ensure_ascii=False)}],
            },
        ]
    }


def export_from_firestore(project_id: str, bucket: str, limit: int) -> List[Dict[str, Any]]:
    try:
        from google.cloud import firestore  # type: ignore
    except ImportError:
        print("[warn] google-cloud-firestore not installed; skipping Firestore export.")
        return []

    db = firestore.Client(project=project_id)
    records: List[Dict[str, Any]] = []
    drivers = db.collection("drivers").limit(limit).stream()

    for drv in drivers:
        docs = drv.reference.collection("documents").stream()
        for doc in docs:
            if doc.id not in ("CNIC_FRONT", "CNIC_BACK"):
                continue
            data = doc.to_dict() or {}
            if not data.get("isVerified"):
                continue
            storage_path = data.get("storagePath")
            if not storage_path:
                continue

            ef = data.get("extractedFields") or {}
            doc_type = "cnic_front" if doc.id == "CNIC_FRONT" else "cnic_back"
            anonymized_cnic = anonymize_cnic(ef.get("cnicNumber") or ef.get("idNumber"))

            if doc_type == "cnic_front":
                truth = {
                    "isPakistaniCnic": True,
                    "detectedSide": "front",
                    "cardGeneration": ef.get("cardGeneration", "smart_nic"),
                    "hasNadraEmblemOrQr": True,
                    "cnicNumber": anonymized_cnic,
                    "fullName": f"CAPTAIN_{drv.id[:6].upper()}",
                    "fatherName": f"FATHER_{drv.id[:6].upper()}",
                    "gender": ef.get("gender", "male"),
                    "dateOfBirth": ef.get("dateOfBirth"),
                    "issueDate": ef.get("issueDate"),
                    "expiryDate": ef.get("expiryDate"),
                    "isLifetime": bool(ef.get("isLifetime", False)),
                    "isExpired": False,
                    "isPhysicalCard": True,
                    "glareOrBlurDetected": False,
                    "confidence": float(data.get("confidence", 0.95)),
                }
            else:
                truth = {
                    "isPakistaniCnic": True,
                    "detectedSide": "back",
                    "cardGeneration": ef.get("cardGeneration", "smart_nic"),
                    "hasNadraEmblemOrQr": True,
                    "cnicNumber": anonymized_cnic,
                    "presentAddress": ef.get("presentAddress") or "Punjab, Pakistan",
                    "permanentAddress": ef.get("permanentAddress") or "Punjab, Pakistan",
                    "hasQrOrBarcode": True,
                    "isPhysicalCard": True,
                    "glareOrBlurDetected": False,
                    "confidence": float(data.get("confidence", 0.94)),
                }

            gcs_uri = f"gs://{bucket}/{storage_path}"
            records.append(to_vertex_sft_record(gcs_uri, "image/jpeg", doc_type, truth))

    return records


def generate_synthetic_records(count: int, bucket: str) -> List[Dict[str, Any]]:
    rng = random.Random(2026)
    provinces = ["1", "2", "3", "4", "5", "6", "7"]
    cities = ["Lahore", "Jhang", "Karachi", "Islamabad", "Rawalpindi", "Peshawar", "Quetta"]
    records: List[Dict[str, Any]] = []

    for i in range(count):
        is_front = i % 2 == 0
        prov = rng.choice(provinces)
        gender = "male" if rng.random() > 0.25 else "female"
        last_digit = rng.choice(["1", "3", "5", "7", "9"] if gender == "male" else ["0", "2", "4", "6", "8"])
        cnic = f"{prov}{rng.randint(1000,9999)}-{rng.randint(1000000,9999999)}-{last_digit}"
        card_gen = "smart_nic" if rng.random() > 0.3 else "computerized_nic"
        city = rng.choice(cities)

        if is_front:
            truth = {
                "isPakistaniCnic": True,
                "detectedSide": "front",
                "cardGeneration": card_gen,
                "hasNadraEmblemOrQr": True,
                "cnicNumber": cnic,
                "fullName": f"SYNTHETIC DRIVER {i:04d}",
                "fatherName": f"SYNTHETIC FATHER {i:04d}",
                "gender": gender,
                "dateOfBirth": f"{rng.randint(1975, 2002)}-{rng.randint(1,12):02d}-{rng.randint(1,28):02d}",
                "issueDate": "2022-08-15",
                "expiryDate": "2032-08-15",
                "isLifetime": False,
                "isExpired": False,
                "isPhysicalCard": True,
                "glareOrBlurDetected": False,
                "confidence": 0.96,
            }
            gcs_uri = f"gs://{bucket}/ml_synthetic/cnic_front_{i:04d}.jpg"
            records.append(to_vertex_sft_record(gcs_uri, "image/jpeg", "cnic_front", truth))
        else:
            addr = f"House {rng.randint(1, 200)}, Street {rng.randint(1, 30)}, {city}, Pakistan"
            truth = {
                "isPakistaniCnic": True,
                "detectedSide": "back",
                "cardGeneration": card_gen,
                "hasNadraEmblemOrQr": True,
                "cnicNumber": cnic,
                "presentAddress": addr,
                "permanentAddress": addr,
                "hasQrOrBarcode": True,
                "isPhysicalCard": True,
                "glareOrBlurDetected": False,
                "confidence": 0.95,
            }
            gcs_uri = f"gs://{bucket}/ml_synthetic/cnic_back_{i:04d}.jpg"
            records.append(to_vertex_sft_record(gcs_uri, "image/jpeg", "cnic_back", truth))

    return records


def main() -> None:
    parser = argparse.ArgumentParser(description="Build Vertex AI Gemini SFT JSONL dataset for NADRA CNICs")
    parser.add_argument("--project", default="swift-ride-5ab75")
    parser.add_argument("--bucket", default=DEFAULT_BUCKET)
    parser.add_argument("--firestore-limit", type=int, default=500)
    parser.add_argument("--synthetic-count", type=int, default=500)
    parser.add_argument("--out-dir", default="ml_pipeline/output")
    parser.add_argument("--val-ratio", type=float, default=0.15)
    args = parser.parse_args()

    records = export_from_firestore(args.project, args.bucket, args.firestore_limit)
    if args.synthetic_count > 0:
        records.extend(generate_synthetic_records(args.synthetic_count, args.bucket))

    random.Random(42).shuffle(records)
    split_idx = max(1, int(len(records) * (1.0 - args.val_ratio)))
    train_recs = records[:split_idx]
    val_recs = records[split_idx:]

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    train_path = out_dir / "train.jsonl"
    val_path = out_dir / "validation.jsonl"

    train_path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in train_recs) + "\n")
    val_path.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in val_recs) + "\n")
    print(f"Wrote {len(train_recs)} train and {len(val_recs)} validation SFT records to {out_dir}")


if __name__ == "__main__":
    main()
