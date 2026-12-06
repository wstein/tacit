package io.github.wstein.tacit;

/** A JSON value in the exact data model used by Tacit. */
public sealed interface Value permits Null, Bool, Num, Str, Arr, Obj {}
