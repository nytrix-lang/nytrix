<!-- nytrix-doc: {"audience":"user","featured":false,"group":"learn","order":437,"summary":"Pathfinding and navigation: grid A*, JPS, flow fields, HPA*, graph search, navmeshes from collision geometry, funnel paths and crowd steering."} -->
# Navigation

`core.math.nav` finds paths for game agents and tools. Every module keeps its
tables in raw untagged buffers, so a query allocates only its result list. Each
module has a `#main` self-test (`ny core/math/nav/grid.ny`).

| Module | What it does |
| --- | --- |
| `core.math.nav.grid` | Weighted occupancy grids: A*, weighted A*, Jump Point Search, line of sight, string pulling, flow fields |
| `core.math.nav.hpa` | Hierarchical A* (HPA*) over a grid's clusters, for large maps |
| `core.math.nav.graph` | Directed weighted graphs: A*, Dijkstra, bidirectional Dijkstra, greedy, callback search |
| `core.math.nav.mesh` | Navigation meshes: locate, nearest point, A* + funnel paths, raycast, blocking, area costs |
| `core.math.nav.build` | Navmeshes from collision triangles or a physics BVH (radius, height, step, slope), dynamic obstacles |
| `core.math.nav.steer` | Arrive and path following, crowds with local avoidance that slide along navmesh walls |
| `core.math.nav.heap`, `core.math.nav.vec` | Min-heap and growable raw vectors used by the others |

## Grids

Cells hold a weight byte: 0 blocks, 1..255 scales the cost of crossing the
cell. A step from `a` to `b` costs `len * (w(a) + w(b)) / 2`. The corner rule
decides diagonal moves: `DIAG_NONE` (4-connected), `DIAG_SAFE` (default; both
orthogonal neighbours free), `DIAG_ONE` or `DIAG_ALWAYS`.

```ny
use core.math.nav.grid as G
def g = G.grid_new(128, 128)
G.grid_fill(g, 40, 0, 41, 100, 0)          ; a wall, half-open rectangle
def path = G.astar(g, 2, 2, 120, 5)        ; cell indices y*width+x, [] if unreachable
def cost = G.last_cost(g)
def ways = G.smooth(g, path)               ; waypoints with clear line of sight
def fast = G.jps(g, 2, 2, 120, 5)          ; same cost on uniform grids
def ff = G.flow_new(g)
G.flow_build(ff, [G.grid_index(g, 120, 5)])
def step = G.flow_next(ff, 7, 9)           ; next cell toward the goal, for any agent
```

`astar(g, ..., hw)` with `hw > 1` is weighted A* (cost at most `hw` times the
optimum). `jps` treats every walkable cell as cost 1 and needs `DIAG_SAFE`;
otherwise it falls back to `astar`. `astar_in` and `dijkstra_in` search inside
a rectangle.

For large maps, `hpa_new(g, 16)` builds an abstract graph of cluster
entrances; `hpa_path` returns a legal cell path, usually within a few percent
of optimal. Call `hpa_rebuild` after editing cells.

## Graphs

```ny
use core.math.nav.graph as GR
def g = GR.graph_new(n)
GR.graph_link(g, a, b, cost)               ; or graph_edge for one direction
GR.graph_pos(g, a, x, y, z)                ; optional: enables the A* heuristic
def route = GR.graph_astar(g, s, t)        ; graph_bidirectional, graph_greedy
GR.graph_dijkstra(g, s)  GR.graph_dist(g, t)
```

`graph_search(n, s, t, neighbors, heuristic)` searches implicit graphs:
`neighbors(node)` returns `[next, cost, next, cost, ...]`.

## Navigation meshes

A mesh is a set of convex polygons joined by portals. Edges that overlap in
the xz plane, fully or partly (T-junctions), and whose heights differ by at
most `step` become portals, so the input needs no welded vertices.

```ny
use core.math.nav.build as B
use core.math.nav.mesh as M
mut m = B.nav_from_bvh(static_tree, 0.25, 0.35, 1.8, 0.4, 45.0)  ; cell, radius, height, step, slope
def path = M.mesh_find_path(m, ax, ay, az, bx, by, bz)          ; [x,y,z, ...] corners
def hit = M.mesh_raycast(m, x, y, z, tx, tz)                    ; [hit, t, x, y, z, nx, nz, poly]
def id = B.nav_obstacle_add(m, cx, cz, 1.2)
m = B.nav_rebuild(m)                                             ; new mesh; the old one is freed
```

`nav_from_bvh` and `nav_from_triangles` rasterise the geometry into a
heightfield, keep floors with headroom, erode them by the agent radius, and
merge the cells into rectangles. Floors must face +y (counter-clockwise from
above); steep and downward faces only block. The mesh keeps the heightfield,
so `nav_rebuild` re-applies obstacles without the collision geometry.

`mesh_from_triangles` (either winding) and `mesh_from_polys` take authored
walkable polygons. For these, pass the agent radius to `mesh_find_path`: it
skips narrower portals and keeps the path that far from portal ends. Meshes
from `build` are already eroded, so pass 0.

`mesh_block_circle(m, x, z, r, +1/-1)` blocks polygons immediately, without a
rebuild. `mesh_set_cost` makes polygons more expensive to cross.

Polygon A* enters each polygon where the straight line to the goal crosses the
portal. This is the usual navmesh approximation, so a corridor can be slightly
longer than the true shortest path. The funnel then pulls the path taut.

## Steering

```ny
use core.math.nav.steer as S
def c = S.crowd_new(64)
def id = S.crowd_add(c, x, z, 0.35, 1.6)
mut i = 0
; each frame:
i = S.path_next(path, i, S.crowd_x(c, id), S.crowd_z(c, id), 0.8)
S.crowd_target(c, id, path[3*i], path[3*i+2])
S.crowd_step(c, dt, m)                     ; m may be 0
```

Each step, every agent tries candidate velocities and picks the one closest to
its preferred velocity that avoids a collision soon. It assumes each neighbour
takes half of the avoidance. A separation push resolves overlaps.

## Tests and measurements

Probes under `etc/labs/tests/code/probes/nav/` run at `-O0` and `-O2`:
`./make test --pattern probes/nav`. They check optimal costs against
brute-force relaxation on random weighted grids for every corner rule, JPS
against A*, flow-field descent, HPA* reachability and cost. They also check
that funnel paths stay on random meshes, T-junction and step portals, agent
radius, the voxel builder (ramps, islands, erosion, obstacles), graph search
against Bellman-Ford, crowd avoidance, and a navmesh of the lab plan.
