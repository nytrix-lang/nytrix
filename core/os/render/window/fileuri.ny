;; Local file-URI handling shared by native clipboard, drag/drop and Manager.
module core.os.render.window.fileuri(decode,encode,parse_list)
use core
use core.str as str
use core.encoding as codec
use core.os.path as path

fn decode(str uri) str {
   if uri.len==0 || uri.len>1048576 { return "" }
   def lower=str.lower(uri)
   mut str encoded=""
   if str.startswith(lower,"file://localhost/") { encoded=str.str_slice(uri,16,uri.len) }
   elif str.startswith(lower,"file:///") { encoded=str.str_slice(uri,7,uri.len) }
   elif str.startswith(lower,"file:/") && !str.startswith(lower,"file://") { encoded=str.str_slice(uri,5,uri.len) }
   else { return "" }
   if str.str_contains(encoded,"?") || str.str_contains(encoded,"#") || !codec.percent_is_valid(encoded) { return "" }
   for i in range(encoded.len) {
      def c=load8(encoded,i)
      if c<32 || c==127 { return "" }
   }
   mut str decoded=codec.percent_decode(encoded)
   for i in range(decoded.len) { if load8(decoded,i)==0 { return "" } }
   #windows { if decoded.len>=3 && load8(decoded,0)==47 && load8(decoded,2)==58 { decoded=str.str_slice(decoded,1,decoded.len) } } #endif
   path.is_abs(decoded) ? decoded : ""
}

fn encode(str file) str {
   if !path.is_abs(file) { return "" }
   for i in range(file.len) { if load8(file,i)==0 { return "" } }
   def clean=path.sep()=="\\" ? str.str_replace(file,"\\","/") : file
   def encoded=str.str_replace(codec.percent_encode(clean),"%2F","/")
   #windows { return "file:///"+str.str_replace(encoded,"%3A",":") } #endif
   "file://"+encoded
}

fn parse_list(str text) list {
   "Reject an entire malformed or nonlocal native file offer; never reinterpret an authority as a local path."
   if text.len>4194304 { return list(0) }
   mut list paths=list(0)
   for raw in str.split(text,"\n") {
      mut str line=raw
      if str.endswith(line,"\r") { line=str.str_slice(line,0,line.len-1) }
      if line=="" || str.startswith(line,"#") { continue }
      def str file=decode(line)
      if file=="" { return list(0) }
      paths=paths.append(file)
      if paths.len>10000 { return list(0) }
   }
   paths
}
