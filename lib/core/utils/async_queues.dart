import 'dart:async';
import 'dart:collection';

/// Fixed-capacity circular FIFO queue that drops the oldest entry on overflow.
class BoundedRingQueue<T> {
  final int capacity;
  final Queue<T> _queue = Queue<T>();

  BoundedRingQueue({this.capacity = 64})
      : assert(capacity > 0, 'capacity must be positive');

  int get length => _queue.length;
  bool get isEmpty => _queue.isEmpty;
  bool get isNotEmpty => _queue.isNotEmpty;

  T? get peek => _queue.isEmpty ? null : _queue.first;

  void enqueue(T item) {
    if (_queue.length >= capacity) {
      _queue.removeFirst();
    }
    _queue.addLast(item);
  }

  T? dequeue() => _queue.isEmpty ? null : _queue.removeFirst();

  List<T> drain() {
    if (_queue.isEmpty) return const [];
    final items = _queue.toList(growable: false);
    _queue.clear();
    return items;
  }

  List<T> toList() => _queue.toList();

  void clear() => _queue.clear();
}

/// Per-key FIFO async execution queue ensuring concurrent mutations on the same
/// key (e.g. `rideId`) run strictly sequentially without racing or reordering.
class SerialAsyncQueue {
  final Map<String, Future<void>> _tails = <String, Future<void>>{};

  Future<T> enqueue<T>(String key, Future<T> Function() task) {
    final prev = _tails[key] ?? Future<void>.value();
    final completer = Completer<T>();

    final next = prev.catchError((Object _) {}).then((_) async {
      try {
        final res = await task();
        if (!completer.isCompleted) completer.complete(res);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });

    _tails[key] = next;
    next.whenComplete(() {
      if (identical(_tails[key], next)) {
        _tails.remove(key);
      }
    });
    return completer.future;
  }
}

/// Single-slot conflated async queue: while an in-flight task is running, only
/// the latest pending input is retained, superseding intermediate stale inputs.
class ConflatedTaskSlot<I, O> {
  Future<O> Function(I input)? _activeRunner;
  bool _isRunning = false;
  bool _hasPending = false;
  I? _pendingInput;
  Completer<O>? _pendingCompleter;

  bool get isRunning => _isRunning;

  void cancel() {
    _hasPending = false;
    _pendingInput = null;
    if (_pendingCompleter != null && !_pendingCompleter!.isCompleted) {
      _pendingCompleter!.completeError(const ConflatedSupersededException());
    }
    _pendingCompleter = null;
    _activeRunner = null;
  }

  Future<O> submit(I input, Future<O> Function(I input) runner) {
    _activeRunner = runner;
    if (!_isRunning) {
      return _execute(input, runner);
    }

    // Supersede any previously queued (unstarted) input
    if (_pendingCompleter != null && !_pendingCompleter!.isCompleted) {
      _pendingCompleter!.completeError(const ConflatedSupersededException());
    }
    final nextCompleter = Completer<O>();
    _pendingInput = input;
    _pendingCompleter = nextCompleter;
    _hasPending = true;
    return nextCompleter.future;
  }

  Future<O> _execute(I input, Future<O> Function(I input) runner) async {
    _isRunning = true;
    try {
      return await runner(input);
    } finally {
      _isRunning = false;
      if (_hasPending) {
        final nextInput = _pendingInput as I;
        final nextCompleter = _pendingCompleter!;
        final nextRunner = _activeRunner ?? runner;
        _hasPending = false;
        _pendingInput = null;
        _pendingCompleter = null;
        _execute(nextInput, nextRunner).then(
          (val) {
            if (!nextCompleter.isCompleted) nextCompleter.complete(val);
          },
          onError: (Object err, StackTrace st) {
            if (!nextCompleter.isCompleted) nextCompleter.completeError(err, st);
          },
        );
      }
    }
  }
}

class ConflatedSupersededException implements Exception {
  const ConflatedSupersededException();
  @override
  String toString() => 'ConflatedTaskSlot: superseded by newer input';
}
