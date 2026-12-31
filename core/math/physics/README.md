# Physics queries

Use `broadphase` for moving body bounds and `trace` for casts against the
static triangle tree. Moving proxies include a margin and predicted motion.
A proxy hit gives a candidate body. For an exact contact, test its actual
shape before applying impulses or placing effects.

## Choosing a query

| Function in `core.math.physics.broadphase` | Result |
| --- | --- |
| `query` | All overlapping proxy IDs up to capacity, in tree order |
| `raycast` | IDs intersecting a finite segment, in tree order |
| `sweep` | IDs intersecting a moving axis-aligned box, in tree order |
| `closest` | Earliest proxy entry along the sweep, with the lowest ID winning equal fractions |

The direction arguments are displacements over the full interval. Supply
half extents for a box or zero extents for a ray. Both endpoints count.
A zero displacement checks the starting volume. A one-element result
buffer returns the first matching ID in tree order. Use `closest` when
distance matters.

```ny
use core
use core.math.physics.broadphase as db
use core.math.physics.bvh (read_f)

def tree=db.create(8)
def scratch=malloc(9*8)
def hit=malloc(2*8)
assert(tree && scratch && hit)
assert(db.update(tree,3,5.0,0.0,0.0,1.0,1.0,1.0,0.0,0.0,0.0,0.0))
assert(db.closest(tree,scratch,hit,0.0,0.0,0.0,8.0,0.0,0.0))
assert(read_f(hit,0)==3.0 && read_f(hit,1)==0.5)
free(hit)
free(scratch)
db.destroy(tree)
```

Allocate scratch and result buffers once per simultaneous query. Scratch
takes nine doubles. A list result needs one double per ID. The closest
result needs two doubles for the ID and entry fraction. A miss returns
`false` and stores `[-1, 1]`. An initial overlap has fraction zero.

Use `active_only=true` on `query`, `sweep` or `closest` to skip sleeping
proxies. A moving body can still collide with a sleeper, so include
sleepers when gathering contacts that may wake another body.

## Verification

Run the regression and throughput probes from the repository root.

```sh
build/release/ny-test --bin build/release/ny-full --cold \
  etc/labs/tests/code/probes/physics/swept-tree.nshape \
  etc/labs/tests/code/probes/physics/swept-throughput.ny
```

The regression compares tree traversal with a separating-axis calculation
on 64 boxes. The benchmark runs 6,000 sweeps per direction over 1,024
proxies. It checks hit totals and allocation counts. Compare timings on
the same machine with the same compiler flags.
