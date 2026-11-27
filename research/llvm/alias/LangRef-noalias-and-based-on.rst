.. LLVM LangRef (release/20.x), two excerpts, verbatim.
..
.. Source: llvm/docs/LangRef.rst, llvm-project release/20.x, fetched 2026-11-28.
.. Keep the line numbers: they locate the excerpts in that revision.
..
.. 1. "noalias" parameter attribute, lines 1375-1397.
.. 2. Pointer Aliasing Rules: the closed derivation list for "based on", lines 3345-3361.
..
.. The list is the load-bearing part: getelementptr, bitcast, inttoptr, transitive. A load is not a
.. derivation, so a pointer value read back out of memory is not based on the pointer that was
.. stored there, even when the bits are the same address.

.. ---- 1. LangRef.rst:1375-1397 -------------------------------------------------------------

``noalias``
    This indicates that memory locations accessed via pointer values
    :ref:`based <pointeraliasing>` on the argument or return value are not also
    accessed, during the execution of the function, via pointer values not
    *based* on the argument or return value. This guarantee only holds for
    memory locations that are *modified*, by any means, during the execution of
    the function. If there are other accesses not based on the argument or
    return value, the behavior is undefined. The attribute on a return value
    also has additional semantics, as described below. Both the caller and the
    callee share the responsibility of ensuring that these requirements are
    met. For further details, please see the discussion of the NoAlias response
    in :ref:`alias analysis <Must, May,  or No>`.

    Note that this definition of ``noalias`` is intentionally similar
    to the definition of ``restrict`` in C99 for function arguments.

    For function return values, C99's ``restrict`` is not meaningful,
    while LLVM's ``noalias`` is. Furthermore, the semantics of the ``noalias``
    attribute on return values are stronger than the semantics of the attribute
    when used on function arguments. On function return values, the ``noalias``
    attribute indicates that the function acts like a system memory allocation
    function, returning a pointer to allocated storage disjoint from the
    storage for any other object accessible to the caller.

.. ---- 2. LangRef.rst:3345-3361 -------------------------------------------------------------

A pointer value is *based* on another pointer value according to the
following rules:

-  A pointer value formed from a scalar ``getelementptr`` operation is *based* on
   the pointer-typed operand of the ``getelementptr``.
-  The pointer in lane *l* of the result of a vector ``getelementptr`` operation
   is *based* on the pointer in lane *l* of the vector-of-pointers-typed operand
   of the ``getelementptr``.
-  The result value of a ``bitcast`` is *based* on the operand of the
   ``bitcast``.
-  A pointer value formed by an ``inttoptr`` is *based* on all pointer
   values that contribute (directly or indirectly) to the computation of
   the pointer's value.
-  The "*based* on" relationship is transitive.

Note that this definition of *"based"* is intentionally similar to the
definition of *"based"* in C99, though it is slightly weaker.
