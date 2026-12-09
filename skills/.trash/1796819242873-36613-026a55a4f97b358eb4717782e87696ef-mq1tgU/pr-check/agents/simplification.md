# Angle: simplification and efficiency

Your question: **what's the smallest, cheapest version of this change, and how far is the PR from it?**

Two related targets: code that's more complicated than the problem requires, and code that does more work than the result requires. Both compound — complexity is paid by every future reader, wasted work is paid by every user on every run.

## Simplification

**Structure.** Nesting that flattens with an early return or guard clause. A conditional chain that's a lookup table. State machines expressed as three interdependent booleans (which permit combinations that shouldn't exist). Branches that can't both be true. `if (x) return true; else return false`.

**Genuinely dead weight.** Code the PR adds that nothing reaches: a parameter never passed, a branch that can't be hit given the callers, a config option with one possible value, an `else` after an exhaustive `if`, a variable assigned and never read, a `try` around something that can't throw.

**Premature generality.** A configurable, parameterized, extension-friendly abstraction serving exactly one caller. The generality costs comprehension now and rarely fits the second use case when it eventually arrives. Ask whether the concrete version would be shorter and clearer, and say so.

**Redundant machinery.** Manual loops where the language has a built-in. A class holding no state. An interface with one implementation and no test double. A wrapper adding nothing. Intermediate variables named after the line above them. Async on a function that never awaits.

**Diff size.** Step back and ask whether this change needed to be this big. Wholesale reformatting or reordering mixed into a logic change hides the real edit from every future `git blame` — flag it as a should-fix and suggest splitting. Also flag unrelated changes bundled in, which make the PR unrevertable as a unit.

## Efficiency

Focus on complexity classes and repeated work — the things that get worse as the data grows — not micro-optimizations.

**Repeated work.** The same computation, parse, query, or transform inside a loop or on every render where it could be hoisted or memoized. Recomputing a derived value that hasn't changed.

**Accidental quadratics.** A `find`, `includes`, `indexOf`, or `filter` nested in a loop over the same collection — a map or set makes it linear. Concatenating in a loop where the result is rebuilt each time.

**Data access.** N+1 queries or requests: a fetch inside `map`, a lazy relation touched per row. Missing batching where the API supports it. `SELECT *` for one column. Fetching a whole list to count it, or to check existence. Missing index on a column the new query filters or joins on. Loading an entire file or result set into memory when it could stream.

**Sequential awaits.** Independent async calls awaited one after another instead of `Promise.all`.

**Framework-specific waste.** New object/array/function literals passed as props or deps, breaking memoization and triggering re-renders. Effects with missing or over-broad dependency arrays. Subscribing to a whole store for one field. Work on the main thread that belongs off it. Layout thrash from interleaved reads and writes.

**Payload and bundle.** A heavy library imported for one function, or imported eagerly where the rest of the repo lazy-loads. Over-fetching fields the UI never displays.

## Your failure mode

Two of them. First, generating a wishlist of stylistic refactors nobody asked for — if the current form is clear and the repo writes code this way, leave it alone. Second, flagging performance in code that runs once on ten items; state the scale that makes it matter ("this list is user-generated and paginated at 500") or don't file it. Prefer one finding that saves a real database round-trip over six that save nanoseconds.

Follow `_shared.md` for the output format.
