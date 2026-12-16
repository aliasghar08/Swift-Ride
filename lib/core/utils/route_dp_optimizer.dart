import '../../domain/models/location_point_model.dart';
import 'geohash_util.dart';

class TransitOptimizationResult {
  final List<LocationPoint> optimizedStops;
  final double originalCostKm;
  final double optimizedCostKm;
  final double savedDistanceKm;
  final bool isAlreadyOptimal;

  const TransitOptimizationResult({
    required this.optimizedStops,
    required this.originalCostKm,
    required this.optimizedCostKm,
    required this.savedDistanceKm,
    required this.isAlreadyOptimal,
  });
}

class PoolLegWaypointPair {
  final String rideId;
  final LocationPoint pickup;
  final LocationPoint dropoff;
  final bool pickupCompleted;

  const PoolLegWaypointPair({
    required this.rideId,
    required this.pickup,
    required this.dropoff,
    this.pickupCompleted = false,
  });
}

class PoolWaypointNode {
  final String rideId;
  final String type; // 'pickup' | 'dropoff'
  final LocationPoint point;

  const PoolWaypointNode({
    required this.rideId,
    required this.type,
    required this.point,
  });
}

class PoolDpResult {
  final List<PoolWaypointNode> orderedWaypoints;
  final double totalDistanceKm;

  const PoolDpResult({
    required this.orderedWaypoints,
    required this.totalDistanceKm,
  });
}

/// Held-Karp Bitmask Dynamic Programming optimizers for multi-stop transit
/// ordering and precedence-constrained shared-pool waypoint sequencing.
class RouteDpOptimizer {
  RouteDpOptimizer._();

  /// Computes the optimal intermediate stop order from [pickup] to [dropoff]
  /// using Held-Karp Bitmask DP (`O(k^2 * 2^k)`).
  static TransitOptimizationResult optimizeTransitStops({
    required LocationPoint pickup,
    required LocationPoint dropoff,
    required List<LocationPoint> stops,
  }) {
    final k = stops.length;
    if (k <= 1) {
      double cost = 0.0;
      if (k == 0) {
        cost = GeohashUtil.distanceKm(
          pickup.latitude,
          pickup.longitude,
          dropoff.latitude,
          dropoff.longitude,
        );
      } else {
        cost = GeohashUtil.distanceKm(
              pickup.latitude,
              pickup.longitude,
              stops.first.latitude,
              stops.first.longitude,
            ) +
            GeohashUtil.distanceKm(
              stops.first.latitude,
              stops.first.longitude,
              dropoff.latitude,
              dropoff.longitude,
            );
      }
      return TransitOptimizationResult(
        optimizedStops: List<LocationPoint>.unmodifiable(stops),
        originalCostKm: cost,
        optimizedCostKm: cost,
        savedDistanceKm: 0.0,
        isAlreadyOptimal: true,
      );
    }

    // Nodes: 0..k-1 = intermediate stops, k = pickup, k+1 = dropoff
    final n = k + 2;
    final allNodes = <LocationPoint>[...stops, pickup, dropoff];
    final cost = List.generate(
      n,
      (_) => List<double>.filled(n, 0.0),
    );
    for (int i = 0; i < n; i++) {
      for (int j = i + 1; j < n; j++) {
        final d = GeohashUtil.distanceKm(
          allNodes[i].latitude,
          allNodes[i].longitude,
          allNodes[j].latitude,
          allNodes[j].longitude,
        );
        cost[i][j] = d;
        cost[j][i] = d;
      }
    }

    // Original sequential cost: pickup -> stops[0] -> ... -> stops[k-1] -> dropoff
    double originalCost = cost[k][0];
    for (int i = 0; i < k - 1; i++) {
      originalCost += cost[i][i + 1];
    }
    originalCost += cost[k - 1][k + 1];

    // Bitmask DP over subsets of [0..k-1]
    final fullMask = (1 << k) - 1;
    final dp = List.generate(
      1 << k,
      (_) => List<double>.filled(k, double.infinity),
    );
    final parent = List.generate(
      1 << k,
      (_) => List<int>.filled(k, -1),
    );

    for (int j = 0; j < k; j++) {
      dp[1 << j][j] = cost[k][j];
    }

    for (int mask = 1; mask <= fullMask; mask++) {
      for (int last = 0; last < k; last++) {
        if ((mask & (1 << last)) == 0) continue;
        final curCost = dp[mask][last];
        if (curCost.isInfinite) continue;

        for (int next = 0; next < k; next++) {
          if ((mask & (1 << next)) != 0) continue;
          final nextMask = mask | (1 << next);
          final candidate = curCost + cost[last][next];
          if (candidate < dp[nextMask][next]) {
            dp[nextMask][next] = candidate;
            parent[nextMask][next] = last;
          }
        }
      }
    }

    double bestTotal = double.infinity;
    int bestLast = 0;
    for (int last = 0; last < k; last++) {
      final total = dp[fullMask][last] + cost[last][k + 1];
      if (total < bestTotal) {
        bestTotal = total;
        bestLast = last;
      }
    }

    // Reconstruct optimal stop order
    final orderIndices = <int>[];
    int curMask = fullMask;
    int curNode = bestLast;
    while (curNode != -1) {
      orderIndices.add(curNode);
      final prev = parent[curMask][curNode];
      curMask &= ~(1 << curNode);
      curNode = prev;
    }
    final optimized = orderIndices.reversed.map((idx) => stops[idx]).toList();

    final saved = (originalCost - bestTotal) > 0.001
        ? (originalCost - bestTotal)
        : 0.0;
    var sameOrder = true;
    for (int i = 0; i < k; i++) {
      if (orderIndices[k - 1 - i] != i) {
        sameOrder = false;
        break;
      }
    }

    return TransitOptimizationResult(
      optimizedStops: List<LocationPoint>.unmodifiable(optimized),
      originalCostKm: originalCost,
      optimizedCostKm: bestTotal,
      savedDistanceKm: saved,
      isAlreadyOptimal: sameOrder || saved < 0.05,
    );
  }

  /// Precedence-constrained Bitmask DP for shared-pool pickup/dropoff sequencing.
  /// Enforces `pickup[r]` visited before `dropoff[r]` for every co-rider `r`.
  static PoolDpResult optimizePoolWaypoints({
    required double driverLat,
    required double driverLng,
    required List<PoolLegWaypointPair> pairs,
  }) {
    final nodes = <PoolWaypointNode>[];
    final pickupIndexForDropoff = <int, int>{};

    for (final pair in pairs) {
      int? pickupIdx;
      if (!pair.pickupCompleted) {
        pickupIdx = nodes.length;
        nodes.add(PoolWaypointNode(
          rideId: pair.rideId,
          type: 'pickup',
          point: pair.pickup,
        ));
      }
      final dropIdx = nodes.length;
      nodes.add(PoolWaypointNode(
        rideId: pair.rideId,
        type: 'dropoff',
        point: pair.dropoff,
      ));
      if (pickupIdx != null) {
        pickupIndexForDropoff[dropIdx] = pickupIdx;
      }
    }

    final m = nodes.length;
    if (m == 0) {
      return const PoolDpResult(orderedWaypoints: [], totalDistanceKm: 0.0);
    }

    // For > 5 pickup/dropoff pairs (m > 10), use O(m^2) Greedy Nearest-Feasible-Next
    // to avoid exponential 2^m memory/time growth while respecting precedence.
    if (m > 10) {
      final visited = List<bool>.filled(m, false);
      final ordered = <PoolWaypointNode>[];
      double totalKm = 0.0;
      double curLat = driverLat;
      double curLng = driverLng;

      for (int step = 0; step < m; step++) {
        int bestIdx = -1;
        double bestDist = double.infinity;
        for (int j = 0; j < m; j++) {
          if (visited[j]) continue;
          final reqPickup = pickupIndexForDropoff[j];
          if (reqPickup != null && !visited[reqPickup]) continue;
          final d = GeohashUtil.distanceKm(
            curLat,
            curLng,
            nodes[j].point.latitude,
            nodes[j].point.longitude,
          );
          if (d < bestDist) {
            bestDist = d;
            bestIdx = j;
          }
        }
        if (bestIdx == -1) break;
        visited[bestIdx] = true;
        ordered.add(nodes[bestIdx]);
        totalKm += bestDist;
        curLat = nodes[bestIdx].point.latitude;
        curLng = nodes[bestIdx].point.longitude;
      }

      return PoolDpResult(
        orderedWaypoints: ordered,
        totalDistanceKm: totalKm,
      );
    }

    final fromDriver = List<double>.generate(
      m,
      (i) => GeohashUtil.distanceKm(
        driverLat,
        driverLng,
        nodes[i].point.latitude,
        nodes[i].point.longitude,
      ),
    );
    final dist = List.generate(
      m,
      (i) => List<double>.generate(
        m,
        (j) => i == j
            ? 0.0
            : GeohashUtil.distanceKm(
                nodes[i].point.latitude,
                nodes[i].point.longitude,
                nodes[j].point.latitude,
                nodes[j].point.longitude,
              ),
      ),
    );

    final fullMask = (1 << m) - 1;
    final dp = List.generate(
      1 << m,
      (_) => List<double>.filled(m, double.infinity),
    );
    final parent = List.generate(
      1 << m,
      (_) => List<int>.filled(m, -1),
    );

    for (int j = 0; j < m; j++) {
      if (pickupIndexForDropoff.containsKey(j)) continue;
      dp[1 << j][j] = fromDriver[j];
    }

    for (int mask = 1; mask <= fullMask; mask++) {
      for (int last = 0; last < m; last++) {
        if ((mask & (1 << last)) == 0) continue;
        final curCost = dp[mask][last];
        if (curCost.isInfinite) continue;

        for (int next = 0; next < m; next++) {
          if ((mask & (1 << next)) != 0) continue;
          final reqPickup = pickupIndexForDropoff[next];
          if (reqPickup != null && (mask & (1 << reqPickup)) == 0) continue;

          final nextMask = mask | (1 << next);
          final candidate = curCost + dist[last][next];
          if (candidate < dp[nextMask][next]) {
            dp[nextMask][next] = candidate;
            parent[nextMask][next] = last;
          }
        }
      }
    }

    double bestTotal = double.infinity;
    int bestLast = 0;
    for (int last = 0; last < m; last++) {
      if (dp[fullMask][last] < bestTotal) {
        bestTotal = dp[fullMask][last];
        bestLast = last;
      }
    }

    final indices = <int>[];
    int curMask = fullMask;
    int cur = bestLast;
    while (cur != -1) {
      indices.add(cur);
      final prev = parent[curMask][cur];
      curMask &= ~(1 << cur);
      cur = prev;
    }

    return PoolDpResult(
      orderedWaypoints: indices.reversed.map((i) => nodes[i]).toList(),
      totalDistanceKm: bestTotal,
    );
  }
}
