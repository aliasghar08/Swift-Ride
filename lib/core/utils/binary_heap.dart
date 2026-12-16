/// Generic comparator-driven binary heap supporting both Min-Heap and Max-Heap
/// modes in O(log N) push/pop and O(1) peek.
class BinaryHeap<T> {
  final int Function(T a, T b) _compare;
  final List<T> _data = <T>[];

  BinaryHeap(this._compare);

  int get length => _data.length;
  bool get isEmpty => _data.isEmpty;
  bool get isNotEmpty => _data.isNotEmpty;

  T get peek {
    if (_data.isEmpty) {
      throw StateError('Cannot peek an empty BinaryHeap');
    }
    return _data.first;
  }

  void clear() => _data.clear();

  List<T> toUnorderedList() => List<T>.unmodifiable(_data);

  void push(T value) {
    _data.add(value);
    _siftUp(_data.length - 1);
  }

  T pop() {
    if (_data.isEmpty) {
      throw StateError('Cannot pop from an empty BinaryHeap');
    }
    final top = _data.first;
    final last = _data.removeLast();
    if (_data.isNotEmpty) {
      _data[0] = last;
      _siftDown(0);
    }
    return top;
  }

  /// Replaces the root element with [value] and restores heap order in O(log N).
  T replaceTop(T value) {
    if (_data.isEmpty) {
      _data.add(value);
      return value;
    }
    final top = _data.first;
    _data[0] = value;
    _siftDown(0);
    return top;
  }

  /// Returns the top [k] elements according to [compare] (smallest-first) in
  /// O(N log K) time and O(K) memory using a bounded Max-Heap.
  static List<T> topK<T>(
    Iterable<T> items,
    int k,
    int Function(T a, T b) compare,
  ) {
    if (k <= 0) return <T>[];
    // Max-heap: largest among the K smallest sits at the root
    final maxHeap = BinaryHeap<T>((a, b) => compare(b, a));
    for (final item in items) {
      if (maxHeap.length < k) {
        maxHeap.push(item);
      } else if (compare(item, maxHeap.peek) < 0) {
        maxHeap.replaceTop(item);
      }
    }
    final result = List<T>.from(maxHeap._data)..sort(compare);
    return result;
  }

  void _siftUp(int index) {
    var idx = index;
    while (idx > 0) {
      final parent = (idx - 1) >> 1;
      if (_compare(_data[idx], _data[parent]) >= 0) break;
      final tmp = _data[idx];
      _data[idx] = _data[parent];
      _data[parent] = tmp;
      idx = parent;
    }
  }

  void _siftDown(int index) {
    var idx = index;
    final n = _data.length;
    while (true) {
      final left = (idx << 1) + 1;
      final right = left + 1;
      var smallest = idx;
      if (left < n && _compare(_data[left], _data[smallest]) < 0) {
        smallest = left;
      }
      if (right < n && _compare(_data[right], _data[smallest]) < 0) {
        smallest = right;
      }
      if (smallest == idx) break;
      final tmp = _data[idx];
      _data[idx] = _data[smallest];
      _data[smallest] = tmp;
      idx = smallest;
    }
  }
}
