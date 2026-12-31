;; Select the same body of water as the scene. The ear is at the camera,
;; independent of the swimmer's chest or the current water quality setting.
module core.os.render.viewer.play.museum.listener(sample,flow)
use core
use core.os.render.viewer.graphics.environment.liquid as liquid
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render.viewer.engine.world.exhibits.plan as plan

mut list _tank=[]
mut list _sea=[]
def list STILL=[0.0,0.0,0.0]
def dict DRY={"inside":false,"depth":0.0}

fn sample(list eye,bool lab,bool quarry,f64 level,list local=[]) dict {
   "Pass the still ocean level or the Quarry's occupied column height. Ocean displacement is applied once."
   def f64 x=float(eye[0]),y=float(eye[1]),z=float(eye[2])
   mut list bodies=[]
   if quarry {
      ;; The voxel query already rejects dry cells, paths under hanging
      ;; water and caves. Only the occupied column at the ear is relevant.
      if y<level {
         if local.len==0 { return {"inside":true,"depth":level-y,"current":STILL} }
         def column=liquid.volume("box",[x-0.5,y-1.0,z-0.5,x+0.5,level,z+0.5],-100,0.0)
         column["current"]=STILL
         bodies=[column]
      }
   } elif lab {
      if plan.pool_level(x,z)>y && y>= -plan.LAB_POOL_DEPTH {
         if _tank.len==0 {
            def b=plan.pool_bounds()
            def pool=liquid.volume("box",[b[0],-plan.LAB_POOL_DEPTH,b[2],b[1],b[4],b[3]],-100,0.0)
            pool["current"]=STILL
            _tank=[pool]
         }
         bodies=_tank
      }
   } else {
      if _sea.len==0 || float(_sea[0]["data"][0])!=level { _sea=[liquid.sea(level)] }
      def f64 depth=level+ocean.displacement(x,z)-y
      if depth<=0.0 && local.len==0 { return DRY }
      def f64 drift=depth>0.0 ? 0.16*ocean.wind()/(1.0+depth) : 0.0
      def w=_sea[0]
      w["current"]=[0.8854*drift,0.0,0.4648*drift]
      bodies=_sea
   }
   if local.len>0 { bodies=[].extend(bodies).extend(local) }
   if bodies.len==0 { return DRY }
   liquid.query(bodies,x,y,z)
}

fn flow(list point,bool lab,bool quarry,f64 level,list local=[]) list {
   "Sample current at the swimmer, independently of the camera. Inland water is still unless a flow volume covers it."
   if (lab || quarry) && local.len==0 { return STILL }
   sample(point,lab,quarry,level,local).get("current",STILL)
}
