;; Exercise the same remapped state that feeds the driving adapter.
use core
use core.os.render.viewer.engine.world.player.pad as pad
use core.os.render.viewer.engine.world.car.drivepad as drive
use core.os.render.viewer.engine.world.player.haptics as feel
use core.os.render.window.input as key
use core.os.time (msleep)

fn press(dict state,dict sim,int button) int {
   def buttons=[false,false,false,false,false,false,false,false,false,false,false,false,false,false,false]
   def axes=[0.6,0.0,0.0,0.0,0.18,0.67]
   _=pad.poll(true,[buttons,axes])
   buttons[button]=true
   _=pad.poll(true,[buttons,axes])
   state["rally_action"]=0
   assert(drive.read(state,sim),"driving consumes gamepad")
   int(state["rally_action"])
}

#main {
   assert(pad.sony_name("PS5 Controller") && pad.sony_name("Sony DualSense"),"wired and Bluetooth names")
   assert(!pad.sony_name("Xbox 360 Wireless Controller"),"a wireless Xbox controller keeps its icons")
   assert(pad.pressure(-1.0,true)==0.0 && pad.pressure(0.0,true)==0.5 && pad.pressure(0.5,true)==0.75,"signed travel")
   assert(pad.pressure(0.0,false)==0.0 && pad.pressure(0.5,false)==0.5,"unsigned travel")
   def gun={"held":0,"tools":[{"rounds":5}]}
   assert(feel.profile(gun,true)[0]==[0x25,2,4,2],"pistol break")
   gun["reload"]=0.2
   assert(feel.profile(gun,true)==[[],[]],"release during reload")
   assert(feel.profile({"punt_charge":1.2},true)[0]==[0x21,3,3,0],"charge")
   assert(feel.profile({"punt_charge":1.2},false)==[[],[]],"disabled")
   def state={"lab_scene":true,"rally_near":true},sim={}
   assert(press(state,sim,pad.X)==key.KEY_F,"enter")
   assert(press(state,sim,pad.Y)==key.KEY_F,"Triangle enters the car")
   assert(pad.hints(),"active controller")
   pad.keyboard()
   assert(pad.live() && !pad.hints(),"connected idle pad yields to keyboard")
   state["driving"]=true
   for pair in [[pad.UP,key.KEY_J],[pad.DOWN,key.KEY_T],[pad.RIGHT,key.KEY_P],[pad.LEFT,key.KEY_H],
      [pad.LB,key.KEY_Z],[pad.RB,key.KEY_X],[pad.X,key.KEY_R],[pad.Y,key.KEY_F],[pad.B,0],
      [pad.L3,0],[pad.R3,key.KEY_C],[pad.BACK,key.KEY_U]] {
      assert(press(state,sim,int(pair[0]))==int(pair[1]),"mapped button")
   }
   _=press(state,sim,pad.B)
   assert(float(sim["drive_nitro"])==1.0,"B burns nitro")
   ;; The gearbox is automatic: however long L3 is held it stays free.
   _=press(state,sim,pad.L3)
   msleep(400)
   def held=[false,false,false,false,false,false,false,false,false,true,false,false,false,false,false]
   _=pad.poll(true,[held,[0.6,0.0,0.0,0.0,0.18,0.67]])
   _=drive.read(state,sim)
   assert(int(state.get("rally_action",0))==0,"held L3 does nothing")
   _=press(state,sim,pad.A)
   print("controls",sim)
   assert(sim["key_space"] && float(sim["drive_steer"])>0.0 && float(sim["drive_steer"])<0.8,"progressive steering and handbrake")
   assert(float(sim["drive_gas"])>0.66 && float(sim["drive_brake"])>0.13,"analogue triggers")
   def f64 original=float(sim["drive_steer"])
   _=drive.read(state,sim,2.2,0.24,true)
   assert(float(sim["drive_steer"])<original && float(sim["drive_brake"])==0.0,"soft centre and pedal clearance")
   sim["drive_steer"]= -1.0
   _=drive.read(state,sim)
   assert(float(sim["drive_steer"])== -1.0,"keyboard steering wins over drift")
   state["drive_feedback"]={"impact":0.8,"abs":true,"shifts":1}
   feel.update(state,0.016)
   state["garage"]=true
   assert(press(state,sim,pad.LB)==key.KEY_LEFT && press(state,sim,pad.B)==key.KEY_U && press(state,sim,pad.A)==key.KEY_RIGHT,"garage actions")
   print("PAD-OK",pad.rumble_count())
   _=pad.release()
}
