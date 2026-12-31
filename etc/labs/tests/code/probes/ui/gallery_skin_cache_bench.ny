;; Compare the reusable gallery pose scratch dictionary and node list with
;; the original per-frame allocation path. Run with ny --run=jit.
use core

def dict pose=dict(96)
def dict solids=dict(600)
def list joints=[]
for i in range(64) {
   pose[i]={"node":i,"T":[float(i),0.0,0.0]}
   joints=joints.append(i)
}

for i in range(300) { solids[i+64]=true }
def list exhibits=[]
for i in range(24) { exhibits=exhibits.append({"node":i+1000,"T":[1.0,2.0,3.0]}) }
def list dirty=[]
for idx in dict_keys(solids) { dirty=dirty.append({"node":int(idx)}) }

fn baseline(dict pose, list joints, dict solids, list exhibits) int {
   mut dict overrides=dict_clone(pose)
   mut list changed=[]
   for id in joints { changed=changed.append(overrides.get(id)) }
   for rec in exhibits { overrides[rec["node"]]=rec changed=changed.append(rec) }
   for idx in dict_keys(solids) { changed=changed.append({"node":int(idx)}) }
   overrides["__nodes"]=changed
   assert(overrides.len==pose.len+exhibits.len+1,"clone count")
   changed.len
}

fn reuse(dict cache, list changed, dict pose, list joints, dict solids, list exhibits) int {
   _=dict_clear(cache)
   _=dict_merge(cache,pose)
   _=changed.clear()
   for id in joints { changed=changed.append(cache.get(id)) }
   for rec in exhibits { cache[rec["node"]]=rec changed=changed.append(rec) }
   for idx in dict_keys(solids) { changed=changed.append({"node":int(idx)}) }
   cache["__nodes"]=changed
   assert(cache.len==pose.len+exhibits.len+1,"reuse count")
   changed.len
}

fn cached_nodes(dict pose, list changed, list joints, list dirty, list exhibits) int {
   def overrides=dict_clone(pose)
   _=changed.clear()
   for id in joints { changed=changed.append(overrides.get(id)) }
   for rec in exhibits { overrides[rec["node"]]=rec changed=changed.append(rec) }
   changed=changed.extend(dirty)
   overrides["__nodes"]=changed
   assert(overrides.len==pose.len+exhibits.len+1,"cached-node count")
   changed.len
}

fn cached_both(dict cache, list changed, dict pose, list joints, list dirty, list exhibits) int {
   _=dict_clear(cache)
   _=dict_merge(cache,pose)
   _=changed.clear()
   for id in joints { changed=changed.append(cache.get(id)) }
   for rec in exhibits { cache[rec["node"]]=rec changed=changed.append(rec) }
   changed=changed.extend(dirty)
   cache["__nodes"]=changed
   assert(cache.len==pose.len+exhibits.len+1,"cached-both count")
   changed.len
}

def dict cache=dict(128)
def list changed=list(512)
for i in range(100) {
   assert(baseline(pose,joints,solids,exhibits)==reuse(cache,changed,pose,joints,solids,exhibits),"count parity")
   assert(baseline(pose,joints,solids,exhibits)==cached_nodes(pose,changed,joints,dirty,exhibits),"node count parity")
   assert(baseline(pose,joints,solids,exhibits)==cached_both(cache,changed,pose,joints,dirty,exhibits),"both count parity")
}

def int n=800
mut int total=0
def int start0=ticks()
for i in range(n) { total+=baseline(pose,joints,solids,exhibits) }
def int t0=ticks()-start0
def int start1=ticks()
for i in range(n) { total+=reuse(cache,changed,pose,joints,solids,exhibits) }
def int t1=ticks()-start1
def int start2=ticks()
for i in range(n) { total+=cached_nodes(pose,changed,joints,dirty,exhibits) }
def int t2=ticks()-start2
def int start3=ticks()
for i in range(n) { total+=cached_both(cache,changed,pose,joints,dirty,exhibits) }
def int t3=ticks()-start3
print("gallery-cache-bench",n,"base_ns",t0,"reuse_ns",t1,"nodes_ns",t2,"both_ns",t3,"sum",total)
