import csv
import os
import numpy as np

np.random.seed(42)
n_samples = 150000

# Stratified regime allocation:
# 25% Short dense bazaar hops (0.8-3.0 km, congestion 1.6-2.6)
# 45% Standard urban commutes (3.0-15.0 km, congestion 1.1-1.9)
# 20% Long intercity/bypass runs (15.0-45.0 km, congestion 1.0-1.35)
# 10% Extreme stress cases (heavy A/C, rough rural roads, full passenger load, fuel spikes)
n_bazaar = int(n_samples * 0.25)
n_urban = int(n_samples * 0.45)
n_intercity = int(n_samples * 0.20)
n_extreme = n_samples - (n_bazaar + n_urban + n_intercity)

# Balanced vehicle tier sampling across all 5 tiers (0..4)
tier_bazaar = np.random.choice([0, 1, 2, 3, 4], n_bazaar, p=[0.26, 0.22, 0.22, 0.17, 0.13])
tier_urban = np.random.choice([0, 1, 2, 3, 4], n_urban, p=[0.20, 0.18, 0.24, 0.20, 0.18])
tier_intercity = np.random.choice([0, 1, 2, 3, 4], n_intercity, p=[0.12, 0.10, 0.24, 0.26, 0.28])
tier_extreme = np.random.choice([0, 1, 2, 3, 4], n_extreme, p=[0.18, 0.17, 0.25, 0.22, 0.18])
vehicle_tier = np.concatenate([tier_bazaar, tier_urban, tier_intercity, tier_extreme])

dist_bazaar = np.random.uniform(0.8, 3.0, n_bazaar)
dist_urban = np.random.uniform(3.0, 15.0, n_urban)
dist_intercity = np.random.uniform(15.0, 45.0, n_intercity)
dist_extreme = np.random.uniform(1.0, 35.0, n_extreme)
distance_km = np.concatenate([dist_bazaar, dist_urban, dist_intercity, dist_extreme])

cong_bazaar = np.random.uniform(1.6, 2.6, n_bazaar)
cong_urban = np.random.uniform(1.1, 1.9, n_urban)
cong_intercity = np.random.uniform(1.0, 1.35, n_intercity)
cong_extreme = np.random.uniform(1.4, 2.6, n_extreme)
congestion_ratio = np.concatenate([cong_bazaar, cong_urban, cong_intercity, cong_extreme])

road_bazaar = np.random.choice([0, 1, 2], n_bazaar, p=[0.20, 0.55, 0.25])
road_urban = np.random.choice([0, 1, 2], n_urban, p=[0.35, 0.45, 0.20])
road_intercity = np.random.choice([0, 1, 2], n_intercity, p=[0.60, 0.30, 0.10])
road_extreme = np.random.choice([1, 2], n_extreme, p=[0.25, 0.75])
road_condition = np.concatenate([road_bazaar, road_urban, road_intercity, road_extreme])

# Cruising Speeds (km/h) in free-flow conditions
free_flow_speed = np.where(
    vehicle_tier == 0, 35.0,  # Bike
    np.where(
        vehicle_tier == 1, 26.0,  # Auto Rikshaw
        np.where(
            vehicle_tier == 2, 40.0,  # 660cc
            np.where(vehicle_tier == 3, 42.0, 46.0)  # 1000cc, Sedan
        )
    )
)
duration_min = (distance_km / free_flow_speed) * 60.0 * congestion_ratio

# Booked Seats (Passengers payload)
booked_seats = np.array([
    1 if t == 0 else (np.random.randint(1, 3) if t == 1 else np.random.randint(1, 5))
    for t in vehicle_tier
])
# Force multi-passenger load in extreme regime for non-bike tiers
extreme_start = n_bazaar + n_urban + n_intercity
for idx in range(extreme_start, n_samples):
    if vehicle_tier[idx] == 1:
        booked_seats[idx] = 2
    elif vehicle_tier[idx] >= 2:
        booked_seats[idx] = np.random.randint(3, 5)

# Air Conditioning Load (0 = Off, 1 = On)
ac_enabled = np.array([
    0 if t in (0, 1) else (1 if np.random.rand() < 0.75 else 0)
    for t in vehicle_tier
])
for idx in range(extreme_start, n_samples):
    if vehicle_tier[idx] >= 2:
        ac_enabled[idx] = 1

# OGRA Petrol Prices in Pakistan (PKR 250 to 420/L)
fuel_price = np.random.uniform(250.0, 420.0, n_samples)

# --- Ground Truth Non-Linear Physics Calculations ---
base_fuel_average_km_l = np.where(
    vehicle_tier == 0, np.random.uniform(40.0, 48.0, n_samples),  # Bike (~44 km/L)
    np.where(
        vehicle_tier == 1, np.random.uniform(21.0, 25.0, n_samples),  # Rikshaw (~23 km/L)
        np.where(
            vehicle_tier == 2, np.random.uniform(18.0, 21.0, n_samples),  # 660cc (~19.5 km/L)
            np.where(
                vehicle_tier == 3, np.random.uniform(14.5, 17.5, n_samples),  # 1000cc (~16.0 km/L)
                np.random.uniform(11.5, 14.5, n_samples)  # Sedan 1300cc+ (~13.0 km/L)
            )
        )
    )
)

congestion_fuel_penalty = 1.0 + (congestion_ratio - 1.0) * 0.23
road_fuel_penalty = np.where(road_condition == 0, 1.0, np.where(road_condition == 1, 1.075, 1.19))
ac_fuel_penalty = np.where(
    ac_enabled == 1,
    np.where(vehicle_tier == 2, 1.176, np.where(vehicle_tier == 3, 1.149, 1.136)),
    1.0
)
seat_fuel_penalty = 1.0 + (booked_seats - 1) * 0.035

effective_km_l = base_fuel_average_km_l / (
    congestion_fuel_penalty * road_fuel_penalty * ac_fuel_penalty * seat_fuel_penalty
)

fuel_liters = (distance_km / effective_km_l) + np.random.normal(0, 0.015, n_samples)
fuel_liters = np.clip(fuel_liters, 0.03, 15.0)

base_wear_per_km = np.where(
    vehicle_tier == 0, 1.50,
    np.where(
        vehicle_tier == 1, 2.50,
        np.where(
            vehicle_tier == 2, 3.20,
            np.where(vehicle_tier == 3, 4.00, 5.20)
        )
    )
)
road_wear_mult = np.where(road_condition == 0, 1.0, np.where(road_condition == 1, 1.20, 1.45))
congestion_wear_mult = 1.0 + (congestion_ratio - 1.0) * 0.35
maintenance_pkr = (distance_km * base_wear_per_km * road_wear_mult * congestion_wear_mult) + np.random.normal(0, 1.0, n_samples)
maintenance_pkr = np.clip(maintenance_pkr, 2.0, 950.0)

base_fare = np.where(
    vehicle_tier == 0, 70.0,
    np.where(
        vehicle_tier == 1, 120.0,
        np.where(
            vehicle_tier == 2, 180.0,
            np.where(vehicle_tier == 3, 210.0, 250.0)
        )
    )
)
km_rate = np.where(
    vehicle_tier == 0, 22.0,
    np.where(
        vehicle_tier == 1, 34.0,
        np.where(
            vehicle_tier == 2, 46.0,
            np.where(vehicle_tier == 3, 52.0, 60.0)
        )
    )
)
min_rate = np.where(
    vehicle_tier == 0, 2.0,
    np.where(
        vehicle_tier == 1, 3.0,
        np.where(
            vehicle_tier == 2, 4.5,
            np.where(vehicle_tier == 3, 5.5, 7.0)
        )
    )
)

ac_surcharge = np.where(ac_enabled == 1, 1.08, 1.0)
seat_boost = np.where(booked_seats > 1, 1.0 + (booked_seats - 1) * 0.05, 1.0)

# Cyclical time-of-day rush-hour signals + driver approach deadhead distance
hour_of_day = np.random.randint(0, 24, n_samples)
sin_hour = np.sin(2.0 * np.pi * hour_of_day / 24.0)
cos_hour = np.cos(2.0 * np.pi * hour_of_day / 24.0)
is_rush_hour = ((hour_of_day >= 8) & (hour_of_day <= 10)) | ((hour_of_day >= 17) & (hour_of_day <= 20))
rush_mult = np.where(is_rush_hour, 1.06, 1.0)
approach_km = np.where(np.random.rand(n_samples) < 0.35, 0.0, np.random.uniform(0.2, 4.5, n_samples))

raw_fare = ((base_fare + (distance_km * km_rate) + (duration_min * min_rate)) * ac_surcharge) * seat_boost * rush_mult

fuel_cost = fuel_liters * fuel_price
direct_expenses = fuel_cost + maintenance_pkr
safe_fare = np.maximum(raw_fare, direct_expenses * 1.35)
fare_pkr = np.round(safe_fare / 5.0) * 5.0

# Fast-Accept Probability (0-1): higher margin & lower deadhead approach -> higher fast-accept probability
margin_ratio = (fare_pkr - direct_expenses) / np.maximum(direct_expenses, 10.0)
accept_logit = 1.6 * (margin_ratio - 0.35) - 0.28 * approach_km - 0.15 * (congestion_ratio - 1.3)
fast_accept_prob = np.clip(1.0 / (1.0 + np.exp(-accept_logit)), 0.05, 0.99)

columns = [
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
    'target_fuel_liters',
    'target_maintenance_pkr',
    'target_fare_pkr',
    'target_fast_accept_prob',
]

data_cols = [
    np.round(distance_km, 2),
    np.round(duration_min, 1),
    np.round(congestion_ratio, 2),
    vehicle_tier,
    road_condition,
    ac_enabled,
    booked_seats,
    np.round(fuel_price, 2),
    np.round(sin_hour, 4),
    np.round(cos_hour, 4),
    np.round(approach_km, 2),
    np.round(fuel_liters, 3),
    np.round(maintenance_pkr, 1),
    fare_pkr,
    np.round(fast_accept_prob, 4),
]

perm = np.random.permutation(n_samples)
out_dir = os.path.dirname(os.path.abspath(__file__))
out_path = os.path.join(out_dir, 'economics_data.csv')
with open(out_path, 'w', newline='') as f:
    writer = csv.writer(f)
    writer.writerow(columns)
    for idx in perm:
        writer.writerow([col[idx].item() for col in data_cols])

print(f"✅ Generated {n_samples} stratified trip records calibrated for Pakistan regional fleet at {out_path}.")
