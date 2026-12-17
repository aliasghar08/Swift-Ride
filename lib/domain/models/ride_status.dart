enum RideStatus {
  requested,
  accepted,
  driverArrived,
  inProgress,
  completed,
  cancelled,
  expired;

  static RideStatus fromString(String? val) {
    switch (val?.toUpperCase()) {
      case 'ACCEPTED':
      case 'ARRIVING':
        return RideStatus.accepted;
      case 'DRIVER_ARRIVED':
        return RideStatus.driverArrived;
      case 'IN_PROGRESS':
        return RideStatus.inProgress;
      case 'COMPLETED':
        return RideStatus.completed;
      case 'CANCELLED':
        return RideStatus.cancelled;
      case 'EXPIRED':
        return RideStatus.expired;
      default:
        return RideStatus.requested;
    }
  }

  String toDbString() {
    switch (this) {
      case RideStatus.requested:
        return 'REQUESTED';
      case RideStatus.accepted:
        return 'ACCEPTED';
      case RideStatus.driverArrived:
        return 'DRIVER_ARRIVED';
      case RideStatus.inProgress:
        return 'IN_PROGRESS';
      case RideStatus.completed:
        return 'COMPLETED';
      case RideStatus.cancelled:
        return 'CANCELLED';
      case RideStatus.expired:
        return 'EXPIRED';
    }
  }

  String get displayName {
    switch (this) {
      case RideStatus.requested:
        return 'Finding Drivers';
      case RideStatus.accepted:
        return 'Driver En Route';
      case RideStatus.driverArrived:
        return 'Driver Arrived';
      case RideStatus.inProgress:
        return 'On Trip';
      case RideStatus.completed:
        return 'Completed';
      case RideStatus.cancelled:
        return 'Cancelled';
      case RideStatus.expired:
        return 'Expired';
    }
  }

  /// Directed Acyclic Graph (DAG) of valid ride lifecycle transitions.
  static const Map<RideStatus, Set<RideStatus>> validTransitions = {
    RideStatus.requested: {
      RideStatus.accepted,
      RideStatus.cancelled,
      RideStatus.expired,
    },
    RideStatus.accepted: {
      RideStatus.driverArrived,
      RideStatus.inProgress,
      RideStatus.cancelled,
    },
    RideStatus.driverArrived: {RideStatus.inProgress, RideStatus.cancelled},
    RideStatus.inProgress: {RideStatus.completed, RideStatus.cancelled},
    RideStatus.completed: <RideStatus>{},
    RideStatus.cancelled: <RideStatus>{},
    RideStatus.expired: <RideStatus>{},
  };

  /// Returns `true` iff transitioning from [this] to [next] is a valid DAG edge.
  bool canTransitionTo(RideStatus next) =>
      validTransitions[this]?.contains(next) ?? false;
}

/// Directed Acyclic Graph (DAG) of valid driver offer lifecycle transitions.
class OfferStatusDag {
  OfferStatusDag._();

  static const Map<String, Set<String>> validTransitions = {
    'PENDING': {'ACCEPTED', 'REJECTED', 'EXPIRED'},
    'ACCEPTED': <String>{},
    'REJECTED': <String>{},
    'EXPIRED': <String>{},
  };

  static bool canTransition(String from, String to) =>
      validTransitions[from.toUpperCase()]?.contains(to.toUpperCase()) ?? false;
}
