<!-- nytrix-doc: {"audience":"user","featured":false,"group":"spec","order":90,"summary":"Operator precedence, comparisons, arithmetic, assignment, and overload rules."} -->
# Operators

Operators cover arithmetic, comparison, logic, bitwise work, ternary selection,
coalescing, indexing, calls, and member access.

## Contents

- [Arithmetic and bitwise operations](#arithmetic)
- [Precedence](#precedence)
- [Custom operators](#custom-operators)

## Arithmetic

Operator spellings:

```ny
a + b
a - b
a * b
a / b
a % b
a ** b
a ^ b
```

## Rules

1. Parentheses override the precedence table; custom declarations never change
   precedence.
2. `**` is right-associative exponentiation; `^` is bitwise XOR.
3. `>>` is arithmetic for signed integers. Use `bshr` when the operation must
   fill with zero bits.
4. Nytrix has no wrapping `+%` or `*%` operators. Use checked helpers when
   signed overflow results or saturation are required.

Arithmetic operators work on numeric values that the active type and runtime
path accept. The value type and compiler mode choose overflow, widening, and
native-code behavior.

`**` is right-associative exponentiation, so `2 ** 3 ** 2` parses as
`2 ** (3 ** 2)`. `^` is bitwise XOR. The former exponentiation alias `^^`
is rejected with a migration hint.
Since legacy `^` power and modern `^` XOR are lexically indistinguishable,
migration requires an explicit dialect: `ny fmt --migrate-operators
--assume-legacy-operators path` converts legacy `^` power and `^^` XOR to
`**` and `^`. Without `--assume-legacy-operators`, the migration command
leaves ambiguous expressions unchanged. It preserves strings and comments;
for `.nshape` fixtures it rewrites only embedded `source ny` blocks.

Nytrix has no `+%` or `*%` wrapping operators. Unsigned arithmetic uses
the ordinary operators and wraps on overflow.
For signed 64-bit operations that need explicit overflow results or saturation,
use the checked helpers in [`core.math.checked`](../learn/numbers.md#integer-types).

## Bitwise and shift operations

`^` is bitwise XOR.

`>>` is an arithmetic right shift: it preserves the sign of negative integers.
A negative shift count leaves the value unchanged. For native signed 64-bit
values, a count of 64 or more yields the sign-fill value (`0` or `-1`); BigInt
values continue to shift at arbitrary precision. The `bshr` helper is a logical
right shift and fills with zero bits.

`/` and `%` on native integers follow C: division truncates toward zero and
the remainder takes the sign of the dividend (`-7 % 3 == -1`). BigInt `%`
is floored: the result takes the sign of the divisor (`Z(-7) % Z(3) == 2`), so
modular arithmetic such as `(a - b) % p` stays in `0..p-1` without a fix-up.
The split is deliberate: native integers keep the machine instruction's
semantics, and BigInt code is overwhelmingly modular arithmetic. Code that
mixes both should not depend on the sign of a negative remainder; use
`core.math.nt.mod(a, m)` for a non-negative residue of either kind.

## Precedence

Higher rows bind more tightly.

| Level | Operators | Associativity |
| --- | --- | --- |
| 13 | `**` | right |
| 12 | `*`, `/`, `%` | left |
| 11 | `+`, `-` | left |
| 10 | `<<`, `>>` | left |
| 9 | `<`, `<=`, `>`, `>=`, `lo..hi` range | left |
| 8 | `==`, `!=` | left |
| 7 | `&` | left |
| 6 | `^` | left |
| 5 | `\|` | left |
| 4 | `&&` | left |
| 3 | `??` | left |
| 2 | `\|\|` | left |
| 1 | `a \|> f` | left |
| - | `cond ? a : b`, assignment `=` and compound forms | right |

Consequences worth noting:

- Addition binds tighter than shifts, and shifts bind tighter than bitwise
  operations. `a & b + c` is `a & (b + c)`.
- Bitwise `&` binds more tightly than `^`, which binds more tightly than `|`.
  Equality binds more tightly than bitwise operators, so parenthesize a
  bitwise result when comparing it: `(flags & 1) != 0`.
- The range operator `..` binds with the ordering comparisons, so
  `1..n == 1..n` compares two range values.
- `??` binds between `&&` and `||`, looser than `==`: `x == y ?? z` parses as
  `(x == y) ?? z`.
- Ternary and assignment are loosest. `a ? b : c = d` groups as
  `a ? b : (c = d)`.

Parentheses override any of these rules:

```ny
use core

def grouped = (1 + 2) * 3
def masked = (5 & 1) != 0
def selected = false ? 1 : (nil ?? 4)

assert(grouped == 9 && masked && selected == 4,
       "parentheses make expression grouping explicit")
```

## Custom operators

Operator overloading binds a fixed spelling (such as `+`) to a **target function**
for a `(left type, right type)` pair. Precedence never changes.

Declare custom operators on a type with an `impl` block (left operand type is the
impl owner). Full grammar, top-level declarations, and trait-adjacent rules are
in [Traits and impl](traits.md).

```ny
use core

impl Meter {
   fn add(self left, self right) self {
      Meter({"value": int(left.get("value", 0)) +
                    int(right.get("value", 0))})
   }
   operator + self self = add
}

def Meter left = Meter({"value": 19})
def Meter right = Meter({"value": 23})
def Meter total = left + right
assert(int(total.get("value", 0)) == 42,
       "the operator uses its declared target")
```

The operator body is a named function. The return type follows the right
operand type, as it does in function signatures. Older declarations with a
colon separator remain accepted during migration.

## Related

- [Syntax](syntax.md) for source spelling.
- [Values](values.md) for equality and representation.
- [Types](types.md) for numeric and native type constraints.
- [Control Flow](control-flow.md) for `if`, loops, and `match`.
