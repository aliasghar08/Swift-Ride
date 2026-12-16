/**
 * Generic comparator-driven binary heap supporting Min-Heap and Max-Heap modes
 * in O(log N) push/pop and O(1) peek.
 */
export class BinaryHeap<T> {
  private readonly data: T[] = [];

  constructor(private readonly compare: (a: T, b: T) => number) {}

  get length(): number {
    return this.data.length;
  }

  get isEmpty(): boolean {
    return this.data.length === 0;
  }

  peek(): T | undefined {
    return this.data[0];
  }

  push(value: T): void {
    this.data.push(value);
    this.siftUp(this.data.length - 1);
  }

  pop(): T | undefined {
    if (this.data.length === 0) return undefined;
    const top = this.data[0];
    const last = this.data.pop()!;
    if (this.data.length > 0) {
      this.data[0] = last;
      this.siftDown(0);
    }
    return top;
  }

  replaceTop(value: T): T {
    if (this.data.length === 0) {
      this.data.push(value);
      return value;
    }
    const top = this.data[0];
    this.data[0] = value;
    this.siftDown(0);
    return top;
  }

  /**
   * Selects the top `k` elements according to `compare` (smallest-first) in
   * O(N log K) time and O(K) memory using a bounded Max-Heap.
   */
  static topK<T>(
    items: Iterable<T>,
    k: number,
    compare: (a: T, b: T) => number
  ): T[] {
    if (k <= 0) return [];
    const maxHeap = new BinaryHeap<T>((a, b) => compare(b, a));
    for (const item of items) {
      if (maxHeap.length < k) {
        maxHeap.push(item);
      } else {
        const root = maxHeap.peek()!;
        if (compare(item, root) < 0) {
          maxHeap.replaceTop(item);
        }
      }
    }
    return [...maxHeap.data].sort(compare);
  }

  private siftUp(index: number): void {
    let idx = index;
    while (idx > 0) {
      const parent = (idx - 1) >> 1;
      if (this.compare(this.data[idx], this.data[parent]) >= 0) break;
      [this.data[idx], this.data[parent]] = [this.data[parent], this.data[idx]];
      idx = parent;
    }
  }

  private siftDown(index: number): void {
    let idx = index;
    const n = this.data.length;
    while (true) {
      const left = (idx << 1) + 1;
      const right = left + 1;
      let smallest = idx;
      if (left < n && this.compare(this.data[left], this.data[smallest]) < 0) {
        smallest = left;
      }
      if (right < n && this.compare(this.data[right], this.data[smallest]) < 0) {
        smallest = right;
      }
      if (smallest === idx) break;
      [this.data[idx], this.data[smallest]] = [this.data[smallest], this.data[idx]];
      idx = smallest;
    }
  }
}
