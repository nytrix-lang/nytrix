;; Passive wire trace for the private Xvfb external-drag regression.
;; The harness explicitly supplies NY_DND_TRACE_DISPLAY=DISPLAY for its
;; newly allocated local server. Never attach to a user's desktop.
;; Record only the original drag protocol and pointer-event metadata.
use core
use core.common as common
use core.str as str
use core.mem (cstr)
use core.os (exit)
use core.os.render.window.platform.linux.x11 as x11

#link "libXtst.so.6"
#link "libX11.so.6"
#include <X11/Xlib.h>
#include <X11/extensions/record.h> link "libXtst.so.6"

extern "Xtst" {
   fn XRecordQueryVersion(ptr display,ptr major,ptr minor) i32
   fn XRecordAllocRange() ptr
   fn XRecordCreateContext(ptr display,i32 flags,ptr clients,i32 nclients,ptr ranges,i32 nranges) u64
   fn XRecordFreeData(ptr record)
   fn XRecordFreeContext(ptr display,u64 context) i32
}
extern "X11" {
   fn _range_free(ptr range) i32 as "XFree"
}
extern "c" {
   fn _line_puts(ptr line) i32 as "puts"
   fn _line_flush(ptr stream) i32 as "fflush"
}

def list names=["XdndEnter","XdndPosition","XdndStatus","XdndLeave","XdndDrop",
   "XdndFinished","XdndSelection","XdndActionCopy","XdndActionMove","text/uri-list","TARGETS"]
mut list atoms=[]

;; XRecord LP64 ABI: XID, Time and client_seq are unsigned longs;
;; category and client_swapped are 32-bit; data and data_len are 64-bit.
;; Range8 occupies two bytes, Range16 four, and ExtRange six.
def int ID_BASE=0
def int SERVER_TIME=8
def int CATEGORY=24
def int SWAPPED=28
def int DATA=32
def int DATA_LEN=40
def int RANGE_DELIVERED=16
def int RECORD_ALL_CLIENTS=3
def int RECORD_FROM_SERVER=0
def int RECORD_FROM_CLIENT=1
def int RECORD_START=4
def int X_SET_SELECTION_OWNER=22
def int X_CONVERT_SELECTION=24
def int X_SEND_EVENT=25
def int X_GRAB_POINTER=26
def int X_UNGRAB_POINTER=27

fn _private_display() bool {
   def str display=common.env_trim("DISPLAY")
   if display.len<2 || load8(display,0)!=58 ||
      display!=common.env_trim("NY_DND_TRACE_DISPLAY") { return false }
   ;; The fixture uses :N, not a TCP host or a forwarded display.
   for i in range(1,display.len) {
      def int digit=load8(display,i)
      if digit<48 || digit>57 { return false }
   }
   true
}

@effects(all)
fn _line(str value) {
   ;; Preserve line-buffered output even when redirected to a fixture log.
   _=_line_puts(cstr(value))
   _=_line_flush(0)
}

fn _hex(int value) str {
   ;; printf's %#x and %#lx omit the prefix for zero.
   if value==0 { return "0" }
   "0x"+str.to_hex(value)
}

fn _half(ptr p,int at,bool swapped) int {
   def int a=load8(p,at),b=load8(p,at+1)
   if swapped { return (a<<8)|b }
   a|(b<<8)
}

fn _word(ptr p,int at,bool swapped) int {
   def int a=_half(p,at,swapped),b=_half(p,at+2,swapped)
   if swapped { return (a<<16)|b }
   a|(b<<16)
}

fn _signed_half(ptr p,int at,bool swapped) int {
   def int value=_half(p,at,swapped)
   if value>=32768 { return value-65536 }
   value
}

fn _atom_index(int atom) int {
   for i in range(atoms.len) {
      if int(atoms[i])==atom { return i }
   }
   -1
}

fn _atom_name(int atom) str {
   def int i=_atom_index(atom)
   if i>=0 { return to_str(names[i]) }
   "other"
}

fn _selection(int atom) bool { atom==int(atoms[6]) }

@noinline
@effects(all)
fn _event(ptr p,bool swapped,str direction,int destination,int client,int server_time) {
   def int typ=load8(p,0)&127
   def str prefix=direction+" "
   def str source=" client="+_hex(client)
   if typ==x11.ClientMessage && load8(p,1)==32 {
      def int index=_atom_index(_word(p,8,swapped))
      if index>=0 && index<9 {
         def str payload=_hex(_word(p,12,swapped))+","+_hex(_word(p,16,swapped))+","+
            _hex(_word(p,20,swapped))+","+_hex(_word(p,24,swapped))+","+_hex(_word(p,28,swapped))
         _line(prefix+to_str(names[index])+source+" dest="+_hex(destination)+
            " window="+_hex(_word(p,4,swapped))+" data="+payload+" time="+to_str(server_time))
      }
   } elif typ==x11.ButtonPress || typ==x11.ButtonRelease || typ==x11.EnterNotify || typ==x11.LeaveNotify {
      mut str name="LeaveNotify"
      if typ==x11.ButtonPress { name="ButtonPress" }
      elif typ==x11.ButtonRelease { name="ButtonRelease" }
      elif typ==x11.EnterNotify { name="EnterNotify" }
      _line(prefix+name+source+" window="+_hex(_word(p,12,swapped))+" detail="+to_str(load8(p,1))+
         " root="+to_str(_signed_half(p,20,swapped))+","+to_str(_signed_half(p,22,swapped))+
         " state="+_hex(_half(p,28,swapped))+" time="+to_str(_word(p,4,swapped)))
   } elif typ==x11.SelectionRequest && _selection(_word(p,16,swapped)) {
      _line(prefix+"SelectionRequest"+source+" owner="+_hex(_word(p,8,swapped))+
         " requestor="+_hex(_word(p,12,swapped))+" target="+_atom_name(_word(p,20,swapped))+
         " time="+to_str(_word(p,4,swapped)))
   } elif typ==x11.SelectionNotify && _selection(_word(p,12,swapped)) {
      _line(prefix+"SelectionNotify"+source+" requestor="+_hex(_word(p,8,swapped))+
         " target="+_atom_name(_word(p,16,swapped))+" property="+_hex(_word(p,20,swapped))+
         " time="+to_str(_word(p,4,swapped)))
   } elif typ==x11.SelectionClear && _selection(_word(p,12,swapped)) {
      _line(prefix+"SelectionClear"+source+" owner="+_hex(_word(p,8,swapped))+
         " time="+to_str(_word(p,4,swapped)))
   }
}

@noinline
@effects(all)
fn _requests(ptr p,int size,bool swapped,int client,int server_time) {
   def str source=" client="+_hex(client)
   mut int at=0
   while at+4<=size {
      def ptr q=ptr_add(p,at)
      def int length=_half(q,2,swapped)*4
      if length<4 || length>size-at { break }
      def int op=load8(q,0)
      if op==X_SEND_EVENT && length>=44 {
         _event(ptr_add(q,12),swapped,"SEND",_word(q,4,swapped),client,server_time)
      } elif op==X_GRAB_POINTER && length>=24 {
         _line("REQUEST GrabPointer"+source+" window="+_hex(_word(q,4,swapped))+
            " owner_events="+to_str(load8(q,1))+" mask="+_hex(_half(q,8,swapped))+
            " time="+to_str(_word(q,20,swapped)))
      } elif op==X_UNGRAB_POINTER && length>=8 {
         _line("REQUEST UngrabPointer"+source+" time="+to_str(_word(q,4,swapped)))
      } elif op==X_SET_SELECTION_OWNER && length>=16 && _selection(_word(q,8,swapped)) {
         _line("REQUEST SetSelectionOwner"+source+" owner="+_hex(_word(q,4,swapped))+
            " time="+to_str(_word(q,12,swapped)))
      } elif op==X_CONVERT_SELECTION && length>=24 && _selection(_word(q,8,swapped)) {
         _line("REQUEST ConvertSelection"+source+" requestor="+_hex(_word(q,4,swapped))+
            " target="+_atom_name(_word(q,12,swapped))+" time="+to_str(_word(q,20,swapped)))
      }
      at+=length
   }
}

@noinline
@effects(all)
fn _intercept(ptr closure,ptr record) {
   if !record { return }
   def int category=load32_h(record,CATEGORY)
   if category==RECORD_START {
      _line("TRACE-READY")
   } elif category==RECORD_FROM_SERVER || category==RECORD_FROM_CLIENT {
      def bool swapped=load32_h(record,SWAPPED)!=0
      def int client=load64_h(record,ID_BASE)
      def int server_time=load64_h(record,SERVER_TIME)
      def ptr data=load64(record,DATA)
      def int words=load64_h(record,DATA_LEN)
      ;; XRecord expresses length in four-byte units. The captured request
      ;; types are fixed size; reject unreasonable or malformed lengths.
      if data && words>0 && words<=1048576 {
         def int size=words*4
         if category==RECORD_FROM_SERVER {
            mut int at=0
            while at+32<=size {
               _event(ptr_add(data,at),swapped,"DELIVER",0,client,server_time)
               at+=32
            }
         } else { _requests(data,size,swapped,client,server_time) }
      }
   }
   XRecordFreeData(record)
}

@effects(all)
fn run() int {
   if OS!="linux" || !(ARCH=="x86_64" || ARCH=="aarch64") || !_private_display() {
      eprint("Trace requires the harness's private local Xvfb DISPLAY.")
      return 1
   }
   ;; Do not specify a second display name: both connections use exactly
   ;; the DISPLAY validated above, with no named-display fallback.
   def ptr control=x11.open_display()
   if !control { return 1 }
   def ptr stream=x11.open_display()
   if !stream { _=x11.close_display(control) return 1 }
   def ptr info=zalloc(16)
   if !info { _=x11.close_display(stream) _=x11.close_display(control) return 3 }
   if XRecordQueryVersion(control,info,ptr_add(info,4))==0 {
      free(info)
      _=x11.close_display(stream) _=x11.close_display(control)
      return 2
   }
   for name in names {
      atoms=atoms.append(int(x11.intern_atom(control,to_str(name))))
   }
   def ptr range=XRecordAllocRange()
   if !range {
      free(info)
      _=x11.close_display(stream) _=x11.close_display(control)
      return 3
   }
   ;; Only the original core requests and delivered events; no extension
   ;; requests, replies, device events, or selection payloads are logged.
   store8(range,X_SET_SELECTION_OWNER,0)
   store8(range,X_UNGRAB_POINTER,1)
   store8(range,x11.ButtonPress,RANGE_DELIVERED)
   store8(range,x11.ClientMessage,RANGE_DELIVERED+1)
   store64_h(info,RECORD_ALL_CLIENTS,0)
   store64_h(info,range,8)
   def u64 context=XRecordCreateContext(control,0,info,1,ptr_add(info,8),1)
   _=_range_free(range)
   free(info)
   if context==0 {
      _=x11.close_display(stream) _=x11.close_display(control)
      return 4
   }
   _=x11.sync(control,false)
   def int enabled=XRecordEnableContext(stream,context,_intercept,0)
   _=XRecordFreeContext(control,context)
   _=x11.close_display(stream)
   _=x11.close_display(control)
   if enabled!=0 { return 0 }
   5
}

exit(run())
