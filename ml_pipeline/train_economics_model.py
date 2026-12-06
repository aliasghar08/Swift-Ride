import json
import os
from datetime import datetime
import numpy as np
import pandas as pd
import tensorflow as tf

FEATURES = [
    'distance_km',
    'duration_min',
    'congestion_ratio',
    'vehicle_tier',
    'road_condition',
    'ac_enabled',
    'booked_seats',
    'fuel_price',
]
TARGETS = ['target_fuel_liters', 'target_maintenance_pkr', 'target_fare_pkr']

TIER_NAMES = {
    0: '0: Bike (70-125cc)',
    1: '1: Auto Rikshaw',
    2: '2: Car 660cc',
    3: '3: Car 1000cc',
    4: '4: Sedan 1300cc+',
}


def load_real_telemetry(current_dir: str) -> pd.DataFrame:
    """Queries Firestore `ml_training_outcomes` (if credentials exist) or local CSV."""
    rows = []
    try:
        import firebase_admin
        from firebase_admin import firestore

        if not firebase_admin._apps:
            firebase_admin.initialize_app(options={'projectId': 'swift-ride-5ab75'})
        db = firestore.client()
        docs = db.collection('ml_training_outcomes').limit(10000).stream()
        for doc in docs:
            d = doc.to_dict() or {}
            if all(k in d for k in FEATURES) and all(k in d for k in TARGETS):
                time_to_accept = float(d.get('timeToAcceptSec', 999))
                accepted = bool(d.get('accepted', True))
                weight = 2.0 if (accepted and time_to_accept <= 45.0) else 1.2
                row = {k: float(d[k]) for k in FEATURES + TARGETS}
                row['sample_weight'] = weight
                rows.append(row)
        if rows:
            print(f"✅ Loaded {len(rows)} real ride outcomes from Firestore `ml_training_outcomes`.")
            return pd.DataFrame(rows)
    except Exception as exc:
        print(f"ℹ️ Firestore telemetry skipped ({exc}); using physics corpus / local CSV.")

    local_csv = os.path.join(current_dir, 'ml_training_outcomes.csv')
    if os.path.exists(local_csv):
        df_local = pd.read_csv(local_csv)
        if 'timeToAcceptSec' in df_local.columns:
            df_local['sample_weight'] = np.where(df_local['timeToAcceptSec'] <= 45.0, 2.0, 1.2)
        else:
            df_local['sample_weight'] = 1.2
        print(f"✅ Loaded {len(df_local)} real ride outcomes from {local_csv}.")
        return df_local
    return pd.DataFrame()


def build_pure_dense_model(num_features: int, num_targets: int) -> tf.keras.Model:
    """Builds 8 -> 128 -> 128 -> 64 -> 32 -> 3 pure-Dense ReLU network with HeNormal init."""
    inputs = tf.keras.Input(shape=(num_features,), name='features_input')
    x = tf.keras.layers.Dense(128, activation='relu', kernel_initializer='he_normal')(inputs)
    x = tf.keras.layers.Dense(128, activation='relu', kernel_initializer='he_normal')(x)
    x = tf.keras.layers.Dense(64, activation='relu', kernel_initializer='he_normal')(x)
    x = tf.keras.layers.Dense(32, activation='relu', kernel_initializer='he_normal')(x)
    outputs = tf.keras.layers.Dense(num_targets, activation='linear', name='economics_output')(x)

    model = tf.keras.Model(inputs=inputs, outputs=outputs)
    model.compile(
        optimizer=tf.keras.optimizers.AdamW(learning_rate=1.5e-3, weight_decay=1e-5),
        loss=tf.keras.losses.Huber(delta=0.02),
        metrics=['mae'],
    )
    return model


def normalize_matrix(raw: np.ndarray, mins: np.ndarray, maxs: np.ndarray) -> np.ndarray:
    return (raw - mins) / (maxs - mins + 1e-7)


def denormalize_matrix(normed: np.ndarray, mins: np.ndarray, maxs: np.ndarray) -> np.ndarray:
    return normed * (maxs - mins + 1e-7) + mins


def publish_weights_to_firestore(weights_artifact: dict) -> bool:
    """Publishes updated JSON weights to Firestore system_config/pricing_model_weights."""
    try:
        import firebase_admin
        from firebase_admin import firestore

        if not firebase_admin._apps:
            firebase_admin.initialize_app(options={'projectId': 'swift-ride-5ab75'})
        db = firestore.client()
        db.collection('system_config').document('pricing_model_weights').set(weights_artifact)
        print(f"✅ Published weights {weights_artifact.get('version')} to Firestore.")
        return True
    except Exception as exc:
        print(f"ℹ️ Firestore publish skipped: {exc}")
        return False


def run_extensive_training(version_tag: str = 'v2-extensive-150k', n_folds: int = 5, max_epochs: int = 300) -> dict:
    current_dir = os.path.dirname(os.path.abspath(__file__))
    csv_path = os.path.join(current_dir, 'economics_data.csv')
    project_root = os.path.abspath(os.path.join(current_dir, '..'))
    assets_ml_dir = os.path.join(project_root, 'assets', 'ml')
    os.makedirs(assets_ml_dir, exist_ok=True)

    if not os.path.exists(csv_path):
        raise FileNotFoundError(f"Could not find {csv_path}. Run generate_economics_data.py first.")

    df_physics = pd.read_csv(csv_path)
    df_physics['sample_weight'] = 1.0
    df_real = load_real_telemetry(current_dir)
    if not df_real.empty:
        df = pd.concat([df_physics, df_real[FEATURES + TARGETS + ['sample_weight']]], ignore_index=True)
    else:
        df = df_physics

    print(f"Loaded {len(df)} total training/evaluation samples.")

    np.random.seed(42)
    tf.random.set_seed(42)

    shuffled_idx = np.random.permutation(len(df))
    test_size = int(len(df) * 0.10)  # 10% held-out test (~15,000 trips)
    test_idx = shuffled_idx[:test_size]
    cv_idx = shuffled_idx[test_size:]

    cv_df = df.iloc[cv_idx].reset_index(drop=True)
    test_df = df.iloc[test_idx].reset_index(drop=True)

    # Min-Max Normalization bounds
    norm_params = {
        'features': {f: {'min': float(df[f].min()), 'max': float(df[f].max())} for f in FEATURES},
        'targets': {t: {'min': float(df[t].min()), 'max': float(df[t].max())} for t in TARGETS},
    }
    norm_path = os.path.join(assets_ml_dir, 'economics_normalization.json')
    with open(norm_path, 'w') as f:
        json.dump(norm_params, f, indent=2)

    f_min = np.array([norm_params['features'][f]['min'] for f in FEATURES], dtype=np.float32)
    f_max = np.array([norm_params['features'][f]['max'] for f in FEATURES], dtype=np.float32)
    t_min = np.array([norm_params['targets'][t]['min'] for t in TARGETS], dtype=np.float32)
    t_max = np.array([norm_params['targets'][t]['max'] for t in TARGETS], dtype=np.float32)

    X_cv = normalize_matrix(cv_df[FEATURES].values.astype(np.float32), f_min, f_max)
    y_cv = normalize_matrix(cv_df[TARGETS].values.astype(np.float32), t_min, t_max)
    w_cv = cv_df['sample_weight'].values.astype(np.float32)

    X_test = normalize_matrix(test_df[FEATURES].values.astype(np.float32), f_min, f_max)
    y_test_raw = test_df[TARGETS].values.astype(np.float32)
    test_tiers = test_df['vehicle_tier'].values.astype(int)

    # 5-fold cross-validation on cv_df (90% of corpus: ~80% train / ~10% val per fold)
    fold_indices = np.array_split(np.arange(len(cv_df)), n_folds)
    best_model = None
    best_val_mae = float('inf')
    best_fold = -1

    for fold in range(n_folds):
        val_mask = np.zeros(len(cv_df), dtype=bool)
        val_mask[fold_indices[fold]] = True
        train_mask = ~val_mask

        model = build_pure_dense_model(len(FEATURES), len(TARGETS))
        if fold == 0:
            model.summary()

        callbacks = [
            tf.keras.callbacks.ReduceLROnPlateau(
                monitor='val_mae', factor=0.5, patience=8, min_lr=1e-6, verbose=0
            ),
            tf.keras.callbacks.EarlyStopping(
                monitor='val_mae', min_delta=1e-5, patience=20, restore_best_weights=True, verbose=1
            ),
        ]

        print(f"\n--- Training Fold {fold + 1}/{n_folds} (train={train_mask.sum()}, val={val_mask.sum()}) ---")
        history = model.fit(
            X_cv[train_mask],
            y_cv[train_mask],
            sample_weight=w_cv[train_mask],
            validation_data=(X_cv[val_mask], y_cv[val_mask]),
            epochs=max_epochs,
            batch_size=128,
            callbacks=callbacks,
            verbose=2,
        )

        fold_val_mae = float(min(history.history['val_mae']))
        print(f"Fold {fold + 1} best val_mae (normalized): {fold_val_mae:.6f}")
        if fold_val_mae < best_val_mae:
            best_val_mae = fold_val_mae
            best_model = model
            best_fold = fold + 1

    assert best_model is not None
    print(f"\n🏆 Selected Fold {best_fold} (best val_mae={best_val_mae:.6f})")

    # Evaluate winning model on held-out test set
    test_preds_norm = best_model.predict(X_test, batch_size=256, verbose=0)
    test_preds = denormalize_matrix(test_preds_norm, t_min, t_max)

    fuel_abs_err = np.abs(test_preds[:, 0] - y_test_raw[:, 0])
    maint_abs_err = np.abs(test_preds[:, 1] - y_test_raw[:, 1])
    fare_abs_err = np.abs(test_preds[:, 2] - y_test_raw[:, 2])
    fare_mape = (fare_abs_err / np.maximum(y_test_raw[:, 2], 1.0)) * 100.0

    overall_fuel_ml = float(np.mean(fuel_abs_err) * 1000.0)
    overall_maint = float(np.mean(maint_abs_err))
    overall_fare = float(np.mean(fare_abs_err))
    overall_mape = float(np.mean(fare_mape))

    print("\n" + "=" * 78)
    print(f"📊 HELD-OUT TEST BENCHMARK ({len(test_df):,} UNSEEN TRIPS)")
    print("Baseline: Fuel MAE: 83.7 mL | Maint MAE: PKR 2.07 | Fare MAE: PKR 36.87")
    print("-" * 78)
    print("| Vehicle Tier | Samples | Fuel MAE (mL) | Maint MAE (PKR) | Fare MAE (PKR) | Fare MAPE (%) |")
    print("| --- | ---: | ---: | ---: | ---: | ---: |")
    print(
        f"| **Overall** | {len(test_df):,} | **{overall_fuel_ml:.1f}** | "
        f"**{overall_maint:.2f}** | **{overall_fare:.2f}** | **{overall_mape:.2f}%** |"
    )
    for tier_id in sorted(TIER_NAMES.keys()):
        mask = test_tiers == tier_id
        if not np.any(mask):
            continue
        t_fuel_ml = float(np.mean(fuel_abs_err[mask]) * 1000.0)
        t_maint = float(np.mean(maint_abs_err[mask]))
        t_fare = float(np.mean(fare_abs_err[mask]))
        t_mape = float(np.mean(fare_mape[mask]))
        print(
            f"| {TIER_NAMES[tier_id]} | {int(mask.sum()):,} | {t_fuel_ml:.1f} | "
            f"{t_maint:.2f} | {t_fare:.2f} | {t_mape:.2f}% |"
        )
    print("=" * 78 + "\n")

    # Export Keras Dense layer weights + normalization bounds as JSON
    layers_payload = []
    for layer in best_model.layers:
        if isinstance(layer, tf.keras.layers.Dense):
            kernel, bias = layer.get_weights()
            act_name = getattr(layer.activation, '__name__', 'linear')
            layers_payload.append({
                'name': layer.name,
                'activation': act_name,
                'weights': kernel.tolist(),
                'bias': bias.tolist(),
            })

    weights_artifact = {
        'version': version_tag,
        'createdAt': datetime.now().isoformat(),
        'features': FEATURES,
        'targets': TARGETS,
        'feature_min': [float(v) for v in f_min],
        'feature_max': [float(v) for v in f_max],
        'target_min': [float(v) for v in t_min],
        'target_max': [float(v) for v in t_max],
        'metrics': {
            'fareMaePkr': round(overall_fare, 2),
            'fareMapePct': round(overall_mape, 2),
            'fuelMaeLiters': round(overall_fuel_ml / 1000.0, 4),
            'maintenanceMaePkr': round(overall_maint, 2),
            'bestFold': best_fold,
        },
        'layers': layers_payload,
    }

    dist_dir = os.path.join(current_dir, 'dist')
    os.makedirs(dist_dir, exist_ok=True)
    dist_weights_path = os.path.join(dist_dir, 'pricing_model_weights.json')
    with open(dist_weights_path, 'w') as f:
        json.dump(weights_artifact, f, indent=2)

    functions_pricing_dir = os.path.join(project_root, 'functions', 'src', 'modules', 'pricing')
    os.makedirs(functions_pricing_dir, exist_ok=True)
    functions_weights_path = os.path.join(functions_pricing_dir, 'defaultPricingWeights.json')
    with open(functions_weights_path, 'w') as f:
        json.dump(weights_artifact, f, indent=2)

    print(f"✅ Exported JSON weights ({version_tag}) to:\n  - {dist_weights_path}\n  - {functions_weights_path}")
    publish_weights_to_firestore(weights_artifact)
    return weights_artifact


if __name__ == '__main__':
    run_extensive_training()
