#!/usr/bin/env python3
"""
SwiftRide Over-The-Air (OTA) Model Retraining Pipeline.
Delegates to the 5-fold 8 -> 128 -> 128 -> 64 -> 32 -> 3 Huber + AdamW
training pipeline in `train_economics_model.py` and enforces MAE regression guardrails.
"""

from datetime import datetime
from train_economics_model import publish_weights_to_firestore, run_extensive_training


def retrain_model():
    version_tag = f"ota_v{datetime.now().strftime('%Y%m%d_%H%M%S')}"
    artifact = run_extensive_training(version_tag=version_tag, n_folds=5, max_epochs=300)
    fare_mae = float(artifact['metrics']['fareMaePkr'])
    if fare_mae > 45.0:
        raise ValueError(
            f"Safety guardrail violated! Candidate Fare MAE ({fare_mae:.2f}) regressed beyond PKR 45.0."
        )
    print("✅ OTA model passed safety regression guardrail.")
    publish_weights_to_firestore(artifact)
    return artifact


if __name__ == '__main__':
    retrain_model()
