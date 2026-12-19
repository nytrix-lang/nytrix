;; Run against an actual X11 server (including Xvfb).
use core
use core.os.render.window.platform.linux.x11 as x11

def dict w=x11.create_basic_window("Atom property regression",128,96,0,0)
assert(w.get("handle",0),"native X11 window")
def any d=w.get("display",0)
def any h=w.get("handle",0)
def any p=x11.intern_atom(d,"_NYTRIX_ATOM_ROUNDTRIP")
def any a=x11.intern_atom(d,"_NYTRIX_ATOM_A")
def any b=x11.intern_atom(d,"_NYTRIX_ATOM_B")
assert(p && a && b,"native atoms")
assert(x11.append_atom_property(d,h,p,a),"append A")
assert(x11.property_has_atom(d,h,p,a),"read A")
assert(x11.append_atom_property(d,h,p,a),"idempotent append")
assert(x11.append_atom_property(d,h,p,b),"append B")
assert(x11.property_has_atom(d,h,p,b),"read B")
assert(x11.remove_atom_property(d,h,p,a),"remove A")
assert(!x11.property_has_atom(d,h,p,a) && x11.property_has_atom(d,h,p,b),"only B remains")
assert(x11.remove_atom_property(d,h,p,b),"remove last atom")
assert(!x11.property_has_atom(d,h,p,b),"list empty")
assert(x11.destroy_basic_window(w),"destroy native window")
print("X11-ATOM-PROPERTY-OK")
