/** How many elements Swift can send before JavaScript takes them. */
const window = 16;

/** What a stream needs from the library. */
export interface StreamSource {
  start(): void;
  addCredit(count: number): void;
  cancel(): void;
}

/**
 * The elements of a Swift `AsyncSequence`. Use it once, with `for await`.
 *
 * Swift starts at the first `next()`. It sends at most 16 elements before JavaScript takes them, so a slow loop also
 * stops the loop in Swift. Leaving the loop cancels the Swift task.
 */
export class SwiftStream<T> implements AsyncIterableIterator<T>, AsyncDisposable {
  private state: "new" | "active" | "ended" = "new";
  private readonly ready: T[] = [];
  private readonly waiting: PromiseWithResolvers<IteratorResult<T>>[] = [];
  private failure: { error: unknown } | null = null;
  private taken = 0;

  private readonly source: StreamSource;

  constructor(source: StreamSource) {
    this.source = source;
  }

  [Symbol.asyncIterator](): this {
    return this;
  }

  next(): Promise<IteratorResult<T>> {
    if (this.state === "new") {
      this.state = "active";
      try {
        this.source.start();
        this.source.addCredit(window);
      } catch (error) {
        this.end({ error });
      }
    }
    if (this.ready.length > 0) {
      const value = this.ready.shift() as T;
      this.countTaken();
      return Promise.resolve({ value, done: false });
    }
    if (this.state === "ended") {
      const failure = this.failure;
      this.failure = null;
      return failure ? Promise.reject(failure.error) : Promise.resolve({ value: undefined, done: true });
    }
    const waiter = Promise.withResolvers<IteratorResult<T>>();
    this.waiting.push(waiter);
    return waiter.promise;
  }

  return(): Promise<IteratorResult<T>> {
    if (this.state === "active") this.source.cancel();
    this.ready.length = 0;
    this.end(null);
    return Promise.resolve({ value: undefined, done: true });
  }

  async [Symbol.asyncDispose](): Promise<void> {
    await this.return();
  }

  /** For the library: one element came. Returns false if nobody wants it. */
  push(value: T): boolean {
    if (this.state !== "active") return false;
    const waiter = this.waiting.shift();
    if (waiter) {
      this.countTaken();
      waiter.resolve({ value, done: false });
    } else {
      this.ready.push(value);
    }
    return true;
  }

  /** For the library: no more elements come. Returns false if the stream already ended, so that nobody gets the error. */
  end(failure: { error: unknown } | null): boolean {
    if (this.state === "ended") return false;
    this.state = "ended";
    const waiters = this.waiting.splice(0);
    const first = failure ? waiters.shift() : undefined;
    if (first && failure) first.reject(failure.error);
    else this.failure = failure;
    for (const waiter of waiters) waiter.resolve({ value: undefined, done: true });
    return true;
  }

  private countTaken(): void {
    this.taken++;
    if (this.state !== "active" || this.taken < window / 2) return;
    this.source.addCredit(this.taken);
    this.taken = 0;
  }
}
