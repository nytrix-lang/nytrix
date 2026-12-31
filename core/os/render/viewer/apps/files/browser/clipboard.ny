;; Manager clipboard payloads contain paths, not file contents. All mutations
;; still pass through transfers.batch and the native conflict-safe worker.
module core.os.render.viewer.apps.files.browser.clipboard(capture, resolve, entries, owns, native_entries, native_cut)
use core
use core.str as str
use core.os.render.window.fileuri as uri
use core.os.render.viewer.apps.files.ops.transfers as transfers
use core.os.render.viewer.apps.files.browser.locations as loc

fn capture(list rows,bool cut=false) dict {
   mut list paths=[]
   for row in rows { if row.len>1 { paths=paths.append(row[1]) } }
   def list valid=transfers.incoming(paths)
   if valid.len==0 { return {} }
   paths=[]
   for row in valid { paths=paths.append(row[1]) }
   {"paths":paths,"text":str.join(paths,"\n"),"cut":cut}
}

fn owns(dict local,str text) bool {
   local.len>0 && text!="" && text==to_str(local.get("text",""))
}

fn entries(dict local,str text) list {
   if text=="" { return list(0) }
   mut list paths=list(0)
   if owns(local,text) { paths=local.get("paths",list(0)) }
   else {
      for raw in str.split(text,"\n") {
         mut str line=raw
         if str.endswith(line,"\r") { line=str.str_slice(line,0,line.len-1) }
         if line=="" || line=="copy" || line=="cut" || str.startswith(line,"#") { continue }
         def parsed=loc.parse(line)
         if parsed.get("kind","")!="path" { return list(0) }
         paths=paths.append(to_str(parsed.get("value","")))
      }
   }
   transfers.incoming(paths)
}

fn resolve(dict local,str text) dict {
   def list items=entries(local,text)
   if items.len==0 { return dict(0) }
   {"rows":items,"cut":owns(local,text) && bool(local.get("cut",false))}
}

fn native_cut(dict offer) bool {
   !offer.get("owned",false) && offer.get("mime","")=="x-special/gnome-copied-files" && str.startswith(to_str(offer.get("text","")),"cut\n")
}

fn native_entries(dict local,dict offer) list {
   def text=to_str(offer.get("text",""))
   def mime=to_str(offer.get("mime",""))
   if mime=="text/uri-list" { return transfers.incoming(uri.parse_list(text)) }
   if mime=="x-special/gnome-copied-files" {
      if str.startswith(text,"cut\n") { return transfers.incoming(uri.parse_list(str.str_slice(text,4,text.len))) }
      if str.startswith(text,"copy\n") { return transfers.incoming(uri.parse_list(str.str_slice(text,5,text.len))) }
      return list(0)
   }
   entries(local,text)
}
