;; Keywords: cartridge round shell bullet case primer brass
;; Cartridges, standing on their rim at the origin and pointing up. Each is a
;; turned primer, case and bullet: [radius, height] in mm.
module core.os.render.viewer.play.props.ammunition(names,create)
use core
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.play.props.draft as draft

fn names() list { ["Bullet9","Bullet45","Bullet50","Bullet556","Bullet762","Shell12"] }

;; Sides, turn of the first corner, soft shading, then the three profiles.
fn _round(str name) dict {
   if name=="Bullet9" {
      return {"steps":6,"turn":0.0,"soft":0,
         "primer":[[0,0.62],[2.12,0.62]],
         "case":[[2.12,0.62],[2.12,0],[5.01,0],[5.01,2.48],[4.09,2.48],[4.09,3.71],[5.01,3.71],[5.01,21.04],[4.73,21.04]],
         "tip":[[4.73,21.04],[4.73,22.27],[2.84,29.7],[0,29.7]]}
   }
   if name=="Bullet45" {
      return {"steps":8,"turn":0.5,"soft":1,
         "primer":[[0,0.13],[2.56,0.13],[3.17,0.61],[3.84,0.61]],
         "case":[[3.84,0.61],[3.84,0],[6.17,0],[6.17,1.76],[5.18,1.76],[5.18,2.85],[6.07,5.12],[6.07,22.45],[5.72,22.65]],
         "tip":[[5.72,22.65],[5.64,25.28],[4.78,28],[3.83,30.02],[2.58,31.35],[1.27,32.15],[0,32.4]]}
   }
   if name=="Bullet50" {
      return {"steps":8,"turn":0.5,"soft":1,
         "primer":[[0,0.16],[3.96,0.16],[4.66,0.75],[5.2,0.75]],
         "case":[[5.2,0.75],[5.2,0],[8.89,0],[10.07,1.18],[10.07,4.06],[7.67,4.06],[7.67,6.36],[10.38,9.39],[10.38,77.67],[7.8,83.28],[7.8,99.26],[6.92,99.57]],
         "tip":[[6.92,99.57],[6.55,107.22],[5.71,117.42],[4.67,126.28],[3.55,132.05],[2.47,135.08],[0,138]]}
   }
   if name=="Bullet556" {
      return {"steps":8,"turn":0.25,"soft":1,
         "primer":[[0,0],[2.22,0],[2.97,0.64],[3.72,1]],
         "case":[[3.72,1],[3.72,0.02],[5.9,0.06],[5.9,1.81],[4.52,1.88],[4.52,3.62],[6.08,4.74],[6.08,25.3],[4.77,32.31],[4.77,38.42],[3.93,38.62]],
         "tip":[[3.93,38.62],[3.64,42.45],[3.37,45.97],[3,49.32],[2.35,52.86],[1.51,55.54],[0.56,57.09],[0,57.4]]}
   }
   if name=="Bullet762" {
      return {"steps":8,"turn":0.5,"soft":1,
         "primer":[[0,0],[2.29,0],[2.91,1.38],[3.95,1.38]],
         "case":[[3.95,1.38],[3.95,0.13],[6.15,0.13],[6.15,2.24],[5.26,2.24],[5.26,3.92],[6.25,5.46],[6.23,33.43],[4.64,42.78],[4.64,49.36],[3.83,49.51]],
         "tip":[[3.83,49.51],[3.5,54.34],[3.21,58.91],[2.74,63.35],[1.71,67.83],[0.54,71.09],[0,71.2]]}
   }
   ;; A paper hull in a brass head, folded in over a grey wad.
   {"steps":9,"turn":0.5,"soft":1,"z":0.37,
      "primer":[[0,0],[4.97,0],[6.32,1.31],[7.73,1.31]],
      "case":[[7.73,1.31],[7.73,0.03],[12.13,0.03],[12.13,4.05],[11.35,4.21],[11.35,24.8],[9.67,25.22]],
      "tip":[[9.67,25.22],[9.67,70],[7.45,70],[7.45,66.84]],
      "wad":[[7.45,66.84],[0,66.84]]}
}

fn _finishes(str name) list {
   def f64 metal=name=="Shell12" ? 0.2 : 0.6
   mut list primer=[170,123,79],brass=[218,165,97],tip=[170,123,79]
   if name=="Bullet9" { primer=[231,157,25] brass=[231,157,25] tip=[184,101,13] }
   if name=="Bullet45" { brass=[165,141,115] tip=[147,147,145] }
   if name=="Bullet556" { primer=[118,104,93] brass=[165,141,115] tip=[147,147,145] }
   if name=="Bullet762" { brass=[216,147,72] tip=[145,95,58] }
   if name=="Shell12" { tip=[176,79,63] }
   mut list out=[]
   for row in [["Primer",primer],["Case",brass],["Bullet",tip],["Wad",[122,122,120]]] {
      def list c=row[1]
      out=out.append(draft.paint(row[0],int(c[0]),int(c[1]),int(c[2]),metal,0.55))
   }
   out
}

fn create(str name) dict {
   def spec=_round(name),ctx=draft.begin(name,_finishes(name)),k=kit.create(4,600,1800)
   def fr=draft.upright(0.0,0.0,float(spec.get("z",0.0)))
   def list parts=["primer","case","tip","wad"]
   for i in range(parts.len) {
      def rows=spec.get(parts[i],[])
      if rows.len>0 { draft.lathe(k,i,fr,int(spec["steps"]),rows,float(spec["turn"]),int(spec["soft"])*(i==2 ? 2 : 1)) }
   }
   _=kit.still(k,ctx,name)
   ctx
}
