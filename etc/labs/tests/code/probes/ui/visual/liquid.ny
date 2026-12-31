use core
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.graphics.effects.liquid as fx
use core.os.render.viewer.graphics.environment.liquid as water

def a=water.volume("box",[-5,-4,-5,5,0,5],1,0.0)
def b=water.volume("waterfall",[-1,-3,-1,1,1,1],2,1.0)
b["density"]=3.0
def q=water.query([b,a],0.5,-1.0,0.0)
def list flow=q["current"]
assert(float(q["density"])==2.0 && float(flow[1])== -1.5,"half priority feather")
assert(float(water.query([a,b],0.5,-1.0,0.0)["density"])==float(q["density"]),"order")
assert(water.depth([water.volume("sphere",[0,0,0,5])],3.0,0.0,0.0)==4.0,"sphere")
assert(water.depth([water.volume("heightfield",[0,0,0,1,2,2,[1,2,3,4]])],0.5,1.0,0.5)==1.5,"bilinear")
def river=water.volume("river",[[0,2,0,1,2],[2,1,0,1,2],[4,0,1,1,2]])
assert(water.inside([river],2.0,0.4,0.0) && !water.inside([river],2.0,0.4,2.0),"spline banks")
def cells=water.volume("voxel",[0,0,0,1,1,1,[1,1,0,1],4])
assert(water.depth([cells],0.2,0.5,0.3)==1.5 && !water.inside([cells],0.2,2.5,0.3),"air pocket")
def left={},right={}
_=water.camera(left,[a],[0,1,0],1.0)
_=water.camera(right,[a],[0,-1,0],1.0)
assert(float(water.camera(left,[a],[0,-1,0],1.1)["lens"])==1.0,"crossing")
assert(float(water.camera(right,[a],[0,-1,0],1.1)["lens"])==0.0,"independent camera")
assert(float(water.camera(left,[a],[0,-1,0],4.0)["lens"])==0.0,"drain")
def c=water.volume("box",[-3,-4,-3,3,1,3],2,0.0)
c["blur"]=0.3
assert(float(water.query([b,c],0.0,-1.0,0.0)["blur"])==0.65,"equal priorities share coverage")
assert(!water.inside([a],6.0,-1.0,0.0) && water.depth([a],0.0,0.0,0.0)==0.0,"dry")
def list full=[0.0,0.0,1.0,1.0]
water.configure(0,2,0,1.0,1.0,1.0,1.0,1.0,1.0)
assert(fx.frame(left,[a],[0,-1,0],0.0,8.0,0.0,full).len==0 && water.inside([a],0.0,-1.0,0.0),"off leaves audio")
water.configure(1,2,2,1.0,1.0,0.0,1.0,1.0,1.0)
a["quality"]=0
def list first=fx.frame(left,[a],[0,-1,0],0.0,8.0,0.0,full)
assert(first.len==39 && int(first[8])==33 && float(first[23])==0.0,"screen quality and optics")
water.configure(2,1,0,1.0,1.0,1.0,1.0,1.0,1.0)
def list moved=fx.frame(left,[a],[0.5,-1,0],0.0,8.1,0.0,full)
assert(float(moved[36])==0.5 && int(moved[8])==2,"camera motion and volumetric mode")
def list proj=m.mat4_perspective(1.0,1.6,0.1,100.0)
def list yaw=m.mat4_mul(proj,m.mat4_look_at([0,0,0],[1,0,0],[0,1,0]))
def dict fixed={}
_=fx.frame(fixed,[a],[0,-1,0],0.0,9.0,0.0,full,1.0,0.0,0.0,false,0.36,proj)
def list spun=fx.frame(fixed,[a],[0,-1,0],0.0,9.1,0.0,full,1.0,0.0,0.0,false,0.36,yaw)
assert(float(abs(float(spun[10])+0.70710678))<0.00001 && float(spun[36])==0.0,"quarter turn, no translation")
def list still=fx.frame(fixed,[a],[0,-1,0],0.0,9.2,0.0,full,1.0,1.0,0.5,false,0.36,yaw)
assert(float(abs(float(still[10])))<0.00001 && float(abs(float(still[32])-0.795))<0.00001,"still camera, lightning and portal illumination")
assert(fx.frame({},[water.sea()],[0,4,0],-2.35,9.3,0.0,full).len==0,"dry view bypass")
print("LIQUID-VOLUMES-OK")
