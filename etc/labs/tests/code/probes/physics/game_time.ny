use core
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.math.physics.storage as st
use core.math.physics.world as world
use core.math.physics.bvh (write_f,read_f)
use core.os.render.viewer.engine.world.exhibits.suite as time

def ptr w=st.create(2)
def state={"world":w,"player":{"x":0.0,"hand":[1,2,3]},"player_pose":{14:{"R":[0,0,0,1]}},"drill":{"tools":[{"rounds":5}]}}
def sim={"cam_x":0.0,"yaw":2.0}
for i in range(4) {
   state["player"]["x"]=float(i)
   state["player"]["hand"][1]=i
   state["drill"]["tools"][0]["rounds"]=5-i
   sim["cam_x"]=float(i)
   write_f(w,3,float(i*12))
   time.record(state,sim,0.1) time.record(state,sim,0.1)
}

assert(time.repeat_step(state,-1,0.016) && !time.repeat_step(state,-1,0.016),"single step")
_=time.scrub(state,-1)
time.apply_camera(state,sim)
assert(sim["cam_x"]==2.0 && state["player"]["hand"][1]==2 && read_f(w,3)==24.0,"world, camera and hand rewind")
assert(state["drill"]["tools"][0]["rounds"]==3 && state["player_pose"].get(14)["R"][3]==1,"weapon and rig rewind")
state["player"]["hand"][1]=99
_=time.scrub(state,1)
assert(time.held(state) && state["player"]["x"]==3.0,"seek forward")
_=time.scrub(state,-1)
assert(state["player"]["hand"][1]==2,"no alias")
time.resume(state,true)
assert(state["player"]["x"]==3.0 && !time.held(state),"live")
_=time.scrub(state,-2)
time.resume(state)
assert(state["timeline"]["count"]==2 && !time.held(state),"branch")
state["lan_active"]=true
_=time.scrub(state,-1)
assert(!time.held(state),"offline only")
state["lan_active"]=false
def props=loose.create(0)
state["drill"]["loose"]=props
def tool=state["drill"]["tools"][0]
tool["owned"]=true tool["body"]=0
for i in range(124) {
   state["player"]["x"]=float(i)
   time.record(state,sim,0.1) time.record(state,sim,0.1)
}

def id=loose.toss(props,"tool",[1.0,2.0,3.0],[0.0,0.0,0.0,1.0],[0.2,0.1,0.3],1.0,[0.0,0.0,0.0],[0.0,0.0,0.0])
tool["body"]=id tool["owned"]=false
time.record(state,sim,0.1) time.record(state,sim,0.1)
_=time.scrub(state,-1)
assert(tool["owned"] && props["items"].len==0,"undo drop")
_=time.scrub(state,1)
assert(!tool["owned"] && loose.frame(props,id).len==2,"restore dropped body")
_=time.scrub(state,-500)
assert(state["player"]["x"]==5.0,"oldest retained after wrap")
assert(time.diagnostics(state).len>=1,"solver readout")
loose.destroy(props)
world.release(state)
print("GAME-TIME-OK")
