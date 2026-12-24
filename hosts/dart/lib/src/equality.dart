/// Equality by value for the collections that cross the bridge.
bool deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Set && b is Set) return a.length == b.length && a.containsAll(b);
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.entries.every(
          (entry) =>
              b.containsKey(entry.key) && deepEquals(entry.value, b[entry.key]),
        );
  }
  return a == b;
}

int deepHash(Object? value) => switch (value) {
  List() => Object.hashAll(value.map(deepHash)),
  Set() => Object.hashAllUnordered(value),
  Map() => Object.hashAllUnordered(
    value.entries.map((e) => Object.hash(e.key, deepHash(e.value))),
  ),
  _ => value.hashCode,
};
