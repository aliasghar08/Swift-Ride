import csv
import json
import os
from datetime import datetime
import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, TensorDataset

FEATURES = [
    'distance_km',
    'duration_min',
    'congestion_ratio',
    'vehicle_tier',
    'road_condition',
    'ac_enabled',
    'booked_seats',
    'fuel_price',
    'sin_hour',
    'cos_hour',
    'approach_km',
]
TARGETS = [
    'target_fuel_liters',
    'target_maintenance_pkr',
    'target_fare_pkr',
    'target_fast_accept_prob',
]

TIER_NAMES = {
    0: '0: Bike (70-125cc)',
    1: '1: Auto Rikshaw',
    2: '2: Car 660cc',
    3: '3: Car 1000cc',
    4: '4: Sedan 1300cc+',
}


class PricingDenseNet(nn.Module):
    """11 -> 128 -> 128 -> 64 -> 32 -> 4 pure-Dense ReLU network with He init."""

    def __init__(self, num_features: int, num_targets: int) -> None:
        super().__init__()
        self.layers_list = nn.ModuleList([
            nn.Linear(num_features, 128),
            nn.Linear(128, 128),
            nn.Linear(128, 64),
            nn.Linear(64, 32),
            nn.Linear(32, num_targets),
        ])
        for i, layer in enumerate(self.layers_list):
            if i < len(self.layers_list) - 1:
                nn.init.kaiming_normal_(layer.weight, nonlinearity='relu')
            else:
                nn.init.xavier_normal_(layer.weight)
            nn.init.zeros_(layer.bias)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        for i, layer in enumerate(self.layers_list):
            x = layer(x)
            if i < len(self.layers_list) - 1:
                x = torch.relu(x)
        return x


def load_csv_matrix(csv_path: str) -> tuple[np.ndarray, np.ndarray]:
    X_rows, y_rows = [], []
    with open(csv_path, 'r', newline='') as f:
        reader = csv.DictReader(f)
        for row in reader:
            X_rows.append([float(row[k]) for k in FEATURES])
            y_rows.append([float(row[k]) for k in TARGETS])
    return np.array(X_rows, dtype=np.float32), np.array(y_rows, dtype=np.float32)


def normalize_matrix(raw: np.ndarray, mins: np.ndarray, maxs: np.ndarray) -> np.ndarray:
    return (raw - mins) / (maxs - mins + 1e-7)


def denormalize_matrix(normed: np.ndarray, mins: np.ndarray, maxs: np.ndarray) -> np.ndarray:
    return normed * (maxs - mins + 1e-7) + mins


def run_extensive_training(
    version_tag: str = 'v3-11feat-150k',
    n_folds: int = 5,
    max_epochs: int = 24,
) -> dict:
    current_dir = os.path.dirname(os.path.abspath(__file__))
    csv_path = os.path.join(current_dir, 'economics_data.csv')
    project_root = os.path.abspath(os.path.join(current_dir, '..'))
    assets_ml_dir = os.path.join(project_root, 'assets', 'ml')
    os.makedirs(assets_ml_dir, exist_ok=True)

    if not os.path.exists(csv_path):
        raise FileNotFoundError(f'Could not find {csv_path}. Run generate_economics_data.py first.')

    X_raw, y_raw = load_csv_matrix(csv_path)
    print(f'Loaded {len(X_raw):,} training/evaluation samples ({len(FEATURES)} features -> {len(TARGETS)} targets).')

    np.random.seed(42)
    torch.manual_seed(42)

    shuffled_idx = np.random.permutation(len(X_raw))
    test_size = int(len(X_raw) * 0.10)
    test_idx = shuffled_idx[:test_size]
    cv_idx = shuffled_idx[test_size:]

    f_min = X_raw.min(axis=0)
    f_max = X_raw.max(axis=0)
    t_min = y_raw.min(axis=0)
    t_max = y_raw.max(axis=0)

    norm_params = {
        'features': {f: {'min': float(f_min[i]), 'max': float(f_max[i])} for i, f in enumerate(FEATURES)},
        'targets': {t: {'min': float(t_min[i]), 'max': float(t_max[i])} for i, t in enumerate(TARGETS)},
    }
    norm_path = os.path.join(assets_ml_dir, 'economics_normalization.json')
    with open(norm_path, 'w') as f:
        json.dump(norm_params, f, indent=2)

    X_cv = normalize_matrix(X_raw[cv_idx], f_min, f_max)
    y_cv = normalize_matrix(y_raw[cv_idx], t_min, t_max)
    X_test = normalize_matrix(X_raw[test_idx], f_min, f_max)
    y_test_raw = y_raw[test_idx]
    test_tiers = X_raw[test_idx, 3].astype(int)

    fold_indices = np.array_split(np.arange(len(X_cv)), n_folds)
    best_state = None
    best_val_mae = float('inf')
    best_fold = -1
    device = torch.device('cpu')

    for fold in range(n_folds):
        val_mask = np.zeros(len(X_cv), dtype=bool)
        val_mask[fold_indices[fold]] = True
        train_mask = ~val_mask

        train_loader = DataLoader(
            TensorDataset(torch.from_numpy(X_cv[train_mask]), torch.from_numpy(y_cv[train_mask])),
            batch_size=512,
            shuffle=True,
        )
        X_val_t = torch.from_numpy(X_cv[val_mask]).to(device)
        y_val_t = torch.from_numpy(y_cv[val_mask]).to(device)

        model = PricingDenseNet(len(FEATURES), len(TARGETS)).to(device)
        optimizer = torch.optim.AdamW(model.parameters(), lr=2.5e-3, weight_decay=1e-5)
        scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max_epochs, eta_min=1e-5)
        criterion = nn.HuberLoss(delta=0.02)

        fold_best_mae = float('inf')
        fold_best_state = None
        for _epoch in range(max_epochs):
            model.train()
            for bx, by in train_loader:
                optimizer.zero_grad()
                pred = model(bx)
                loss = criterion(pred, by)
                loss.backward()
                optimizer.step()
            scheduler.step()

            model.eval()
            with torch.no_grad():
                val_pred = model(X_val_t)
                val_mae = float(torch.mean(torch.abs(val_pred - y_val_t)).item())
                if val_mae < fold_best_mae:
                    fold_best_mae = val_mae
                    fold_best_state = {k: v.clone() for k, v in model.state_dict().items()}

        print(f'Fold {fold + 1}/{n_folds} best val_mae (normalized): {fold_best_mae:.6f}')
        if fold_best_mae < best_val_mae:
            best_val_mae = fold_best_mae
            best_state = fold_best_state
            best_fold = fold + 1

    assert best_state is not None
    best_model = PricingDenseNet(len(FEATURES), len(TARGETS)).to(device)
    best_model.load_state_dict(best_state)
    best_model.eval()

    with torch.no_grad():
        test_preds_norm = best_model(torch.from_numpy(X_test)).numpy()
    test_preds = denormalize_matrix(test_preds_norm, t_min, t_max)

    fuel_abs_err = np.abs(test_preds[:, 0] - y_test_raw[:, 0])
    maint_abs_err = np.abs(test_preds[:, 1] - y_test_raw[:, 1])
    fare_abs_err = np.abs(test_preds[:, 2] - y_test_raw[:, 2])
    accept_abs_err = np.abs(test_preds[:, 3] - y_test_raw[:, 3])
    fare_mape = (fare_abs_err / np.maximum(y_test_raw[:, 2], 1.0)) * 100.0

    overall_fuel_ml = float(np.mean(fuel_abs_err) * 1000.0)
    overall_maint = float(np.mean(maint_abs_err))
    overall_fare = float(np.mean(fare_abs_err))
    overall_accept = float(np.mean(accept_abs_err))
    overall_mape = float(np.mean(fare_mape))

    print(
        f'\n🏆 Selected Fold {best_fold} | Held-out Test ({len(X_test):,} trips): '
        f'Fuel MAE={overall_fuel_ml:.1f} mL | Maint MAE=PKR {overall_maint:.2f} | '
        f'Fare MAE=PKR {overall_fare:.2f} ({overall_mape:.2f}%) | AcceptProb MAE={overall_accept:.4f}'
    )

    layers_payload = []
    for i, layer in enumerate(best_model.layers_list):
        # Export weights as [in_dim, out_dim] to match TypeScript forwardPass (vec[i] * weights[i][j])
        w_t = layer.weight.detach().numpy().T
        b = layer.bias.detach().numpy()
        act_name = 'relu' if i < len(best_model.layers_list) - 1 else 'linear'
        layers_payload.append({
            'name': f'dense_{i}',
            'activation': act_name,
            'weights': np.round(w_t, 6).tolist(),
            'bias': np.round(b, 6).tolist(),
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
            'acceptProbMae': round(overall_accept, 4),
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

    print(f'✅ Exported JSON weights ({version_tag}) to:\n  - {dist_weights_path}\n  - {functions_weights_path}')
    return weights_artifact


if __name__ == '__main__':
    run_extensive_training()
