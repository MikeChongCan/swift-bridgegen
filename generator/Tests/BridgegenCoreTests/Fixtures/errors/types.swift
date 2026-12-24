@BridgeExport struct Generic<T> { var value: Int } // error: a generic struct
@BridgeExport struct Private {
    private var secret: Int // error: 'secret' is private
}
@BridgeExport struct Inferred {
    var value = 5 // error: needs a type annotation
}
@BridgeExport struct Constant {
    let version: Int = 1 // error: constant with a value
}
@BridgeExport struct CustomInit {
    var x: Int
    init(value: Int) { x = value } // error: remove the memberwise initializer
}
@BridgeExport struct WithMethod {
    var x: Int
    @BridgeExport func method() {} // error: cross the bridge as plain data
}
@BridgeExport struct Wrapped {
    @Published var x: Int // error: property wrappers
}
@BridgeExport struct String {} // error: name 'String' of a built-in type
@BridgeExport enum Empty {} // error: at least one case
@BridgeExport enum Conditional {
    case a
    #if DEBUG // error: '#if' in an exported enum
    case b
    #endif
}
struct Outer {
    @BridgeExport struct Inner {} // error: only top-level types
}
@BridgeExport class Base {}
@BridgeExport class Derived: Base {} // error: inheritance between exported classes
@BridgeExport class NotSendable {
    @BridgeExport func later() async {} // error: make 'NotSendable' Sendable or an actor
}
@BridgeExport func indirectUse(_ value: [Holder]) async {} // error: make 'NotSendable' Sendable or an actor
@BridgeExport struct Holder { var object: NotSendable? }
@BridgeExport class Members {
    @BridgeExport init?(a: Int) {} // error: failable
    @BridgeExport var inferred = 1 // error: needs a type annotation
    @BridgeExport var effect: Int { get async { 1 } } // error: with 'async' or 'throws'
    @BridgeExport subscript(i: Int) -> Int { 0 } // error: a subscript cannot
    @BridgeExport("other") func one() {}
    @BridgeExport var other: Int { 1 } // error: two members with the name 'other'
}
@BridgeExport class Failure: Error {} // error: a struct or an enum, not a class
