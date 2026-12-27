;; The lab's plan: one open floor, no halls. Each zone stands on its own
;; pad and a grid of walkways joins them. This is the one source for zone
;; footprints and paths: the scene author (museum/design.ny _plaza) builds
;; from it and tools read it for maps and spawns.
;;
;; World axes: x east, -z north (yaw 0 faces -z). Rects are [x0, x1, z0, z1].
;;
;;   z -84  basics: move course (north half)
;;   z -53  basics: sand, grapple | spawn grid, steps | pool
;;   z -34                                  yard     | course
;;   z -10  rendering gallery               proving  | (vault)
;;   z  16                                  range    |
;;   z  43
;;          x -28 .. 28        spine 32.5   38 .. 78  street 80   82 .. 100
;;
;; Basics is one zone (x -20 .. 30.5): the move course, the spawn grid with
;; the sand bed and the grapple gantry on its west half, and the pool on
;; its east edge, all within a few steps of the spawn.
module core.os.render.viewer.engine.world.plan(LAB_BASE_Z,MOVES_DX,MOVES_DZ,SAND_X,SAND_Z,HOOK_X,HOOK_Z,LAB_POOL_X,LAB_POOL_Z,LAB_POOL_HX,LAB_POOL_HZ,LAB_POOL_LEVEL,WORLDS_X,WORLDS_Z,STAIR_X,STAIR_Z,pool_level,pool_bounds,PAD_TOP,PATH_WIDTH,zones,zone,paths,zone_at,markers,stations,station)
use core
use core.math (abs)
use core.common as cmn

;; The lab's own test area (spawn grid, steps, move course, pool) lies this
;; far north of the origin, clear of the museum hall built there (design._halls).
def f64 LAB_BASE_Z= -40.0

;; The course repeats the yard fixtures at the same elevation, translated
;; by these offsets. The author and controller both read this plan.
def f64 MOVES_DX= -58.0
def f64 MOVES_DZ= -57.0

;; The sand bed (engine/world/sandpit.ny tray, museum/design.ny _lab_sand)
;; and the grapple gantry (design._hook_gantry, beam along x at HOOK_Z) on
;; the west half of the spawn grid.
def f64 SAND_X= -14.0
def f64 SAND_Z= -47.5
def f64 HOOK_X= -14.0
def f64 HOOK_Z= -36.0

;; The lab pool for swimming: a walled tank east of the spawn, inner half
;; sizes HX by HZ, its floor the lab floor and the water LEVEL deep.
def f64 LAB_POOL_X=25.5
def f64 LAB_POOL_Z= -40.0
def f64 LAB_POOL_HX=4.0
def f64 LAB_POOL_HZ=5.0
def f64 LAB_POOL_LEVEL=2.3

;; Worlds: the row of gates to the other scenes (engine/world/portals.ny),
;; west of the spawn grid on the open floor, facing east. The first gate
;; stands at WORLDS_X/Z, the next 7 m further north.
def f64 WORLDS_X= -27.0
def f64 WORLDS_Z= -27.0

;; The calibrated stair (museum/design.ny _lab_stair) east of the spawn
;; grid, on the lab floor at 0: six 0.15 m risers 1.6 m wide climbing -z
;; with treads 0.4 m deep, onto a 0.9 m landing 1.4 m deep. It runs along
;; x STAIR_X; the first riser's face is at z STAIR_Z+2.4 and the landing
;; spans STAIR_Z-1.4 .. STAIR_Z. Ragdoll drop, IK grounding and the
;; walker's stair checks measure against it.
def f64 STAIR_X=12.0
def f64 STAIR_Z= -30.0

fn pool_level(f64 x,f64 z) f64 {
   "Water under the swimmer and floating props, excluding the rim."
   abs(x-LAB_POOL_X)<LAB_POOL_HX && abs(z-LAB_POOL_Z)<LAB_POOL_HZ ? LAB_POOL_LEVEL : -100000.0
}

fn pool_bounds() list {
   "The buoyancy solver takes a rectangular surface and its height."
   [LAB_POOL_X-LAB_POOL_HX,LAB_POOL_X+LAB_POOL_HX,LAB_POOL_Z-LAB_POOL_HZ,LAB_POOL_Z+LAB_POOL_HZ,LAB_POOL_LEVEL]
}

;; Pads are 0.2 m slabs centred on the floor plane, so their tops sit at
;; 0.1 m; exhibits and course pieces are authored on that height.
def f64 PAD_TOP=0.1
def f64 PATH_WIDTH=4.0

;; name, label, rect, pad (true: _plaza lays a pad; false: the zone brings
;; its own floor or stands on the lab floor at 0).
mut list _zones=[]

fn zones() list {
   "Every zone: [name, label, [x0,x1,z0,z1], pad]."
   if _zones.len==0 {
      _zones=[
         ["gallery","Rendering gallery",[-28.0,28.0,-14.0,43.5],true],
         ["range","Firing range",[38.0,78.0,16.0,36.0],false],
         ["proving","Proving ground",[38.0,78.0,-10.0,16.0],false],
         ;; The slide lane's tunnels reach z -34.9.
         ["yard","Parkour yard",[38.0,78.0,-35.2,-10.0],false],
         ["course","Climbing course",[82.0,100.0,-35.0,32.0],true],
         ;; Move course, spawn grid, sand, grapple and pool in one.
         ["basics","Basics",[-20.0,30.5,-84.0,-20.0],false]]
   }
   _zones
}

fn zone(str name) list {
   "One zone's row, or [] when there is none of that name."
   for z in zones() { if to_str(z[0])==name { return z } }
   []
}

fn zone_at(f64 x,f64 z) str {
   "The zone a floor point lies in, or \"\" on the open floor."
   for e in zones() {
      def list r=e[2]
      if x>=float(r[0]) && x<=float(r[1]) && z>=float(r[2]) && z<=float(r[3]) { return to_str(e[0]) }
   }
   ""
}

;; Walkways: [x0, x1, z0, z1]. North-south first, then east-west; _plaza
;; cuts the east-west ones where they cross so no two tops share a plane.
mut list _paths=[]

fn paths() list {
   "The walkway rects, north-south runs before east-west runs."
   if _paths.len==0 {
      def f64 h=PATH_WIDTH*0.5
      _paths=[
         ;; The spine: gallery and pool on its west, the training column east.
         [32.5-h,32.5+h,-59.5,49.0],
         ;; The street fills the gap between the training column and the
         ;; course's kerb: a narrower one left a strip of floor down each side.
         [78.0,82.0-0.12,-40.0,49.0],
         ;; The east edge, past the course.
         [104.0-h,104.0+h,-40.0,49.0],
         ;; The west edge, past the gallery.
         [-38.0-h,-38.0+h,-18.0,49.0],
         ;; Direct approach from the spawn grid to the gallery.
         [-h,h,-20.0,-14.0],
         ;; Short approaches from the loop into the gallery, range and course.
         ;; The gallery's south door: the gap between its Thickness and
         ;; Transmission panels (x 7.13 .. 9.67); Wing C's wall stands on x 0.
         [8.4-1.25,8.4+1.25,43.5,47.0],
         [72.0-h,72.0+h,36.0,47.0],
         [91.0-h,91.0+h,32.0,47.0],
         [91.0-h,91.0+h,-40.0,-35.0],
         [58.0-h,58.0+h,-40.0,-35.2],
         ;; The boulevard from the basics down to the gallery's north edge.
         [-38.0,32.5,-16.5-h*0.75,-16.5+h*0.75],
         ;; North loop: past the pool, the yard and the course.
         [32.5,104.0+h,-40.0-h,-40.0+h],
         ;; South loop, below the gallery, the range and the course.
         [-38.0,104.0,47.0-h,47.0+h],
         ;; Into the move course from the spine.
         [20.0,32.5,-58.0-h*0.75,-58.0+h*0.75],
         ;; Pass south of the tank so its stair is clear.
         [20.0,32.5,-27.5-h*0.75,-27.5+h*0.75],
         ;; Centred on the gap between the east plinths (z 6.4 .. 8.4).
         [28.0,38.0,7.4-h*0.75,7.4+h*0.75],
         [28.0,38.0,26.0-h*0.75,26.0+h*0.75]]
   }
   _paths
}

fn markers() list {
   "Zone, number, approach sign centre x/z and accent. Leave the centre of each lane open."
   [
      ["basics","01",-5.0,-21.5,"kit_vault"],
      ["gallery","02",5.2,42.8,"kit_climb"],
      ["range","03",66.5,35.6,"kit_vault"],
      ["proving","04",41.5,15.4,"kit_vault"],
      ["yard","05",53.0,-11.0,"kit_run"],
      ["course","06",86.0,31.2,"kit_run"]]
}

;; Stations: where to stand to watch one behaviour, by the name the
;; headless takes use (core/math/physics/stations.ny) where there is one.
;; [name, what it shows, [x, y, z, yaw degrees (90 faces +x), pitch]].
;; NY_LAB_STATION=<name> starts play there.
mut list _stations=[]

fn stations() list {
   "Every station: [name, note, [x, y, z, yaw, pitch]]."
   if _stations.len==0 {
      def bool compact=cmn.env_toggle("NY_MUSEUM_COMPACT",true)
      _stations=[
         ["stack","Box stack and pyramids (contacts lab)",[17.9,0.3,-7.6,0.0,-12.0]],
         ["drop","Balls dropped into a vessel (contacts lab)",[15.4,0.3,-7.8,0.0,-14.0]],
         ["ccd","Fast pellet against a thin wall (contacts lab)",[19.6,0.3,-7.8,0.0,-12.0]],
         ["bowl","Convex and concave contacts",compact ? [-19.6,0.46,-5.3,36.0,-52.0] : [-29.1,0.46,-4.84,36.0,-52.0]],
         ["domino","Cascade tiles",compact ? [-7.9,0.3,-8.6,245.0,-33.0] : [-20.3,0.66,-8.6,245.0,-33.0]],
         ["key","Vault key crate",[48.58,0.3,15.46,-25.0,-43.0]],
         ["vault","Vault entrance and keypad clue",[91.55,0.3,9.3,180.0,-4.0]],
         ["keypad","Close quarters keypad",[67.6,0.3,31.5,270.0,-8.0]],
         ["slide","Slide, rebound and cascade",[-5.6,0.3,-7.8,270.0,-10.0]],
         ["roll","Slide, rebound and cascade (balls)",[-5.6,0.3,-6.2,270.0,-10.0]],
         ["pendulum","Pendulum wave",[-17.9,0.3,13.6,0.0,-8.0]],
         ["ragdoll","Active ragdoll",[-5.65,0.3,31.2,0.0,-8.0]],
         ["tumble","Crates to throw and knock over (field lab)",[68.0,0.3,9.0,90.0,-10.0]],
         ["rope","Rope swing (move course)",[14.0,0.3,-57.5,0.0,0.0]],
         ["float","Pool: swim, and crates float",[25.5,2.55,-36.0,0.0,-10.0]],
         ["grapple","Grapple gantry",[HOOK_X,0.3,HOOK_Z+9.0,0.0,10.0]],
         ["sand","Granular sand",[SAND_X,0.3,SAND_Z+9.0,0.0,-14.0]],
         ["basics","Spawn grid and steps",[0.0,0.3,-28.0,0.0,0.0]],
         ["treads","Calibrated stair (ragdoll drop, IK grounding)",[STAIR_X-3.5,0.3,STAIR_Z+5.5,38.0,-10.0]],
         ["range","Firing range",[72.0,0.3,19.0,270.0,0.0]],
         ["proving","Vault and mantle lanes",[44.5,0.3,7.0,0.0,0.0]],
         ["moves","Movement circuit",[2.0,0.3,-57.0,0.0,0.0]],
         ["stairs","Stair ascent and descent",[1.0,0.3,-65.0,0.0,-8.0]],
         ["wallrun","Wall run between decks",[-17.6,1.90,-79.3,90.0,0.0]],
         ["ladder","Lookout and zipline",[14.0,0.3,-74.0,270.0,15.0]],
         ["pool","Swim tank approach",[25.5,0.3,-27.5,0.0,0.0]],
         ["yard","Parkour yard",[58.0,0.3,-8.0,0.0,0.0]],
         ["course","Climbing course",[91.0,0.3,-30.0,180.0,0.0]],
         ["gallery","Rendering gallery",[0.0,0.3,25.0,0.0,-4.0]],
         ["worlds","World gate (terrain)",[WORLDS_X+7.0,0.3,WORLDS_Z-3.5,270.0,0.0]]]
   }
   _stations
}

fn station(str name) list {
   "[x, y, z, yaw, pitch] of a station, or [] when there is none of that name."
   for s in stations() { if to_str(s[0])==name { return s[2] } }
   []
}
