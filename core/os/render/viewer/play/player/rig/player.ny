;; Keywords: player robot humanoid procedural model T-pose
;; The player: a humanoid robot drawn with geometry/kit.ny on the joints of
;; rig/skeleton.ny and moved by rig/motion.ny. Everything is made here, from
;; code: there is no model, texture or clip file to load.
;;
;; Limbs are drawn for the left side and mirrored. Measurements are mm in the
;; T-pose, relative to the joint each part turns with.
;;
;; Run this file to look at the player without a window or graphics device:
;;   NY_PLAYER_PREVIEW=build/player.png ny core/os/render/viewer/play/player/rig/player.ny
;;   NY_PLAYER_EXPORT=build/player.glb ny core/os/render/viewer/play/player/rig/player.ny
module core.os.render.viewer.play.player.rig.player(create,load,nodes,EDITION,kelp)
use core
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.data.json (json_encode)
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.play.player.rig.skeleton as skeleton
use core.os.render.viewer.play.player.rig.motion as motion
use core.common as cmn
use core.math (sin,cos)
use core.math.parse.3d.gltf.geometry as geometry
use core.math.physics.controller as controller
use core.math.physics.bvh as tri
use core.math.physics.trace as trace
use core.os.render.viewer.play.player.rig as rig
use core.os.render.viewer.play.player.rig.gait as gait
use core.os.render.viewer.base.diagnostics.sheet as sheet
use core.os (file_exists)

;; Part of every cache key that depends on the body. Raise it with any change.
def int EDITION=8

fn kelp() bool { cmn.env_truthy("NY_PLAYER_KELP") }

fn _breather(dict k,f64 z) {
   ;; Both cylinders are bound to the chest. The flexible shoulder
   ;; harness leaves the clavicles and the sling contacts unobstructed.
   kit.on(k,3)
   kit.block(k,FRAME,[0.0,1331.0,z-128.0],[162.0,158.0,42.0],9.0)
   for side in [-1.0,1.0] {
      def f64 x=side*48.0
      kit.turn(k,SLATE,[x,1180.0,z-167.0],[0.0,1.0,0.0],
         [[0.0,0.0],[28.0,0.0],[38.0,12.0],[42.0,29.0],[42.0,235.0],[37.0,250.0],[18.0,264.0],[0.0,264.0]],24)
      for y in [1232.0,1378.0] {
         kit.turn(k,SIGNAL,[x,y,z-167.0],[0.0,1.0,0.0],[[41.0,0.0],[44.0,2.0],[44.0,16.0],[41.0,18.0]],24)
      }
      kit.rod(k,METAL,[x,1440.0,z-167.0],[x,1464.0,z-167.0],12.0,16)
      kit.rod(k,LIGHT,[x,1457.0,z-167.0],[0.0,1457.0,z-167.0],5.0,12)
   }
}

;; The first-person camera in head space, metres: at the lens.
def list EYE=[0.0,0.050,0.114]

;; Finishes, in the order kit.axle expects.
def int SHELL=0
def int FRAME=1
def int METAL=2
def int SLATE=3
def int SIGNAL=4
def int LIGHT=5
def int DARK=6

fn _finish(str name,f64 r,f64 g,f64 b,f64 metal,f64 rough) dict {
   {"name":name,"pbrMetallicRoughness":{"baseColorFactor":[r,g,b,1.0],"metallicFactor":metal,"roughnessFactor":rough}}
}

;; Each finish is one real material: paint and polymer reflect about four
;; percent whatever their colour, and only bare metal is metallic. Mixtures of
;; the two look like wet rubber.
fn _finishes() list {
   def light=_finish("Light",0.90,0.32,0.06,0.0,0.45)
   light["emissiveFactor"]=[1.0,0.22,0.025]
   [_finish("Shell",0.640,0.632,0.600,0.0,0.58),_finish("Frame",0.058,0.061,0.067,0.0,0.80),
      _finish("Metal",0.520,0.515,0.505,1.0,0.64),_finish("Slate",0.185,0.232,0.270,0.0,0.62),
      _finish("Signal",0.610,0.150,0.028,0.0,0.50),light,_finish("Dark",0.012,0.0125,0.014,0.0,0.88)]
}

fn _head(dict k,f64 z) {
   ;; Neck: a post with three collars and two braces behind it.
   kit.on(k,12)
   kit.rod(k,FRAME,[0.0,1479.0,z],[0.0,1610.0,z],31.0,24)
   for y in [1503.0,1515.0,1586.0] { kit.rod(k,METAL,[0.0,y-4.5,z],[0.0,y+4.5,z],36.0,20) }
   for x in [-1.0,1.0] {
      kit.rod(k,METAL,[28.0*x,1498.0,z-32.0],[24.0*x,1602.0,z-6.0],8.5)
      kit.rod(k,FRAME,[28.0*x,1498.0,z-32.0],[26.5*x,1544.0,z-20.5],12.5)
   }
   kit.on(k,13)
   ;; Jaw: a faceted wedge. The skull on it narrows towards the lens.
   kit.plate(k,METAL,1,[[-38.0,z+102.0],[38.0,z+102.0],[61.0,z+40.0],[61.0,z-46.0],[44.0,z-72.0],[-44.0,z-72.0],[-61.0,z-46.0],[-61.0,z+40.0]],1631.0,1563.0,2.0,0.68)
   kit.plate(k,SHELL,1,[[-24.0,z+88.0],[24.0,z+88.0],[50.0,z+16.0],[50.0,z-68.0],[40.0,z-94.0],[-40.0,z-94.0],[-50.0,z-68.0],[-50.0,z+16.0]],1631.0,1682.0,2.0)
   kit.plate(k,SHELL,1,[[-24.0,z+92.0],[24.0,z+92.0],[51.0,z+17.0],[51.0,z-40.0],[-51.0,z-40.0],[-51.0,z+17.0]],1682.0,1729.0,2.5)
   ;; Slate cap over the back, with a dark clip under it.
   kit.plate(k,SLATE,1,[[-47.0,z-36.0],[47.0,z-36.0],[45.0,z-74.0],[30.0,z-107.0],[-30.0,z-107.0],[-45.0,z-74.0]],1704.0,1725.0,2.5)
   kit.plate(k,SLATE,1,[[-46.0,z-36.0],[46.0,z-36.0],[44.0,z-70.0],[-44.0,z-70.0]],1684.0,1706.0,1.5)
   kit.block(k,FRAME,[0.0,1674.0,z-88.0],[54.0,24.0,16.0],3.0)
   ;; Eye plate with one ringed lens.
   kit.block(k,FRAME,[0.0,1667.0,z+92.0],[52.0,90.0,14.0],9.0)
   ;; All five profiles share the camera centre. Each ring ends at the
   ;; start of the next one, with the emitter exactly at the lens plane.
   def lens=[0.0,1674.0,z+90.0],axis=[0.0,0.0,1.0]
   kit.turn(k,METAL,lens,axis,[[23.0,8.0],[23.0,12.0],[20.0,15.0],[17.0,15.0],[16.0,18.0]],20)
   kit.turn(k,DARK,lens,axis,[[16.0,18.0],[14.5,19.5]],20)
   kit.turn(k,LIGHT,lens,axis,[[14.5,19.5],[13.0,21.0],[11.5,21.0]],20)
   kit.turn(k,SIGNAL,lens,axis,[[11.5,21.0],[10.5,19.5],[6.0,19.5]],20)
   kit.turn(k,LIGHT,lens,axis,[[6.0,19.5],[5.0,23.0],[0.0,24.0]],20)
   for x in [-1.0,1.0] {
      ;; Jaw block, leaning cheek guard, temple vent and a round ear.
      kit.plate(k,SLATE,0,[[z+44.0,1567.0],[z-38.0,1567.0],[z-46.0,1588.0],[z-34.0,1628.0],[z+44.0,1628.0]],40.0*x,68.0*x,5.0)
      kit.plate(k,SLATE,0,[[z+36.0,1600.0],[z-22.0,1600.0],[z-52.0,1648.0],[z-44.0,1679.0],[z+22.0,1679.0],[z+28.0,1650.0]],52.0*x,78.0*x,4.0)
      kit.block(k,METAL,[56.0*x,1688.0,z-12.0],[12.0,28.0,66.0],4.0,0)
      for y in [1684.0,1692.0] { kit.block(k,DARK,[62.0*x,y,z-12.0],[3.0,3.5,38.0],0.8,0) }
      kit.turn(k,FRAME,[60.0*x,1655.0,z-52.0],[x,0.0,0.0],[[15.0,-14.0],[15.0,0.0],[12.0,2.5],[8.0,2.5],[7.0,6.0],[0.0,6.0]],20)
      kit.block(k,FRAME,[35.0*x,1637.0,z+61.0],[10.0,10.0,12.0],2.0)
   }
}

fn _chest(dict k,f64 z) {
   kit.on(k,3)
   ;; Collar, dark core and the rear shell with its cooling pack.
   kit.turn(k,FRAME,[0.0,1444.0,z],[0.0,1.0,0.0],[[0.0,0.0],[59.0,0.0],[59.0,40.0],[54.0,43.0],[54.0,49.0],[0.0,49.0]],22)
   kit.plate(k,SLATE,0,[[z+26.0,1236.0],[z-46.0,1230.0],[z-114.0,1280.0],[z-116.0,1370.0],[z-82.0,1448.0],[z+20.0,1456.0]],-86.0,86.0,5.0)
   kit.plate(k,SHELL,0,[[z+44.0,1296.0],[z+90.0,1348.0],[z+96.0,1420.0],[z+58.0,1452.0],[z-50.0,1458.0],[z-68.0,1440.0],[z-70.0,1320.0],[z-52.0,1294.0]],-72.0,72.0,3.0)
   for x in [-1.0,1.0] {
      ;; Flanks stand proud of the breast, split by a dark seam.
      kit.plate(k,SHELL,0,[[z+40.0,1282.0],[z+92.0,1340.0],[z+99.0,1424.0],[z+56.0,1464.0],[z-54.0,1470.0],[z-78.0,1446.0],[z-80.0,1312.0],[z-58.0,1282.0]],76.0*x,113.0*x,7.0)
      kit.plate(k,FRAME,0,[[z+36.0,1290.0],[z+84.0,1340.0],[z+90.0,1420.0],[z+50.0,1456.0],[z-50.0,1460.0],[z-66.0,1300.0]],70.0*x,78.0*x,1.0)
      for y in [1350.0,1404.0] { kit.turn(k,FRAME,[94.0*x,y,z+93.0],[0.0,0.0,1.0],[[0.0,0.0],[6.5,0.0],[6.5,8.0],[4.0,10.0],[0.0,10.0]],14) }
      kit.block(k,FRAME,[91.0*x,1376.0,z-84.0],[20.0,100.0,20.0],6.0)
   }
   ;; Status panel: lamp, two dark cells and three slots.
   kit.block(k,METAL,[0.0,1373.0,z+93.0],[97.0,87.0,16.0],7.0)
   kit.block(k,SHELL,[0.0,1373.0,z+100.0],[89.0,79.0,8.0],5.0)
   kit.block(k,DARK,[0.0,1398.0,z+104.0],[46.0,9.0,3.0],1.0)
   for i in range(3) { kit.block(k,i==0 ? LIGHT : METAL,[14.0*float(i-1),1398.0,z+106.0],[10.0,5.0,1.5],0.4) }
   kit.slats(k,DARK,[0.0,1360.0,z+104.0],[45.0,4.0,3.0],3,10.0)
   ;; Back: one tapered plate, a narrow lit seam and a short vent either side.
   kit.plate(k,FRAME,2,[[-50.0,1420.0],[50.0,1420.0],[56.0,1404.0],[40.0,1302.0],[26.0,1290.0],[-26.0,1290.0],[-40.0,1302.0],[-56.0,1404.0]],z-108.0,z-122.0,3.0)
   kit.plate(k,SHELL,2,[[-43.0,1413.0],[43.0,1413.0],[48.0,1401.0],[34.0,1307.0],[23.0,1297.0],[-23.0,1297.0],[-34.0,1307.0],[-48.0,1401.0]],z-118.0,z-130.0,4.0)
   kit.block(k,DARK,[0.0,1354.0,z-130.0],[11.0,88.0,4.0],2.0)
   kit.block(k,LIGHT,[0.0,1354.0,z-131.5],[3.5,76.0,3.0],1.0)
   for x in [-1.0,1.0] { for i in range(3) { kit.block(k,DARK,[(26.0-2.0*float(i))*x,1386.0-13.0*float(i),z-130.0],[20.0,4.5,3.0],1.2) } }
   ;; Sternum plate runs down to the waist axle.
   kit.block(k,METAL,[0.0,1234.0,z-6.0],[80.0,122.0,80.0],9.0)
   kit.slats(k,DARK,[0.0,1246.0,z+34.0],[54.0,6.0,5.0],4,13.0)
   kit.plate(k,FRAME,0,[[z-26.0,1168.0],[z-84.0,1168.0],[z-92.0,1244.0],[z-30.0,1250.0]],-44.0,44.0,4.0)
   kit.axle(k,[0.0,1169.0,z],[1.0,0.0,0.0],46.0,49.0,METAL,22)
   for x in [-1.0,1.0] { kit.cable(k,FRAME,[38.0*x,1192.0,z-22.0],[16.0*x,-20.0,-10.0],[88.0*x,1306.0,z-22.0],6.0,7,8) }
}

fn _waist(dict k,f64 z,f64 leg) {
   ;; An open column: ribbed post, two pistons and paired hoses.
   kit.on(k,2)
   kit.rod(k,FRAME,[0.0,992.0,z],[0.0,1169.0,z],23.0,20)
   kit.block(k,METAL,[0.0,1078.0,z+16.0],[38.0,142.0,23.0],5.0)
   kit.slats(k,FRAME,[0.0,1079.0,z+28.0],[32.0,8.0,3.0],6,20.0)
   for x in [-1.0,1.0] {
      kit.rod(k,METAL,[35.0*x,996.0,z+12.0],[35.0*x,1160.0,z+12.0],7.0)
      kit.rod(k,FRAME,[35.0*x,996.0,z+12.0],[35.0*x,1080.0,z+12.0],11.0)
      kit.cable(k,FRAME,[34.0*x,1004.0,z-4.0],[23.0*x,0.0,-32.0],[36.0*x,1184.0,z-14.0],6.0,7,8)
      kit.cable(k,METAL,[23.0*x,1010.0,z-12.0],[18.0*x,0.0,-20.0],[26.0*x,1186.0,z-34.0],4.0,7,8)
   }
   ;; Pelvis: a slate block between two dark collars.
   kit.on(k,1)
   kit.shell(k,SHELL,0,[[-55.0,leg+4.0,938.0,52.0,54.0,16.0],[-41.0,leg,936.0,62.0,66.0,18.0],[41.0,leg,936.0,62.0,66.0,18.0],[55.0,leg+4.0,938.0,52.0,54.0,16.0]])
   kit.turn(k,METAL,[0.0,994.0,z],[0.0,1.0,0.0],[[0.0,0.0],[42.0,0.0],[46.0,4.0],[46.0,13.0],[32.0,16.0],[30.0,34.0],[0.0,34.0]],20)
   for x in [-1.0,1.0] { kit.rod(k,METAL,[50.0*x,928.0,leg],[104.0*x,928.0,leg],46.0,22) kit.rod(k,FRAME,[58.0*x,928.0,leg],[72.0*x,928.0,leg],56.0,22) }
}

;; Follow both side faces of each tapered sleeve. End the inlay one
;; station short of the end caps so it cannot protrude into a hinge.
fn _sleeve(dict k,int finish,list rows) {
   kit.shell(k,finish,0,rows)
   for s in [-1.0,1.0] {
      mut list seam=[]
      for i in range(1,rows.len-1) {
         def r=rows[i]
         seam=seam.append([r[0],float(r[1])+s*float(r[3]),float(r[2])-12.0,0.85,1.6,0.35])
      }
      kit.shell(k,FRAME,0,seam)
   }
}

;; Shoulder, elbow and wrist lie on one line, so every part of the arm is
;; centred on y,z and square to the spine.
fn _arm(dict k,int collar,dict size) {
   def f64 y=size["arm_y"],z=size["arm_z"],a=size["shoulder"]
   def f64 e=a+float(size["upper_arm"]),w=e+float(size["forearm"])
   kit.on(k,collar)
   kit.rod(k,FRAME,[88.0,y,z],[152.0,y,z],37.0,20)
   kit.turn(k,METAL,[118.0,y,z],[1.0,0.0,0.0],[[0.0,0.0],[56.0,0.0],[59.0,2.5],[59.0,9.0],[56.0,11.0],[0.0,11.0]],24)
   ;; An open hood that sits low on the shoulder ball, level with the collar,
   ;; square to the arm and cut away below so the arm can hang and swing.
   kit.arch(k,SHELL,0,[[z+56.0,y-38.0,129.0,136.0],[z+56.0,y+10.0,129.0,a+22.0],[z+54.0,y+42.0,129.0,a+46.0],[z+27.0,y+66.0,129.0,a+49.0],
         [z-27.0,y+66.0,129.0,a+49.0],[z-54.0,y+42.0,129.0,a+46.0],[z-56.0,y+10.0,129.0,a+22.0],[z-56.0,y-38.0,129.0,136.0]],[z,y+16.0],8.0)
   kit.on(k,collar+1)
   kit.ball(k,FRAME,[a,y,z],35.0,18)
   kit.rod(k,FRAME,[a,y,z],[e,y,z],19.0)
   ;; The open hood ends before the outer hub. The upper and lower
   ;; sleeves stop short of the elbow and leave the drum exposed.
   kit.axle(k,[a+66.0,y,z],[0.0,0.0,1.0],44.0,48.0,SLATE,24)
   _sleeve(k,SHELL,[[a+111.0,z,y+3.0,36.0,36.0,12.0],[a+129.0,z,y+6.0,48.0,49.0,17.0],
         [a+158.0,z,y+6.0,48.0,49.0,17.0],[e-92.0,z,y+2.0,37.0,38.0,13.0],
         [e-58.0,z,y+2.0,34.0,35.0,12.0],[e-52.0,z,y+2.0,30.0,31.0,10.0]])
   kit.on(k,collar+2)
   kit.axle(k,[e,y,z],[0.0,0.0,1.0],34.0,41.0,FRAME,22)
   kit.rod(k,FRAME,[e,y,z],[w,y,z],17.0)
   _sleeve(k,SHELL,[[e+52.0,z,y,32.0,33.0,12.0],[e+68.0,z,y+2.0,44.0,46.0,16.0],
         [e+105.0,z,y+2.0,46.0,47.0,17.0],[w-96.0,z,y,40.0,41.0,14.0],
         [w-57.0,z,y,36.0,36.0,12.0],[w-46.0,z,y,30.0,30.0,10.0]])
   kit.turn(k,METAL,[w-46.0,y,z],[1.0,0.0,0.0],[[0.0,0.0],[28.0,0.0],[28.0,9.0],[24.0,11.0],[24.0,18.0],
         [28.0,20.0],[28.0,25.0],[24.0,28.0],[0.0,28.0]],22)
}

;; Palm down. A soft palm under one knuckle plate, and three-part fingers:
;; dark pads whose radii match the grip solver, so a pad meets what it holds,
;; with a slim armour plate along the back of each part.
fn _hand(dict k,list joint,int hand,int first) {
   def f64 x=joint[7]["at"][0],y=joint[7]["at"][1],z=joint[7]["at"][2]
   kit.on(k,hand)
   kit.ball(k,FRAME,[x,y,z],22.0,20)
   kit.shell(k,FRAME,0,[[x+8.0,z,y,23.0,14.0,7.0],[x+26.0,z+1.0,y,34.0,16.0,8.0],[x+70.0,z+0.5,y,37.0,13.5,7.0],[x+78.0,z,y,34.0,10.0,6.0]])
   ;; Back of the hand, narrow at the wrist, and a cuff that hides the ball.
   kit.shell(k,SHELL,0,[[x+17.0,z+0.5,y+15.0,19.0,4.0,3.0],[x+28.0,z+1.0,y+17.0,27.0,5.0,4.0],[x+58.0,z+1.0,y+16.0,34.0,4.5,4.0],[x+66.0,z+0.5,y+13.5,33.0,3.5,3.0]])
   kit.shell(k,SLATE,0,[[x+30.0,z+1.0,y+21.5,10.0,1.4,1.0],[x+52.0,z+1.0,y+20.5,14.0,1.4,1.0]])
   kit.turn(k,METAL,[x+4.0,y,z],[1.0,0.0,0.0],[[0.0,0.0],[21.5,0.0],[24.0,2.5],[24.0,8.0],[21.5,10.5],[0.0,10.5]],22)
   for i in range(5) {
      def f64 r=i==0 ? 10.0 : (i==4 ? 7.7 : 8.5)
      def dir=v.vunit(skeleton.FAN[i])
      ;; `back` points away from the palm, square to the finger.
      def side=v.vunit(v.vcross(dir,[0.0,1.0,0.0])),back=v.vcross(side,dir)
      for part in range(3) {
         def int left=22+3*i+part
         def at=joint[left]["at"]
         def f64 len=1000.0*(part<2 ? float(skeleton.PHALANGES[i][part]) : 0.82*float(skeleton.PHALANGES[i][1]))
         if part==0 {
            kit.on(k,hand)
            if i==0 {
               ;; The thumb grows out of a muscle at the heel of the palm.
               kit.rod(k,FRAME,[x+16.0,y-3.0,z+14.0],at,12.5,18)
               kit.rod(k,SHELL,[x+22.0,y+3.0,z+20.0],v.vadd(v.vmad([x+16.0,y-3.0,z+14.0],v.vsub(at,[x+16.0,y-3.0,z+14.0]),0.74),[0.0,5.0,0.0]),10.0,14)
            } else {
               kit.rod(k,FRAME,v.vmad(at,dir,-22.0),at,r*0.86,14)
               kit.rod(k,METAL,v.vmad(at,side,-0.62*r),v.vmad(at,side,0.62*r),r*1.06,14)
            }
         }
         kit.on(k,first+3*i+part)
         kit.ball(k,FRAME,at,r*0.98,14)
         if part<2 {
            kit.turn(k,FRAME,at,dir,[[0.0,len*0.10],[r*0.84,len*0.14],[r*0.95,len*0.34],[r*0.92,len*0.70],[r*0.80,len*0.90],[0.0,len*0.90]],14)
         } else {
            kit.turn(k,FRAME,at,dir,[[0.0,len*0.10],[r*0.84,len*0.14],[r*0.92,len*0.45],[r*0.86,len*0.85],[r*0.62,len+r*0.52],[r*0.28,len+r*0.80],[0.0,len+r*0.86]],14)
         }
         _nail(k,part==1 ? METAL : SHELL,at,dir,side,back,r,len*0.20,part<2 ? len*0.80 : len+r*0.22)
      }
   }
}

;; Six-sided armour along the back of one finger part, flush with its flanks.
fn _nail(dict k,int finish,list at,list dir,list side,list back,f64 r,f64 from,f64 to) {
   mut list rings=[]
   for t in [[from,0.80],[from+2.0,1.0],[to-2.5,0.95],[to,0.70]] {
      def f64 w=r*0.92*float(t[1])
      def list c=v.vmad(at,dir,float(t[0]))
      mut list ring=[]
      for q in [[-1.0,0.05],[-0.92,0.62],[-0.50,1.16],[0.50,1.16],[0.92,0.62],[1.0,0.05]] {
         ring=ring.append(v.vmad(v.vmad(c,side,w*float(q[0])),back,r*float(q[1])*(0.75+0.25*float(t[1]))))
      }
      rings=rings.append(ring)
   }
   kit.skin(k,finish,rings)
}

;; Hip, knee and ankle hang on one plumb line at x,z.
fn _leg(dict k,int thigh,f64 x,f64 z) {
   kit.on(k,thigh)
   ;; The hip barrel flares to a rim, then steps in towards its cap.
   kit.turn(k,SLATE,[x,928.0,z],[1.0,0.0,0.0],[[0.0,-46.0],[36.0,-46.0],[52.0,-28.0],[57.0,-24.0],[57.0,10.0],[54.0,14.0],[54.0,24.0],[46.0,44.0],[0.0,44.0]],24)
   kit.axle(k,[x,928.0,z],[1.0,0.0,0.0],42.0,48.0,METAL,22)
   kit.rod(k,FRAME,[x,900.0,z],[x,540.0,z],32.0,24)
   ;; The outer tubes end inside the hip barrel and the middle clamp.
   ;; The narrower piston shafts seat in the cuff above the moving knee.
   for s in [-1.0,1.0] {
      def f64 rod=x+20.0*s
      kit.rod(k,METAL,[rod,748.0,z+38.0],[rod,626.0,z+38.0],7.0)
      kit.rod(k,FRAME,[rod,913.0,z+38.0],[rod,742.0,z+38.0],9.5)
   }
   kit.rod(k,METAL,[x,914.0,z-40.0],[x,626.0,z-40.0],12.0)
   kit.block(k,FRAME,[x+37.0,751.0,z],[16.0,139.0,68.0],5.0,0)
   kit.turn(k,METAL,[x,820.0,z],[0.0,1.0,0.0],[[0.0,0.0],[49.0,0.0],[49.0,12.0],[45.0,12.0],[45.0,20.0],[54.0,20.0],[54.0,40.0],[0.0,40.0]],22)
   kit.turn(k,METAL,[x,680.0,z],[0.0,1.0,0.0],[[0.0,0.0],[41.0,0.0],[41.0,20.0],[33.0,24.0],[33.0,94.0],[45.0,98.0],[45.0,122.0],[0.0,122.0]],22)
   kit.block(k,SHELL,[x,735.0,z],[76.0,42.0,104.0],14.0,1)
   for s in [-1.0,1.0] { kit.block(k,SHELL,[x,735.0,z+53.0*s],[28.0,8.0,4.0],2.0) }
   ;; Three level cartridges on the outside of the thigh.
   for i in range(3) {
      def f64 y=796.0-45.0*float(i)
      kit.block(k,METAL,[x+51.0,y,z],[16.0,38.0,78.0],6.0,0)
      kit.block(k,i==1 ? SIGNAL : SHELL,[x+62.0,y,z],[8.0,29.0,68.0],4.0,0)
      for s in [-1.0,1.0] { kit.rod(k,DARK,[x+65.0,y,z+22.0*s],[x+68.0,y,z+22.0*s],3.4,10) }
   }
   kit.shell(k,SLATE,1,[[594.0,x,z,54.0,58.0,18.0],[598.0,x,z,57.0,61.0,19.0],[644.0,x,z,57.0,61.0,19.0],[648.0,x,z,54.0,58.0,18.0]])
   kit.rod(k,METAL,[x,580.0,z],[x,594.0,z],54.0,22)
   ;; Knee: a flared barrel. The shin hangs from it.
   kit.on(k,thigh+1)
   kit.turn(k,SLATE,[x,515.0,z],[1.0,0.0,0.0],[[0.0,-56.0],[38.0,-56.0],[56.0,-38.0],[57.0,-34.0],[57.0,-29.0],[53.0,-27.0],[53.0,27.0],[57.0,29.0],[57.0,34.0],[56.0,38.0],[38.0,56.0],[0.0,56.0]],24)
   kit.axle(k,[x,515.0,z],[1.0,0.0,0.0],37.0,57.0,METAL,20)
   kit.rod(k,FRAME,[x,480.0,z],[x,102.0,z],19.0,18)
   kit.block(k,FRAME,[x,460.0,z],[68.0,46.0,66.0],6.0,1)
   for s in [-1.0,1.0] {
      kit.rod(k,METAL,[x+26.0*s,476.0,z-38.0],[x+26.0*s,196.0,z-38.0],6.0)
      kit.rod(k,FRAME,[x+26.0*s,440.0,z-38.0],[x+26.0*s,268.0,z-38.0],10.0)
   }
   ;; Shin guard: flat in front, keeled behind, with a raised side panel.
   def f64 g=z-8.0
   kit.plate(k,SHELL,0,[[g+46.0,300.0],[g+58.0,452.0],[g+44.0,466.0],[g-30.0,462.0],[g-66.0,404.0],[g-68.0,372.0],[g-48.0,306.0],[g-34.0,298.0]],x-44.0,x+44.0,7.0)
   for s in [-28.0,0.0,28.0] { kit.plate(k,SHELL,0,[[g-26.0,302.0],[g-20.0,460.0],[g-34.0,464.0],[g-73.0,406.0],[g-75.0,372.0],[g-54.0,304.0]],x+s-10.0,x+s+10.0,3.0) }
   for s in [-1.0,1.0] {
      kit.plate(k,FRAME,0,[[g+34.0,314.0],[g+44.0,440.0],[g-24.0,446.0],[g-54.0,398.0],[g-54.0,374.0],[g-38.0,316.0]],x+41.0*s,x+45.0*s,1.0)
      kit.plate(k,SHELL,0,[[g+29.0,320.0],[g+39.0,434.0],[g-21.0,440.0],[g-49.0,396.0],[g-49.0,375.0],[g-34.0,321.0]],x+41.0*s,x+49.0*s,3.0)
   }
   ;; Each vent follows the sloped front edge of the shin guard.
   for h in [359.0,369.0,379.0] {
      def f64 face=g+46.0+(float(h)-300.0)*12.0/152.0
      kit.block(k,DARK,[x,h,face+0.5],[41.0,5.0,2.0],1.0)
   }
   kit.block(k,METAL,[x,298.0,z],[56.0,28.0,50.0],6.0,1)
   ;; Lower barrel, ankle sleeve and slate cuff.
   kit.turn(k,METAL,[x,252.0,z],[1.0,0.0,0.0],[[0.0,-52.0],[29.0,-52.0],[50.0,-36.0],[50.0,-31.0],[46.0,-29.0],[46.0,29.0],[50.0,31.0],[50.0,36.0],[29.0,52.0],[0.0,52.0]],24)
   kit.axle(k,[x,252.0,z],[1.0,0.0,0.0],26.0,53.0,METAL,20)
   kit.rod(k,FRAME,[x,186.0,z],[x,216.0,z],36.0,20)
   kit.shell(k,SLATE,1,[[134.0,x,z-8.0,32.0,24.0,10.0],[148.0,x,z-4.0,36.0,38.0,13.0],[168.0,x,z-2.0,36.0,43.0,14.0],[196.0,x,z,33.0,43.0,13.0],[202.0,x,z,30.0,38.0,12.0]])
}

;; A boot in two parts: a wedge that rises from the hinge to the ankle, and a
;; toe cap. Both stand on one flat sole, 8 mm above the origin.
fn _foot(dict k,int foot,f64 x,f64 z,f64 hinge) {
   kit.on(k,foot)
   kit.axle(k,[x,102.0,z],[1.0,0.0,0.0],24.0,33.0,METAL,24)
   kit.plate(k,DARK,0,[[z-72.0,8.0],[hinge+4.0,8.0],[hinge+4.0,20.0],[z-78.0,20.0]],x-44.0,x+44.0,4.0)
   kit.plate(k,FRAME,0,[[z-76.0,18.0],[hinge,18.0],[hinge,36.0],[z-78.0,36.0]],x-42.0,x+42.0,4.0)
   ;; Heel to instep in one shell, open around the ankle axle.
   kit.plate(k,SHELL,0,[[z-78.0,32.0],[hinge-7.0,32.0],[hinge-12.0,49.0],[z+34.0,72.0],[z+6.0,78.0],[z-34.0,82.0],[z-62.0,78.0],[z-80.0,56.0]],x-39.0,x+39.0,9.0)
   kit.plate(k,SLATE,0,[[hinge-22.0,44.0],[z+38.0,70.0],[z+32.0,77.0],[hinge-30.0,54.0]],x-20.0,x+20.0,3.0)
   for s in [-1.0,1.0] {
      ;; Ankle cheeks carry the axle; the heel spring runs down behind.
      kit.plate(k,METAL,0,[[z-34.0,58.0],[z+32.0,58.0],[z+20.0,106.0],[z+8.0,122.0],[z-10.0,122.0],[z-22.0,106.0]],x+33.0*s,x+41.0*s,3.0)
      kit.turn(k,FRAME,[x+41.0*s,102.0,z],[s,0.0,0.0],[[0.0,0.0],[13.0,0.0],[13.0,2.5],[9.0,5.0],[0.0,5.0]],18)
      kit.block(k,FRAME,[x+39.0*s,45.0,z-8.0],[5.0,8.0,84.0],2.0)
   }
   kit.rod(k,METAL,[x,74.0,z-64.0],[x,122.0,z-40.0],8.0,16)
   kit.rod(k,FRAME,[x,66.0,z-68.0],[x,98.0,z-52.0],12.5,18)
   kit.rod(k,METAL,[x-45.0,33.0,hinge],[x+45.0,33.0,hinge],14.0,24)
   for s in [-1.0,1.0] { kit.rod(k,FRAME,[x+43.0*s,33.0,hinge],[x+48.0*s,33.0,hinge],10.0,18) }
   ;; Two broad toes under one cap line, split by a narrow groove.
   kit.on(k,foot+1)
   for s in [-1.0,1.0] {
      def f64 a=x+2.5*s,b=x+43.5*s
      kit.plate(k,DARK,0,[[hinge-2.0,8.0],[hinge+84.0,8.0],[hinge+90.0,20.0],[hinge-2.0,20.0]],a,b,4.0)
      kit.plate(k,FRAME,0,[[hinge,18.0],[hinge+89.0,18.0],[hinge+88.0,30.0],[hinge,34.0]],a+s,b-s,3.0)
      kit.plate(k,SHELL,0,[[hinge+13.0,28.0],[hinge+89.0,26.0],[hinge+82.0,40.0],[hinge+52.0,52.0],[hinge+20.0,53.0],[hinge+13.0,46.0]],a+s,b-2.0*s,6.0)
   }
}

fn create(dict change={}) dict {
   "Build the player in memory: skin, T-pose skeleton and the nine movement clips."
   def size=skeleton.proportions(change),joint=skeleton.joints(size)
   def ctx=gb.document("Nytrix / Player"),k=kit.create(7)
   ctx["doc"]["materials"]=_finishes()
   def f64 z=size["spine_z"],x=size["leg_x"],leg=size["leg_z"]
   _head(k,z)
   _chest(k,z)
   if change.get("kelp",kelp()) {
      def mats=ctx["doc"]["materials"]
      mats[0]=_finish("Reef enamel",0.040,0.34,0.31,0.0,0.46)
      mats[4]=_finish("Coral",0.82,0.16,0.12,0.0,0.48)
      mats[5]["emissiveFactor"]=[0.06,0.95,0.80]
      _breather(k,z)
   }
   _waist(k,z,leg)
   for right in [false,true] {
      kit.mirror(k,right)
      _arm(k,right ? 8 : 4,size)
      _hand(k,joint,right ? 11 : 7,right ? 37 : 22)
      _leg(k,right ? 18 : 14,x,leg)
      _foot(k,right ? 20 : 16,x,leg,leg+float(size["toe_z"]))
   }
   skeleton.attach(ctx,joint,kit.mesh(k,ctx,"Player"),"Player",EYE,1.75)
   motion.bake(ctx,joint)
   ctx
}

fn load() dict {
   "The player as loaded glTF data, straight from memory. Free with gltf_free_data."
   def model=gb.model(create())
   def bytes raw=model["bin"]
   def ptr buffer=raw
   gltf.parse_gltf_str(json_encode(model["doc"]),"",{"ptr":buffer,"len":raw.len,"kind":"borrowed","owner":raw})
}

fn nodes() list {
   "Only the joints, as glTF nodes: what the grip solver needs."
   def ctx=gb.document("Nytrix / Player joints")
   skeleton.attach(ctx,skeleton.joints(skeleton.proportions()),0,"Player",EYE,1.75)
   ctx["doc"]["nodes"]
}

fn _inspect() {
   "Print the player's size and write the pictures or model asked for."
   def ctx=rig.create("motion")
   assert(ctx.len>0,"player scene")
   def output=cmn.env_trim("NY_PLAYER_EXPORT")
   if output!="" {
      assert(!file_exists(output),"choose a new path for the export")
      assert(gb.write_glb(ctx,output),"unable to write model")
      print("model",output)
   }
   def data=load()
   def doc=data["gltf"],body=geometry.soup(data)
   print("Player",body["count"],"vertices",body["faces"],"triangles",doc["skins"][0]["joints"].len,"joints",doc["animations"].len,"clips")
   def image=cmn.env_trim("NY_PLAYER_PREVIEW")
   if image!="" {
      def q=trace.query(),tree=tri.create(2),bar=tri.create(64)
      tri.add(tree,-8.0,0.0,-8.0,0.0,0.0,8.0,8.0,0.0,-8.0)
      tri.build(tree)
      for i in range(32) {
         def f64 a=float(i)*0.196349540849,b=a+0.196349540849
         def f64 y=3.0+0.02325*cos(a),z=0.02325*sin(a),yy=3.0+0.02325*cos(b),zz=0.02325*sin(b)
         tri.add(bar,-0.6,y,z,0.6,y,z,0.6,yy,zz)
         tri.add(bar,-0.6,y,z,0.6,yy,zz,-0.6,yy,zz)
      }
      tri.build(bar)
      def active=gait.player_binding(doc)
      def rider=controller.spawn(0.0,1.11,0.0,0.0)
      rider["placed"]=true
      def input={"bars":[[0.0,3.0,0.0,1.0]],"key_space":true,"key_w":true}
      mut dict swing={}
      for frame in range(47) {
         controller.advance(rider,q,tree,input,1.0/60.0)
         swing=gait.player_pose(active,rider,data)
      }
      def graph=sheet.create(3,2,520,560,[0.105,0.135,0.165])
      def colours=[[0.86,0.90,0.91],[0.20,0.24,0.28],[0.48,0.53,0.57],[0.34,0.42,0.46],[0.76,0.44,0.22],[1.0,0.64,0.16],[0.11,0.12,0.14]]
      def views=[["front",[0.0,0.89,0.0],1.04,"T-POSE"],[[0.45,0.1,1.0],[0.0,0.90,0.0],1.04,"IDLE"],
         ["rear",[0.0,0.90,0.0],1.04,"REAR"],[[-0.8,0.18,0.8],[0.0,0.90,0.0],1.04,"RUN"],
         [[1.0,0.23,-0.55],[0.0,2.38,-0.72],1.28,"SWING"],[[-0.9,0.64,-0.85],[-0.18,2.97,0.015],0.136,"GRIP"]]
      for i in range(views.len) {
         def view=views[i]
         sheet.view(graph,i,view[0],view[1],view[2],view[3])
         mut dict pose={}
         if i>=4 { pose=swing }
         elif i>0 {
            def name=i==3 ? "Run" : "Idle"
            pose=gltf.gltf_sample_animation(data,int(active["clips"][name]),0.28)
         }
         def mats=gltf.gltf_rebuild_animated_mats(data,pose)
         def ptr points=geometry.skin(data,body,mats)
         sheet.mesh(graph,points,body["index"],int(body["faces"]),colours,body["paint"])
         if i>=4 { sheet.tree(graph,bar,[0.99,0.59,0.21]) }
         free(points)
      }
      assert(sheet.save(graph,image),"unable to save preview")
      sheet.destroy(graph)
      free(q)
      tri.destroy(tree) tri.destroy(bar)
      print("preview",image)
   }
   geometry.release(body)
   gltf.gltf_free_data(data)
}

#main { _inspect() }
