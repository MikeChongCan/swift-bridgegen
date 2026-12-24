import { SwiftBridgeError } from "./errors.ts";
import type { Library } from "./library.ts";

const finalizers = new FinalizationRegistry<{ library: Library; pointer: number }>(({ library, pointer }) =>
  library.release(pointer),
);

/** A generated class. Its constructor can be private. */
export type ObjectType<T extends SwiftObject> = Function & { prototype: T };

/**
 * A reference to a Swift object.
 *
 * `dispose()` (or `using`) releases it now. Without it, a finalizer releases it some time after garbage collection.
 */
export abstract class SwiftObject implements Disposable {
  private library!: Library;
  private pointer!: number | null;

  protected constructor(library: Library, pointer: number) {
    SwiftObject.attach(this, library, pointer);
  }

  private static attach(object: SwiftObject, library: Library, pointer: number): void {
    object.library = library;
    object.pointer = pointer;
    finalizers.register(object, { library, pointer }, object);
  }

  /** For generated code: makes a wrapper without a call of the constructor, which would make a new Swift object. */
  static adopt<T extends SwiftObject>(type: ObjectType<T>, library: Library, pointer: number): T {
    const object = Object.create(type.prototype) as T;
    SwiftObject.attach(object, library, pointer);
    return object;
  }

  get isDisposed(): boolean {
    return this.pointer === null;
  }

  /** For generated code. */
  pointerFor(library: Library): number {
    if (this.pointer === null) throw new Error(`${this.constructor.name} is disposed`);
    if (this.library !== library) {
      throw new SwiftBridgeError(`${this.constructor.name} belongs to a library that was closed`);
    }
    return this.pointer;
  }

  /** Swift can return the same object more than once. Each time JavaScript gets a new wrapper. */
  isSameObject(other: SwiftObject): boolean {
    return this === other || (this.pointer !== null && this.pointer === other.pointer);
  }

  /** The text in error messages. The fields are for the bridge only. */
  toJSON(): string {
    return this.constructor.name;
  }

  dispose(): void {
    if (this.pointer === null) return;
    const pointer = this.pointer;
    this.pointer = null;
    finalizers.unregister(this);
    this.library.release(pointer);
  }

  [Symbol.dispose](): void {
    this.dispose();
  }
}
