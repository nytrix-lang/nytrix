;; Keywords: net bytes big-endian octets
;; Byte primitives shared by the network protocol modules.
;;
;; Two families: list<int> buffers (TLS, QUIC, HTTP/2 framing) and wire
;; strings read with load8 (TFTP, MQTT, SFTP). Every reader is bounds-checked
;; and returns -1 past the end; every writer masks values to octets.
module core.os.net.bytes(
   net_cat, net_bytes_eq, net_be16, net_be24, net_be32, net_put_u16, net_put_u24,
   net_put_u32, net_u32_list, net_str_be16, net_str_be32, net_str_u16, net_str_u32,
   net_quic_varint
)

use core
use core.math.bin (bytes_to_str)

;; a followed by b, each element masked to an octet.
fn net_cat(list a, list b) list<int> {
   mut out=list(a.len+b.len)
   __list_set_len(out,a.len+b.len)
   mut i=0
   while i<a.len {
      out[i]=int(a[i])&255
      i+=1
   }
   i=0
   while i<b.len {
      out[a.len+i]=int(b[i])&255
      i+=1
   }
   out
}

;; Octet-wise equality (lengths must match).
fn net_bytes_eq(list a, list b) bool {
   if a.len!=b.len { return false }
   mut i=0
   while i<a.len {
      if (int(a[i])&255)!=(int(b[i])&255) { return false }
      i+=1
   }
   true
}

fn net_be16(list b, int p) int {
   if p<0 || p+2>b.len { return -1 }
   ((int(b[p]) & 255) << 8) | (int(b[p+1]) & 255)
}

fn net_be24(list b, int p) int {
   if p<0 || p+3>b.len { return -1 }
   ((int(b[p]) & 255) << 16) | ((int(b[p+1]) & 255) << 8) | (int(b[p+2]) & 255)
}

fn net_be32(list b, int p) int {
   if p<0 || p+4>b.len { return -1 }
   ((int(b[p]) & 255) << 24) | ((int(b[p+1]) & 255) << 16) | ((int(b[p+2]) & 255) << 8) |
      (int(b[p+3]) & 255)
}

;; a followed by x as big-endian 2/3/4 octets (a fresh list).
fn net_put_u16(list a, int x) list<int> {
   mut out=list(a.len+2)
   mut i=0
   while i<a.len {
      out[i]=int(a[i]) & 255
      i+=1
   }
   out[a.len]=(x >> 8) & 255
   out[a.len+1]=x & 255
   out
}

fn net_put_u24(list a, int x) list<int> {
   mut out=list(a.len+3)
   mut i=0
   while i<a.len {
      out[i]=int(a[i]) & 255
      i+=1
   }
   out[a.len]=(x >> 16) & 255
   out[a.len+1]=(x >> 8) & 255
   out[a.len+2]=x & 255
   out
}

fn net_put_u32(list a, int x) list<int> {
   mut out=list(a.len+4)
   mut i=0
   while i<a.len {
      out[i]=int(a[i]) & 255
      i+=1
   }
   out[a.len]=(x >> 24) & 255
   out[a.len+1]=(x >> 16) & 255
   out[a.len+2]=(x >> 8) & 255
   out[a.len+3]=x & 255
   out
}

fn net_u32_list(int n) list<int> { [(n>>24)&255,(n>>16)&255,(n>>8)&255,n&255] }

;; Big-endian reads from a wire string; -1 past the end.
fn net_str_be16(str s, int p) int {
   if p<0 || p+2>s.len { return -1 }
   ((load8(s, p) & 255) << 8) | (load8(s, p + 1) & 255)
}

fn net_str_be32(str s, int p) int {
   if p<0 || p+4>s.len { return -1 }
   ((load8(s,p)&255)<<24)|((load8(s,p+1)&255)<<16)|((load8(s,p+2)&255)<<8)|(load8(s,p+3)&255)
}

fn net_str_u16(int n) str { bytes_to_str([(n >> 8) & 255, n & 255]) }

fn net_str_u32(int n) str { bytes_to_str([(n>>24)&255,(n>>16)&255,(n>>8)&255,n&255]) }

;; RFC 9000 variable-length integer in its shortest form (1, 2, 4 or 8
;; octets); [] outside 0..2^62-1. Shared by QUIC, TLS QUIC transport
;; parameters and HTTP/3 settings.
fn net_quic_varint(int value) list<int> {
   if value<0||value>4611686018427387903 { return [] }
   mut size=1
   if value>=1073741824 { size=8 }
   elif value>=16384 { size=4 }
   elif value>=64 { size=2 }
   mut out=list(size)
   __list_set_len(out,size)
   mut i=size-1
   while i>=0 { out[i]=value&255 value=value>>8 i-=1 }
   def prefix=size==1?0:(size==2?64:(size==4?128:192))
   out[0]=(int(out[0])&63)|prefix
   out
}
