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
;;   z  48  south practice court, directly off the gallery loop
;;          x -28 .. 28        spine 32.5   38 .. 78  street 80   82 .. 100
;;
;; Basics is one zone (x -20 .. 30.5): the move course, the spawn grid with
;; the sand bed and the grapple gantry on its west half, and the pool on
;; its east edge, all within a few steps of the spawn.
module core.os.render.viewer.engine.world.exhibits.plan(DRILL_Z,in_court,CITY,PROVING,driving_pads,SPACES_X,beams,bars,LAB_BASE_Z,MOVES_DX,MOVES_DZ,SAND_X,SAND_Z,HOOK_X,HOOK_Z,LAB_POOL_X,LAB_POOL_Z,LAB_POOL_HX,LAB_POOL_HZ,LAB_POOL_LEVEL,LAB_POOL_DEPTH,pool_pit,FORMS_X,FORMS_Z,CYCLE_X,CYCLE_Z,LIVE_Z,live_x,live_studies,render_studies,inspection_pads,JET_X,JET_STEP,JET_Z,STAIR_X,STAIR_Z,pool_level,pool_bounds,PAD_TOP,PATH_WIDTH,zones,zone,paths,zone_at,markers,stations,station,HALL_X0,HALL_X1,HALL_Z0,HALL_Z1,hall,GALLERY_X,GALLERY_Z0,GALLERY_Z1,GALLERY_TOP,rooms)
use core
use core.math (abs)

;; The lab's own test area (spawn grid, steps, move course, pool) lies this
;; far north of the origin, clear of the museum hall built there (design._halls).
def f64 SPACES_X= -51.24
def f64 LAB_BASE_Z= -40.0

;; Shared by the Lab author and character controller. The last component
;; of a bar is half its clear span. A beam ends with half length and width.
;; Keep a clear run-up beside the five height gauges, ending before
;; the rope decks. Station jumps and both colliders share the centre.
def f64 BALANCE_X=12.25

fn beams() list { [[BALANCE_X,0.88,-50.5,2.50,0.115]] }

fn bars() list { [[BALANCE_X,3.36,-56.30,1.35]] }

;; The course repeats the yard fixtures at the same elevation, translated
;; by these offsets. The author and controller both read this plan.
def f64 MOVES_DX= -58.0
def f64 MOVES_DZ= -57.0

;; The sand bed (engine/world/exhibits/sandpit.ny tray, museum/design.ny _lab_sand)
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

;; Two banks of nozzles at the east ends of the outer rows in the Effects hall.
def f64 JET_X= -38.45
def f64 JET_STEP=1.35
def f64 JET_Z=21.9
def f64 FORMS_X= -37.1
def f64 FORMS_Z=41.3
def f64 CYCLE_X= -36.0
def f64 CYCLE_Z=28.7

;; Sunk into the floor: basin floor at -LAB_POOL_DEPTH, rim at 0.
def f64 LAB_POOL_DEPTH=2.6
def f64 LAB_POOL_LEVEL= -0.4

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

fn pool_pit() list {
   "The opening in the floor for the basin and its rim: [x0, x1, z0, z1]."
   [LAB_POOL_X-LAB_POOL_HX-0.3,LAB_POOL_X+LAB_POOL_HX+0.3,LAB_POOL_Z-LAB_POOL_HZ-0.3,LAB_POOL_Z+LAB_POOL_HZ+0.3]
}

fn pool_bounds() list {
   "The buoyancy solver takes a rectangular surface and its height."
   [LAB_POOL_X-LAB_POOL_HX,LAB_POOL_X+LAB_POOL_HX,LAB_POOL_Z-LAB_POOL_HZ,LAB_POOL_Z+LAB_POOL_HZ,LAB_POOL_LEVEL]
}

;; Pads are 0.2 m slabs centred on the floor plane, so their tops sit at
;; 0.1 m; exhibits and course pieces are authored on that height.
def f64 PAD_TOP=0.1
def f64 PATH_WIDTH=4.0

;; Centre lines of the outer loop, one kerb (0.12 m) off the pads it passes.
def f64 WEST= -30.12
def f64 SOUTH=45.62

;; The practice court opens on the loop opposite the gallery's south exit.
;; Keep the route, collision, wall and sentry placements in the same frame.
def f64 DRILL_Z=SOUTH+PATH_WIDTH*0.5+84.0

fn in_court(f64 x,f64 z) bool {
   "The outdoor movement lane along the south loop."
   x>= -20.0 && x<=14.0 && z>=DRILL_Z-84.0 && z<=DRILL_Z-29.0
}

;; The Effects hall (museum/effectshall.ny): a dark room in two aisles, its
;; door on the west loop. Three rows of seven booths and one of samples.
def f64 HALL_X0= -70.24
def f64 HALL_X1= -34.0
def f64 HALL_Z0=19.5
def f64 HALL_Z1=43.5
mut list _hall_list=[]

fn _hall_row(list items,f64 x,f64 step,f64 z,f64 face) {
   for i in range(items.len) {
      def e=items[i]
      _hall_list=_hall_list.append([e[0],e[1],e[2],x-step*float(i),z,face,float(e[3])])
   }
}

fn hall() list {
   "Exhibits in drawing order: [name, title, caption, x, z, side it faces (1 is +z), plinth height]."
   if _hall_list.len==0 {
      _hall_row([["hologram","Hologram","Rim light, scan lines and a signal that slips",0.72],
            ["dissolve","Dissolve","Noise eats the shell and its edge burns",0.72],
            ["wireframe","Wireframe reveal","A scan line turns wires into a surface",0.72],
            ["shield","Energy shield","Hexagons wake where a shot lands",0.72],
            ["portalring","Portal ring","Three layers of swirl behind a burning rim",0.72],
            ["blackhole","Black hole","Bent light shows the disc over and under",0.72]],-41.1,4.3,21.9,1.0)
      ;; A piece keeps its number, which picks its drawing, wherever it stands:
      ;; the storm closes the row of fire and force, the sonar that of light.
      _hall_row([["storm","Storm cloud","It lights from inside, then finds the dish",0.32]],-66.9,4.3,29.8,-1.0)
      _hall_row([["sonar","Sonar pulse","One ping draws the hills it reaches",0.72]],-66.9,4.3,21.9,1.0)
      _hall_row([["lasers","Laser grid","Crossed beams and a sweeping fan",0.32],
            ["orbits","Magic orbits","Three trails that shed their dust",0.72],
            ["fireworks","Fireworks","Rise, flash, bloom and glitter",0.32],
            ["campfire","Campfire","Flames with depth, sparks and smoke",0.32],
            ["lava","Lava pot","Crust plates drift over the melt",0.32],
            ["tornado","Tornado","A funnel with real depth, and debris",0.32]],-41.1,4.3,29.8,-1.0)
      _hall_row([["frost","Ice crystals","Clean planes, each with one tone of light",0.72],
            ["snow","Snow cloud","A small winter, one flake at a time",0.32],
            ["rain","Rain cloud","Drops stretch, land, crown and ring",0.32],
            ["fountain","Fountain","Jets fill the bowl, the bowl spills over",0.32],
            ["meadow","Tall grass","One breeze crosses every blade",0.32],
            ["leaves","Falling leaves","Each one tumbles its own way down",0.32],
            ["bubbles","Bubbles","Thin film colours, until they pop",0.32]],-41.1,4.3,33.2,1.0)
      _hall_row([["film","Iridescent film","Thickness picks the colour",0.72],
            ["velvet","Velvet","Fibres catch light at the edge",0.72],
            ["brushed","Brushed metal","Highlights stretch across the grain",0.72],
            ["clearcoat","Clear coat","Flakes under polished lacquer",0.72],
            ["jade","Jade","Light wanders inside the stone",0.72],
            ["fur","Layered fur","Twenty shells of combed hair",0.72],
            ["matcap","MatCap","No lights: the normal picks a colour",0.72],
            ["gooch","Gooch","Warm to cool, never black",0.72],
            ["toon","Toon","Flat tones, ink line and rim",0.72],
            ["interior","Interior mapping","Nine rooms behind one flat pane",0.72],
            ["relief","Parallax relief","Moving blocks on one flat pane",0.72]],-41.1,2.58,41.3,-1.0)
   }
   _hall_list
}

;; Walled places (play/museum/halls.ny builds the walls). What costs time to
;; draw or to step stands in one of them, so it is skipped from everywhere
;; its doors do not show it (graphics/visibility/rooms.ny, which reads this).
def f64 GALLERY_X=27.86
def f64 GALLERY_Z0= -13.17
def f64 GALLERY_Z1=43.36
def f64 GALLERY_TOP=4.2
mut list _rooms=[]

fn rooms() list {
   "Every walled place: [x0, x1, z0, z1, wall top, roofed, doors [axis, at, from, to, top]]."
   if _rooms.len==0 {
      def f64 cz=(HALL_Z0+HALL_Z1)*0.5
      _rooms=[[HALL_X0,HALL_X1,HALL_Z0,HALL_Z1,4.6,true,[[0.0,HALL_X1-0.35,cz-4.05,cz+4.05,3.2]]],
         [-GALLERY_X,GALLERY_X,GALLERY_Z0,GALLERY_Z1,4.0,false,
            [[1.0,GALLERY_Z0,-2.38,4.35,3.4],[1.0,GALLERY_Z1,6.9,9.9,3.2],
               [0.0,GALLERY_X,5.8,9.0,3.2],[0.0,GALLERY_X,24.4,27.6,3.2],
               [0.0,-GALLERY_X,-2.0,2.0,3.2],[0.0,-GALLERY_X,28.0,31.0,3.2]]],
         ;; The live simulations: three walls, open to the crosswalk.
         [live_x(0)-2.8,live_x(2)+2.8,LIVE_Z-1.7,LIVE_Z+1.9,3.7,false,[[1.0,LIVE_Z-1.7,live_x(0)-2.8,live_x(2)+2.8,99.0]]]]
   }
   _rooms
}

;; name, label, rect, pad (true: _plaza lays a pad; false: the zone brings
;; its own floor or stands on the lab floor at 0).
mut list _zones=[]

fn zones() list {
   "Every zone: [name, label, [x0,x1,z0,z1], pad]."
   if _zones.len==0 {
      ;; Visitor order follows the wayfinding numbers 01 .. 04.
      _zones=[
         ;; Movement and traversal: spawn grid, sand, grapple, pool and move
         ;; course west of the spine, climbing course and stations east of it.
         ["basics","Basics",[-20.0,78.0,-84.0,-18.0],false],
         ["gallery","Rendering gallery",[-28.0,28.0,-14.0,43.5],true],
         ;; Drill yard, vault and field lab north; the firing range south.
         ["training","Training",[38.0,78.0,-12.0,36.0],false],
         ;; A dark room of its own (museum/effectshall.ny).
         ["effects","Effects hall",[HALL_X0,HALL_X1,16.24,HALL_Z1],true]]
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
   if in_court(x,z) { return "basics" }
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
         ;; The west loop leads into the door of the Effects hall.
         [HALL_X1,WEST,29.5,33.5],
         ;; The spine: gallery and pool on its west, the training column east.
         [32.5-h,32.5+h,-59.5,SOUTH+h],
         ;; The street down the east side of Training.
         [78.0,82.0,-18.0,SOUTH+h],
         ;; The west edge, past the gallery.
         [WEST-h,WEST+h,-18.0,SOUTH+h],
         ;; One continuous approach from the spawn to the gallery. The
         ;; crosswalk passes south of the steps, joining the west loop and pool.
         [-h,h,LAB_BASE_Z+2.0,-14.0],
         [WEST-h,32.5,-26.0,-23.0],
         [LAB_POOL_X-1.5,LAB_POOL_X+1.5,LAB_POOL_Z+LAB_POOL_HZ+0.3,-26.0],
         ;; Short spurs from the crosswalk. Keep the landings clear of
         ;; the grappling line, the stair treads and the swimming curb.
         [HOOK_X-1.5,HOOK_X+1.5,HOOK_Z+3.0,-26.0],
         [STAIR_X-1.25,STAIR_X+1.25,STAIR_Z,-26.0],
         ;; Connect the two ends of the training frontage to the spine.
         [32.5,80.0,37.75,40.75],
         ;; Short approaches from the loop into the gallery, range and course.
         ;; The gallery's south door is the gap between its emitter and
         ;; transmission panels; Wing C's wall stands on x 0.
         [8.4-1.25,8.4+1.25,43.5,SOUTH],
         [72.0-h,72.0+h,36.0,SOUTH],
         [58.0-h,58.0+h,-15.0,-12.0],
         ;; The boulevard from the basics down to the gallery's north edge.
         [WEST,82.0,-18.0,-14.12],
         ;; South loop, below the gallery, the range and the course.
         [WEST,82.0,SOUTH-h,SOUTH+h],
         ;; Into the move course from the spine.
         [20.0,36.0,-58.0-h*0.75,-58.0+h*0.75],
         ;; Connect the west loop to the crosswalk.
         [WEST-h,WEST+h,-23.0,-18.0],
         ;; Centred on the gap between the east plinths (z 6.4 .. 8.4).
         [28.0,38.0,6.4,8.4],
         [28.0,38.0,26.0-h*0.75,26.0+h*0.75]]
   }
   _paths
}

fn markers() list {
   "Zone, number, approach sign centre x/z and accent. Leave the centre of each lane open."
   [
      ["basics","01",-5.0,-21.5,"kit_vault"],
      ["gallery","02",-5.0,-13.8,"kit_climb"],
      ["training","03",63.0,-11.2,"kit_run"],
      ["effects","04",HALL_X1-1.6,17.9,"kit_run"]]
}

;; Stations: where to stand to watch one behaviour, by the name the
;; headless takes use (core/math/physics/stations.ny) where there is one.
;; [name, what it shows, [x, y, z, yaw degrees (90 faces +x), pitch]].
;; NY_LAB_STATION=<name> starts play there.
;; The three live benches face the spawn crosswalk. Keep station cameras,
;; collision geometry and floor switches in the same coordinate system.
def f64 LIVE_Z= -34.5

fn live_x(int i) f64 { 5.4+5.0*float(i) }
mut list _live=[]

fn live_studies() list {
   if _live.len==0 {
      _live=[["water","Ripple tank",[live_x(0),0.20,LIVE_Z-4.1,180.0,-11.0]],
         ["cloth","Wind cloth",[live_x(1),0.20,LIVE_Z-4.1,180.0,1.0]],
         ["hair","Hair dynamics",[live_x(2),0.20,LIVE_Z-4.1,180.0,1.0]]]
   }
   _live
}

fn render_studies() list {
   "Entry exhibits in visitor order, then the live gallery row."
   [["emission","Emission",[17.85,0.3,-4.6,180.0,-6.0]],
      ["roughness","Roughness",[5.2,0.3,-4.6,180.0,-6.0]],
      ["filters","Layered glass",[-5.2,0.3,-4.6,180.0,-6.0]],
      ["metals","Metal finishes",[-17.85,0.3,-4.6,180.0,-4.0]],
      ["forms","Particle forms   Helix, Pulse, Comet",[FORMS_X,0.3,FORMS_Z-3.4,180.0,-4.0]],
      ["jets","Particle jets   Vapour, Sparks, Vortex",[JET_X+JET_STEP,0.3,JET_Z+3.4,0.0,-6.0]]]
}

;; [x,z,printed caption,debug view]. The player and scene packer use these
;; same coordinates. Keep the four stations clear of the main aisles.
mut list _pads=[]

fn inspection_pads() list {
   if _pads.len==0 {
      def list benches=render_studies()
      for i in range(4) {
         _pads=_pads.append([benches[i][2][0],-2.54,
               ["Exposure","Facing","Edges","Four views"][i],["light","facing","edges","split"][i]])
      }
   }
   _pads
}

mut list _stations=[]

fn stations() list {
   "Every station: [name, note, [x, y, z, yaw, pitch]]."
   if _stations.len==0 {
      _stations=[
         ["circuit","New course button",[-32.5,0.2,-52.25,0.0,-17.0]],
         ["rally","Rally pit and test circuit",[-30.9,0.2,-50.0,90.0,-9.0]],
         ["stack","Box stack and pyramids (contacts lab)",[17.9,0.3,-7.6,0.0,-12.0]],
         ["drop","Balls dropped into a vessel (contacts lab)",[15.4,0.3,-7.8,0.0,-14.0]],
         ["ccd","Fast pellet against a thin wall (contacts lab)",[19.6,0.3,-7.8,0.0,-12.0]],
         ["bowl","Convex and concave contacts",[-19.6,0.46,-5.3,36.0,-52.0]],
         ["domino","Cascade tiles",[-7.9,0.3,-8.6,245.0,-33.0]],
         ["key","Vault key crate",[48.58,0.3,15.46,-25.0,-43.0]],
         ["vault","Vault entrance and keypad clue",[44.05,0.3,3.3,180.0,-4.0]],
         ["keypad","Close quarters keypad",[67.6,0.3,31.5,270.0,-8.0]],
         ["slide","Slide, rebound and cascade",[-5.6,0.3,-7.8,270.0,-10.0]],
         ["roll","Slide, rebound and cascade (balls)",[-5.6,0.3,-6.2,270.0,-10.0]],
         ["pendulum","Pendulum wave",[-17.9,0.3,13.6,0.0,-8.0]],
         ["sparring","Procedural sparring",[-17.9,0.3,22.6,180.0,-6.0]],
         ["particlefx","Particle cycles",[CYCLE_X,0.3,CYCLE_Z-2.7,180.0,-4.0]],
         ["ragdoll","Active ragdoll",[-5.65,0.3,22.6,180.0,-8.0]],
         ["tumble","Crates to throw and knock over (field lab)",[68.0,0.3,9.0,90.0,-10.0]],
         ["rope","Rope swing (move course)",[14.0,0.3,-57.5,0.0,0.0]],
         ["float","Pool: swim, and crates float",[25.5,0.3,-34.0,0.0,-14.0]],
         ["grapple","Grapple gantry",[HOOK_X,0.3,HOOK_Z+9.0,0.0,10.0]],
         ["suspension","Suspension proving ground",[-236.0,0.3,-180.0,270.0,0.0]],
         ["city","Prototype city to swing through",[106.0,0.3,2.0,90.0,12.0]],
         ["sand","Granular sand",[SAND_X,0.3,SAND_Z+9.0,0.0,-14.0]],
         ["basics","Spawn grid and steps",[0.0,0.3,-28.0,0.0,0.0]],
         ["treads","Calibrated stair (ragdoll drop, IK grounding)",[STAIR_X-3.5,0.3,STAIR_Z+5.5,38.0,-10.0]],
         ["range","Firing range",[72.0,0.3,19.0,270.0,0.0]],
         ["proving","Vault and mantle lanes",[61.0,0.3,-36.5,0.0,0.0]],
         ["balance","Balance beam and swing bar",[BALANCE_X,1.07,-47.1,0.0,-8.0]],
         ["swing","Jump and hold Space to catch the bar",[BALANCE_X,1.07,-53.55,0.0,12.0]],
         ["moves","Movement circuit",[2.0,0.3,-57.0,0.0,0.0]],
         ["stairs","Stair ascent and descent",[1.0,0.3,-65.0,0.0,-8.0]],
         ["wallrun","Wall run between decks",[-17.6,1.90,-79.3,90.0,0.0]],
         ["ladder","Lookout and zipline",[14.0,0.3,-74.0,270.0,15.0]],
         ["pool","Swim tank approach",[25.5,0.3,-27.5,0.0,0.0]],
         ["yard","Drill yard",[56.0,0.3,12.0,0.0,0.0]],
         ["course","Climbing course",[45.5,0.3,-79.0,180.0,0.0]],
         ["gallery","Rendering gallery",[0.0,0.3,25.0,0.0,-4.0]]]
      _stations=_stations.extend(live_studies())
      _stations=_stations.extend(render_studies())
      ;; Three metres in front of each exhibit in the Effects hall.
      _stations=_stations.append(["effects","Effects hall",[-34.9,0.3,31.5,270.0,1.0]])
      for e in hall() {
         def f64 face=float(e[5]),back=float(e[6])>0.5 && float(e[6])<0.8 ? 3.0 : 2.7
         _stations=_stations.append([e[0],e[1]+" (effects hall)",[e[3],0.3,float(e[4])+face*back,face>0.0 ? 0.0 : 180.0,float(e[6])>0.5 ? -7.0 : -1.0]])
      }
      ;; Stable partition, including the outdoor stops beyond the four pads.
      mut list ordered=[]
      for zone_id in ["basics","gallery","training","effects",""] {
         for row in _stations {
            def pos=row[2]
            if zone_at(float(pos[0]),float(pos[2]))==zone_id { ordered=ordered.append(row) }
         }
      }
      _stations=ordered
   }
   _stations
}

fn station(str name) list {
   "[x, y, z, yaw, pitch] of a station, or [] when there is none of that name."
   for s in stations() { if to_str(s[0])==name { return s[2] } }
   []
}

;; The prototype city's ground, east of Training: x0, x1, z0, z1.
;; Suspension proving ground, west of the slalom pad (museum/track.ny _proving).
fn PROVING() list { return [-420.0,-232.0,-236.0,-126.0] }

fn CITY() list { return [112.0,304.0,-76.0,80.0] }

;; Rectangles shared by the road mesh and the Lab floor cut-outs.
fn driving_pads() list {
   return [[-510.0,-36.0,-122.0,-33.0],[-227.0,-36.0,-231.0,-123.0],CITY(),PROVING()]
}
