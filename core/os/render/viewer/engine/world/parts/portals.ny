;; Museum destinations are chosen explicitly from the pause menu.
;; The sandbox's paired gate tool is local to the current simulation.
module core.os.render.viewer.engine.world.parts.portals(destinations,request,views)
use core
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.engine.world.player.savegame as savegame
use core.os.render.viewer.engine.world.parts.aperture as aperture

fn destinations(str here) list {
   if here!=route.lab && here!=route.park && here!=route.quarry { return [] }
   mut list choices=[]
   for spec in [route.lab,route.quarry] {
      if spec!=here { choices=choices.append([route.title(spec),spec]) }
   }
   choices
}

fn request(dict state,str here,str dest) bool {
   "Queue one menu transfer, with a clear landing in the chosen scene."
   if state.contains("travel") { return false }
   for choice in destinations(here) {
      if choice[1]!=dest { continue }
      if state.contains("drill") { savegame.flush(state["drill"]) }
      def str spawn=dest==route.lab ? "0,0.3,-28,0" : (dest==route.park ? "-3,1,-20,180" : "0,0.3,6.8,0")
      state["travel"]={"spec":dest,"arrive":spawn,"title":choice[0]}
      return true
   }
   false
}

fn views(dict state) list {
   def pair=state.get("drill",{}).get("gates",[])
   if !is_list(pair) || pair.len!=2 || !aperture.valid(pair[0]) || !aperture.valid(pair[1]) { return [] }
   [[pair[0],pair[1],""],[pair[1],pair[0],""]]
}
