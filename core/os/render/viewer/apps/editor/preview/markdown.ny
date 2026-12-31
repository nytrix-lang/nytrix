;; Markdown presentation and rich paste. Source lines remain the edit model.
module core.os.render.viewer.apps.editor.preview.markdown(from_html, spans, block, comment_row, image_destination, fence_marker, fence_closes, badge, center_rows, table_cells, visible_text, word_range)
use core
use core.str as str
use core.encoding as encoding
use core.math (min, max)

fn _entities(str text) str {
   if str.find(text,"&") < 0 { return text }
   def named = {"amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","mdash":"—","ndash":"–","hellip":"…","copy":"©"}
   mut out = str.Builder(text.len)
   mut i = 0
   while i < text.len {
      if load8(text,i) == 38 {
         mut j = i+1
         while j < text.len && j-i < 14 && load8(text,j) != 59 { j+=1 }
         if j < text.len && load8(text,j) == 59 {
            def key = str._substr(text,i+1,j)
            mut value = named.get(key,"")
            if str.startswith(key,"#") {
               def hex = str.startswith(str.lower(key),"#x")
               mut k = hex ? 2 : 1
               mut n = 0
               while k < key.len {
                  def b = load8(key,k)
                  if !str.ascii_is_hex_digit(b) || (!hex && !str.ascii_is_digit(b)) { n=0 break }
                  n = n * (hex ? 16 : 10) + str.hex_val(b)
                  k+=1
               }
               if n>0 && n<=1114111 && (n<55296 || n>57343) { value = str.chr(n) }
            }
            if value.len>0 { out=str.builder_append(out,value) i=j+1 continue }
         }
      }
      out=str.builder_append_byte(out,load8(text,i))
      i+=1
   }
   def result=str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _attr(str tag, str name) str {
   mut i=0
   while i<tag.len {
      while i<tag.len && str.ascii_is_space(load8(tag,i)) { i+=1 }
      def start=i
      while i<tag.len && !str.ascii_is_space(load8(tag,i)) && load8(tag,i)!=61 { i+=1 }
      def key=str.lower(str._substr(tag,start,i))
      while i<tag.len && str.ascii_is_space(load8(tag,i)) { i+=1 }
      if i>=tag.len || load8(tag,i)!=61 { continue }
      i+=1
      while i<tag.len && str.ascii_is_space(load8(tag,i)) { i+=1 }
      if i>=tag.len { break }
      def q=load8(tag,i)
      def quoted=q==34 || q==39
      if quoted { i+=1 }
      def pos=i
      while i<tag.len && (quoted ? load8(tag,i)!=q : !str.ascii_is_space(load8(tag,i))) { i+=1 }
      if key==name { return _entities(str._substr(tag,pos,i)) }
      if quoted { i+=1 }
   }
   ""
}

fn _url(str raw) str {
   def url=str.strip(raw)
   def lower=str.lower(url)
   if url.len>8192 || str.find(url,"\n")>=0 || str.find(url,"\r")>=0 { return "" }
   if str.find(url,":")>=0 && !str.startswith(lower,"http:") && !str.startswith(lower,"https:") && !str.startswith(lower,"mailto:") { return "" }
   str.str_replace(str.str_replace(str.str_replace(url," ","%20"),"(","%28"),")","%29")
}

fn _code_language(str tag) str {
   for name in str.split(_attr(tag,"class")," ") {
      if str.startswith(name,"language-") || str.startswith(name,"lang-") {
         def lang=str._substr(name,str.find(name,"-")+1,name.len)
         if lang.len>0 && lang.len<=32 && str.find(lang,"`")<0 && str.find(lang,"\n")<0 && str.find(lang,"\r")<0 { return lang }
      }
   }
   ""
}

fn _clipboard_offset(str html,str key) int {
   def at=str.find(html,key)
   if at<0 || at>1024 { return -1 }
   def start=at+key.len
   mut end=start
   while end<html.len && end-start<10 && str.ascii_is_digit(load8(html,end)) { end+=1 }
   if end==start { return -1 }
   def value=int(str._substr(html,start,end))
   value<=html.len ? value : -1
}

fn from_html(str source) str {
   "Converts a browser clipboard fragment locally. Never loads linked content."
   if source.len==0 || source.len>4194304 { return "" }
   def start=str.find(source,"<!--StartFragment-->")
   def stop=str.find(source,"<!--EndFragment-->")
   mut i=start>=0 ? start+20 : 0
   mut end=stop>i ? stop : source.len
   if start<0 && str.startswith(source,"Version:") {
      def first=_clipboard_offset(source,"StartFragment:")
      def last=_clipboard_offset(source,"EndFragment:")
      if first>=0 && last>first { i=first end=last }
      else { i=max(0,str.find(source,"<")) }
   }
   mut out=str.Builder(min(65536,source.len+32))
   mut gap=0
   mut pre=false
   mut pre_start=false
   mut fence="```"
   mut tag_search=""
   mut skip=""
   mut link=""
   mut lists=[]
   mut columns=0
   mut first_row=false
   def marks={"strong":"**","b":"**","i":"*","em":"*","del":"~~","s":"~~","strike":"~~","code":"`","kbd":"`"}
   while i<end {
      mut chunk=""
      mut after=0
      if load8(source,i)!=60 {
         def a=i
         while i<end && load8(source,i)!=60 { i+=1 }
         if skip.len>0 { continue }
         chunk=_entities(str._substr(source,a,i))
         pre_start=false
         if !pre {
            if str.strip(chunk).len==0 && (gap>0 || str.find(chunk,"\n")>=0) { continue }
            chunk=str.str_replace(str.str_replace(chunk,"\r",""),"\n"," ")
         }
      } else {
         def a=i+1
         i+=1
         mut quote=0
         while i<end {
            def c=load8(source,i)
            if quote!=0 { if quote==c { quote=0 } }
            elif c==34 || c==39 { quote=c }
            elif c==62 { break }
            i+=1
         }
         if i>=end { break }
         def tag=str.strip(str._substr(source,a,i))
         i+=1
         def close=str.startswith(tag,"/")
         def offset=close ? 1 : 0
         mut k=offset
         while k<tag.len && str.ascii_is_alnum(load8(tag,k)) { k+=1 }
         def name=str.lower(str._substr(tag,offset,k))
         if skip.len>0 { if close && name==skip { skip="" } continue }
         if name=="script" || name=="style" || name=="head" || name=="noscript" || name=="svg" {
            if !close && !str.endswith(tag,"/") { skip=name }
            continue
         }
         if name=="pre" {
            pre=!close
            pre_start=pre
            gap=close ? 1 : 2
            if !close {
               if tag_search=="" { tag_search=str.lower(source) }
               def end_pre=str.find_from(tag_search,"</pre",i)
               def content=_entities(str._substr(source,i,end_pre>=0 ? end_pre : end))
               mut longest=2
               mut pos=0
               while pos<content.len {
                  if load8(content,pos)!=96 { pos+=1 continue }
                  def run=_run_end(content,pos,96)
                  longest=max(longest,run-pos)
                  pos=run
               }
               fence=str.repeat("`",longest+1)
            }
            chunk=fence+(close ? "" : _code_language(tag))
            after=close ? 2 : 1
            if chunk.len>fence.len { pre_start=false }
         } elif pre {
            if name=="code" && pre_start && !close {
               def lang=_code_language(tag)
               if lang!="" { out=str.builder_append(out,lang) }
               pre_start=false
            }
            if name=="br" { chunk="\n" }
         }
         elif name=="br" { gap=max(gap,1) }
         elif name=="hr" { gap=2 chunk="---" after=2 }
         elif name=="div" || name=="section" || name=="article" { gap=max(gap,1) }
         elif name=="p" { if lists.len==0 { gap=2 } }
         elif name.len==2 && load8(name,0)==104 && load8(name,1)>=49 && load8(name,1)<=54 {
            gap=2
            if !close { chunk=str.repeat("#",int(load8(name,1)-48))+" " }
         } elif name=="ul" || name=="ol" {
            if close { if lists.len>0 { lists.pop() } }
            elif lists.len<48 { lists=lists.append(name=="ol" ? 1 : 0) }
            gap=lists.len==0 ? 2 : 1
         } elif name=="li" {
            gap=1
            if !close {
               def idx=lists.len-1
               def n=idx>=0 ? int(lists.get(idx,0)) : 0
               chunk=str.repeat("  ",int(max(0,idx)))+(n>0 ? to_str(n)+". " : "- ")
               if n>0 { lists[idx]=n+1 }
            }
         } elif name=="blockquote" { gap=2 if !close { chunk="> " } }
         elif name=="table" { first_row=true gap=2 }
         elif name=="tr" {
            if !close { gap=max(1,gap) columns=0 chunk="|" }
            elif first_row && columns>0 { chunk="\n|"+str.repeat(" --- |",int(min(columns,256))) first_row=false }
            after=close ? 1 : 0
         } elif name=="th" || name=="td" { if !close { columns+=1 } chunk=close ? " |" : " " }
         elif name=="a" {
            if close { if link.len>0 { chunk="]("+link+")" } link="" }
            else { link=_url(_attr(tag,"href")) if link.len>0 { chunk="[" } }
         } elif name=="img" {
            def url=_url(_attr(tag,"src"))
            def alt=str.str_replace(_attr(tag,"alt"),"]","\\]")
            chunk=url.len>0 ? "!["+alt+"]("+url+")" : alt
         } else { chunk=marks.get(name,"") }
      }
      if chunk.len==0 { continue }
      if gap>0 { out=str.builder_append(out,gap>1 ? "\n\n" : "\n") }
      out=str.builder_append(out,chunk)
      gap=after
   }
   def text=str.strip(str.builder_to_str(out))
   str.builder_free(out)
   text
}

fn comment_row(str raw,bool inside=false) list {
   "Return the visible byte start and continued comment state. Fenced code bypasses this."
   mut int start=0
   mut bool hiding=inside
   while start<raw.len || hiding {
      if hiding {
         def end=str.find_from(raw,"-->",start)
         if end<0 { return [-1,true] }
         start=end+3
         hiding=false
      }
      while start<raw.len && str.ascii_is_space(load8(raw,start)) { start+=1 }
      if start+4<=raw.len && str._substr(raw,start,start+4)=="<!--" {
         start+=4
         hiding=true
      } else { break }
   }
   if start>=raw.len && (inside || str.startswith(str.strip(raw),"<!--")) { return [-1,false] }
   ;; Keep the original indentation for ordinary lines.
   if !inside && !str.startswith(str.strip(raw),"<!--") { return [0,false] }
   [start,hiding]
}

fn fence_marker(str line) int {
   mut i=0
   while i<line.len && i<4 && load8(line,i)==32 { i+=1 }
   if i>3 || i+2>=line.len { return 0 }
   def marker=load8(line,i)
   if marker!=96 && marker!=126 { return 0 }
   mut j=i
   while j<line.len && load8(line,j)==marker { j+=1 }
   j-i>=3 ? marker | ((j-i)<<8) : 0
}

fn fence_closes(str line,int open,int marker) bool {
   open!=0 && marker>=open && (marker&255)==(open&255) && str.strip(line).len==(marker>>8)
}

fn _all_digits(str s) bool {
   if s.len==0 { return false }
   mut int i=0
   while i<s.len { if !str.ascii_is_digit(load8(s,i)) { return false } i+=1 }
   true
}

fn _html_attr(str tag,str name) str {
   "Value of attribute `name` in one HTML start tag (quoted or bare), or empty."
   def low=str.lower(tag)
   mut int at=0
   while at<low.len {
      def found=str.find_from(low,name+"=",at)
      if found<0 { return "" }
      def before=found>0 ? load8(low,found-1) : 32
      at=found+name.len+1
      if !str.ascii_is_space(before) { continue }
      if at>=tag.len { return "" }
      def q=load8(tag,at)
      if q==34 || q==39 {
         def end=str.find_from(tag,q==34 ? "\"" : "'",at+1)
         return end<0 ? "" : str._substr(tag,at+1,end)
      }
      mut int end=at
      while end<tag.len && !str.ascii_is_space(load8(tag,end)) && load8(tag,end)!=62 && load8(tag,end)!=47 { end+=1 }
      return str._substr(tag,at,end)
   }
   ""
}

fn _html_image(str line) str {
   "Markdown image text for a line that is exactly one <img ...> tag, else empty."
   if line.len<6 || !str.startswith(str.lower(line),"<img") || !str.endswith(line,">") { return "" }
   if !str.ascii_is_space(load8(line,4)) || str.find_from(line,">",0)!=line.len-1 { return "" }
   def src=_html_attr(line,"src")
   if src=="" || str.find(src,")")>=0 || str.find(src," ")>=0 { return "" }
   mut alt=str.str_replace(str.str_replace(str.str_replace(_html_attr(line,"alt"),"[",""),"]",""),"|","")
   ;; Obsidian-style `alt|150` carries the tag's pixel width to the preview.
   def width=_html_attr(line,"width")
   if width.len>0 && width.len<6 && _all_digits(width) { alt=alt+"|"+width }
   "!["+alt+"]("+src+")"
}

fn block(str raw, bool code=false) list {
   "Classifies a source row without changing its document index."
   if code { return ["code",raw] }
   def line=str.strip(raw)
   if line.len==0 { return ["space",""] }
   if str.startswith(line,"<!--") { return ["hidden",""] }
   ;; A standalone HTML image (README logos: `<img src="logo.svg" alt="X"
   ;; width="150">`) previews as the image instead of its tag text.
   def img=_html_image(line)
   if img!="" { return ["text",img] }
   if str.startswith(line,"<") && str.endswith(line,">") && str.find_from(line,">",0)==line.len-1 {
      def tag=str.lower(str._substr(line,1,line.len-1))
      for name in ["div","section","article","center","p","details"] {
         if tag==name || tag=="/"+name || str.startswith(tag,name+" ") { return ["hidden",""] }
      }
   }
   if line=="---" || line=="***" || line=="___" { return ["rule",""] }
   if str.startswith(line,"#") {
      mut n=1
      while n<line.len && load8(line,n)==35 { n+=1 }
      if n<=6 && n<line.len && load8(line,n)==32 { return [n==1 ? "title" : "heading",str._substr(line,n+1,line.len)] }
   }
   if str.startswith(line,">") {
      def body=str.strip(str._substr(line,1,line.len))
      ;; GitHub alerts put their kind alone on the first quoted line.
      for name in ["Note","Tip","Important","Warning","Caution"] {
         if str.lower(body)=="[!"+str.lower(name)+"]" { return ["quote","**"+name+"**"] }
      }
      return ["quote",body]
   }
   if str.startswith(line,"- ") || str.startswith(line,"* ") || str.startswith(line,"+ ") {
      def item=str._substr(line,2,line.len)
      if str.startswith(item,"[ ] ") { return ["task",str._substr(item,4,item.len)] }
      if str.startswith(str.lower(item),"[x] ") { return ["done",str._substr(item,4,item.len)] }
      return ["bullet",item]
   }
   mut n=0
   while n<line.len && n<9 && str.ascii_is_digit(load8(line,n)) { n+=1 }
   if n>0 && n+1<line.len && (load8(line,n)==46 || load8(line,n)==41) && str.ascii_is_space(load8(line,n+1)) {
      return ["ordered",str.strip(str._substr(line,n+2,line.len)),str._substr(line,0,n+1)]
   }
   if str.startswith(line,"|") && str.find_from(line,"|",1)>0 {
      if str.strip(str.str_replace(str.str_replace(str.str_replace(line,"|",""),"-",""),":","")).len==0 { return ["table_rule",""] }
      return ["table",line]
   }
   ["text",line]
}

fn center_rows(list lines) list {
   "Track standalone centered HTML containers without interpreting comments or code fences."
   mut list rows=[],stack=[]
   mut bool centered=false,comment=false
   mut int fence=0
   for raw in lines {
      def str line=to_str(raw)
      if fence!=0 {
         rows=rows.append(false)
         def int marker=fence_marker(line)
         if fence_closes(line,fence,marker) { fence=0 }
         continue
      }
      def list visible=comment_row(line,comment)
      comment=bool(visible[1])
      def int offset=int(visible[0])
      if offset<0 { rows=rows.append(false) continue }
      def str body=str.strip(str._substr(line,offset,line.len))
      def int marker=fence_marker(body)
      if marker!=0 {
         fence=marker
         rows=rows.append(false)
         continue
      }
      rows=rows.append(centered)
      if !str.startswith(body,"<") || !str.endswith(body,">") || str.find_from(body,">",0)!=body.len-1 { continue }
      def str tag=str._substr(body,1,body.len-1)
      def bool closing=str.startswith(tag,"/")
      def int start=closing ? 1 : 0
      mut int end=start
      while end<tag.len && str.ascii_is_alnum(load8(tag,end)) { end+=1 }
      def str name=str.lower(str._substr(tag,start,end))
      if !["div","center","p","section","article","details"].contains(name) { continue }
      if closing {
         if stack.len>0 {
            def list top=stack[stack.len-1]
            if top[0]==name { centered=bool(top[1]) stack.pop() }
         }
      } elif !str.endswith(tag,"/") && stack.len<64 {
         stack=stack.append([name,centered])
         def str align=str.lower(_attr(tag,"align"))
         if name=="center" || align=="center" { centered=true }
         elif align=="left" || align=="right" { centered=false }
      }
   }
   rows
}

fn _badge_color(str raw) str {
   def str name=str.lower(raw)
   def dict colors={"brightgreen":"4c1","green":"97ca00","yellowgreen":"a4a61d","yellow":"dfb317",
      "orange":"fe7d37","red":"e05d44","blue":"007ec6","lightgrey":"9f9f9f","lightgray":"9f9f9f",
      "grey":"555555","gray":"555555","success":"4c1","important":"fe7d37","critical":"e05d44",
      "informational":"007ec6","inactive":"9f9f9f"}
   def str value=colors.get(name,name)
   if value.len!=3 && value.len!=6 { return "" }
   for i in range(value.len) {
      if !str.ascii_is_hex_digit(load8(value,i)) { return "" }
   }
   if value.len==3 {
      mut str expanded=""
      for i in range(3) {
         def str ch=str._substr(value,i,i+1)
         expanded+=ch+ch
      }
      return expanded
   }
   value
}

fn _badge_parts(str raw) list {
   ;; Shields static path: '-' separates fields, '--' is literal hyphen,
   ;; '_' is a space and '__' is a literal underscore. Decode percent
   ;; escapes only after splitting, so encoded delimiters remain literal.
   mut list parts=[]
   mut ptr out=str.Builder(raw.len+1)
   mut int i=0
   while i<raw.len {
      def int c=load8(raw,i)
      if (c==45 || c==95) && i+1<raw.len && load8(raw,i+1)==c {
         out=str.builder_append_byte(out,c)
         i+=2
         continue
      }
      if c==45 {
         parts=parts.append(encoding.percent_decode(str.builder_to_str(out)))
         str.builder_free(out)
         out=str.Builder(raw.len-i)
      } else {
         out=str.builder_append_byte(out,c==95 ? 32 : c)
      }
      i+=1
   }
   parts=parts.append(encoding.percent_decode(str.builder_to_str(out)))
   str.builder_free(out)
   parts
}

fn _badge_safe_text(str value) bool {
   if value.len>512 { return false }
   for i in range(value.len) {
      def int c=load8(value,i)
      if c<32 || c==127 { return false }
   }
   true
}

fn badge(str destination) dict {
   "Decode static Shields badges locally. No network, SVG, remote code or dynamic endpoint execution."
   def str prefix="https://img.shields.io/badge/"
   if destination.len>2048 || !str.startswith(destination,prefix) { return {} }
   mut str path=str._substr(destination,prefix.len,destination.len)
   ;; Unsupported custom query options and dynamic endpoints deliberately
   ;; retain their alt text instead of pretending to fetch a remote image.
   if str.find(path,"?")>=0 || str.find(path,"#")>=0 || str.find(path,"/")>=0 { return {} }
   if str.endswith(path,".svg") { path=str._substr(path,0,path.len-4) }
   def list parts=_badge_parts(path)
   if parts.len!=2 && parts.len!=3 { return {} }
   def str label=parts.len==3 ? to_str(parts[0]) : ""
   def str message=to_str(parts[parts.len-2])
   def str color=_badge_color(to_str(parts[parts.len-1]))
   if message=="" || color=="" || !_badge_safe_text(label) || !_badge_safe_text(message) { return {} }
   {"label":label,"message":message,"color":color,"label_color":"555555"}
}

fn _paren_close(str line,int start) int {
   mut depth=1
   mut i=start
   while i<line.len {
      def c=load8(line,i)
      if c==92 && i+1<line.len { i+=2 continue }
      if c==40 { depth+=1 }
      elif c==41 {
         depth-=1
         if depth==0 { return i }
      }
      i+=1
   }
   -1
}

fn image_destination(str raw) str {
   def target=str.strip(raw)
   if str.startswith(target,"<") {
      def end=str.find_from(target,">",1)
      return end>0 ? str._substr(target,1,end) : ""
   }
   ;; Optional quoted title is not part of the filename.
   mut i=0
   while i<target.len {
      if str.ascii_is_space(load8(target,i)) {
         def tail=str.strip(str._substr(target,i,target.len))
         if str.startswith(tail,"\"") || str.startswith(tail,"'") { return str._substr(target,0,i) }
      }
      i+=1
   }
   target
}

fn _run_end(str line,int start,int marker) int {
   mut i=start
   while i<line.len && load8(line,i)==marker { i+=1 }
   i
}

fn _delimiter_close(str line,int start,int marker,int width) int {
   mut i=start
   while i<line.len {
      def c=load8(line,i)
      if c==92 && marker!=96 { i+=2 continue }
      if c!=marker { i+=1 continue }
      def end=_run_end(line,i,marker)
      def count=end-i
      if marker==96 {
         if count==width { return i }
      } elif i>start && count>=width && !str.ascii_is_space(load8(line,i-1)) {
         if marker!=95 || end==line.len || !str.ascii_is_alnum(load8(line,end)) {
            return end-width
         }
      }
      i=end
   }
   -1
}

fn _spans(str line,int depth) list {
   mut result=[]
   mut i=0
   mut start=0
   while i<line.len {
      def c=load8(line,i)
      mut style=""
      mut value=""
      mut source=i
      mut next=i+1
      mut target=""
      if c==92 && next<line.len && str.ascii_is_punctuation(load8(line,next)) {
         source=next
         value=str._substr(line,next,next+1)
         style="text"
         next+=1
      } elif c==60 && i+4<=line.len && str._substr(line,i,i+4)=="<!--" {
         def end=str.find_from(line,"-->",i+4)
         next=end>=0 ? end+3 : line.len
         style="hidden"
      } elif c==60 {
         def end=str.find_from(line,">",next)
         if end>=0 {
            def uri=str._substr(line,next,end)
            if (str.startswith(uri,"https://") || str.startswith(uri,"http://") || str.startswith(uri,"mailto:")) &&
            str.find(uri," ")<0 && _url(uri)!="" {
               source=next
               value=uri
               target=uri
               style="link"
               next=end+1
            }
         }
      } elif c==91 || (c==33 && next<line.len && load8(line,next)==91) {
         def linked_image=c==91 && i+3<line.len && load8(line,i+1)==33 && load8(line,i+2)==91
         def is_image=c==33 || linked_image
         def a=linked_image ? i+3 : (c==33 ? i+2 : i+1)
         def b=str.find_from(line,"]",a)
         if a<line.len && load8(line,a)==91 && !linked_image {
            def end=str.find_from(line,"]]",a+1)
            if end>a+1 {
               def pipe=str.find_from(line,"|",a+1)
               def named=pipe>=0 && pipe<end
               target=str._substr(line,a+1,named ? pipe : end)
               source=named ? pipe+1 : a+1
               value=str._substr(line,source,end)
               style=is_image ? "image" : "link"
               next=end+2
            }
         } elif b>=0 && b+1<line.len && load8(line,b+1)==40 {
            def end=_paren_close(line,b+2)
            if end>=0 {
               source=a
               value=str._substr(line,a,b)
               target=image_destination(str._substr(line,b+2,end))
               if value.len==0 && !is_image { source=b+2 value=target }
               style=is_image ? "image" : "link"
               next=end+1
               if linked_image && next+1<line.len && load8(line,next)==93 && load8(line,next+1)==40 {
                  def outer=_paren_close(line,next+2)
                  if outer>=0 { next=outer+1 }
               }
            }
         } elif b>a && b+1<line.len && load8(line,a)==91 && load8(line,b+1)==93 {
            source=a+1
            value=str._substr(line,a+1,b)
            style="link"
            next=b+2
         }
      } elif c==42 || c==95 || c==96 || c==126 {
         def end=_run_end(line,i,c)
         def width=end-i
         next=end
         if end<line.len && ((c==96) || (width<=3 && (c!=126 || width==2) && !str.ascii_is_space(load8(line,end)))) &&
         (c!=95 || i==0 || !str.ascii_is_alnum(load8(line,i-1))) {
            def close=_delimiter_close(line,end,c,width)
            if close>end {
               style=c==96 ? "code" : (c==126 ? "strike" : (width>=2 ? "strong" : "em"))
               source=end
               value=str._substr(line,end,close)
               if c==96 && value.len>2 && str.startswith(value," ") && str.endswith(value," ") && str.strip(value)!="" {
                  source+=1
                  value=str._substr(value,1,value.len-1)
               }
               next=close+width
            }
         }
      }
      if style.len>0 {
         if i>start { result=result.append([str._substr(line,start,i),"text",start]) }
         if style!="hidden" {
            if depth<8 && (style=="strong" || style=="em" || style=="strike" || (style=="link" && value!=target)) {
               for child in _spans(value,depth+1) {
                  def child_style=to_str(child[1])
                  result=result.append([child[0],child_style=="text" ? style : child_style,
                        source+int(child[2]),target!="" ? target : child.get(3,"")])
               }
            } else { result=result.append([value,style,source,target]) }
         }
         start=next
      }
      i=next
   }
   if start<line.len { result=result.append([str._substr(line,start,line.len),"text",start]) }
   result
}

fn spans(str line) list {
   "Returns display text, style and byte offset into the original inline source."
   _spans(line,0)
}

fn table_cells(str line) list {
   "Returns trimmed cells with byte offsets, keeping escaped and code-span pipes."
   mut cells=[]
   mut i=str.find(line,"|")+1
   if i==0 { return cells }
   mut start=i
   while i<=line.len {
      if i==line.len || load8(line,i)==124 {
         def value=str.strip(str._substr(line,start,i))
         if i<line.len || value!="" {
            def at=value=="" ? start : str.find_from(line,value,start)
            cells=cells.append([value,at])
         }
         start=i+1
      } elif load8(line,i)==92 && i+1<line.len { i+=1 }
      elif load8(line,i)==96 {
         def end=_run_end(line,i,96)
         def close=_delimiter_close(line,end,96,end-i)
         if close>=end { i=close+end-i-1 } else { i=end-1 }
      }
      i+=1
   }
   cells
}

fn _clip_span(str value,int col,int a,int b) str {
   def n=str.utf8_len(value)
   if col>=b || col+n<=a { return "" }
   str.utf8_slice(value,max(0,a-col),min(n,b-col))
}

fn _visible_spans(str line,str body,int base,int a,int b) str {
   mut out=[]
   for part in spans(body) {
      def col=str.utf8_len(str._substr(line,0,base+int(part[2])))
      out=out.append(_clip_span(to_str(part[0]),col,a,b))
   }
   str.join(out,"")
}

fn visible_text(list lines,list selection,list langs,list prefixes,int editing=-1) str {
   "Project a source selection onto visible text, including rows outside the viewport."
   mut out=[]
   for li in range(int(selection[0]),min(lines.len,int(selection[2])+1)) {
      def line=to_str(lines[li])
      def a=li==int(selection[0]) ? int(selection[1]) : 0
      def b=li==int(selection[2]) ? int(selection[3]) : str.utf8_len(line)
      if li==editing || langs.get(li,"")!="" {
         out=out.append(_clip_span(line,0,a,b))
         continue
      }
      def prefix=int(prefixes.get(li,0))
      if prefix<0 { continue }
      def raw=str._substr(line,prefix,line.len)
      if fence_marker(raw)!=0 { continue }
      def row=block(raw)
      def kind=to_str(row[0])
      if kind=="rule" || kind=="table_rule" || kind=="hidden" { continue }
      if kind=="table" {
         mut cells=[]
         for cell in table_cells(raw) {
            def value=to_str(cell[0])
            def start=prefix+int(cell[1])
            def col=str.utf8_len(str._substr(line,0,start))
            if col<b && col+str.utf8_len(value)>a {
               cells=cells.append(_visible_spans(line,value,start,a,b))
            }
         }
         out=out.append(str.join(cells,"\t"))
      } else {
         def body=to_str(row[1])
         def start=body=="" ? prefix : str.find_from(line,body,prefix)
         out=out.append(_visible_spans(line,body,max(0,start),a,b))
      }
   }
   str.join(out,"\n")
}

fn _word_char(int c) bool { c>=128 || c==95 || str.ascii_is_alnum(c) }

fn word_range(str line,int col) list {
   "Expand a Unicode cursor position without including inline delimiters."
   mut i=str.utf8_slice(line,0,col).len
   if i>0 && (i>=line.len || !_word_char(load8(line,i))) { i-=1 }
   if i>=line.len || !_word_char(load8(line,i)) { return [col,col] }
   mut j=i+1
   while i>0 && _word_char(load8(line,i-1)) { i-=1 }
   while j<line.len && _word_char(load8(line,j)) { j+=1 }
   [str.utf8_len(str._substr(line,0,i)),str.utf8_len(str._substr(line,0,j))]
}

#main {
   def rich=from_html("<h2>Notes</h2><p>Read <b>this</b> &amp; <a href='https://example.org'>more</a>.</p>")
   assert(rich=="## Notes\n\nRead **this** & [more](https://example.org).",rich)
   assert(from_html("<ol><li>one</li><li>two</li></ol>")=="1. one\n2. two","ordered list")
   assert(from_html("<script>bad</script><a href='javascript:void(0)'>ok</a>")=="ok","unsafe link")
   assert(from_html("<pre><code>a &lt; b\n  c</code></pre>")=="```\na < b\n  c\n```","preformatted code")
   assert(from_html("<!--StartFragment--><p>&#x41; &#38; &#233;</p><!--EndFragment-->")=="A & é","numeric entities")
   assert(block("- [x] done")[0]=="done" && block("# heading",true)[0]=="code","blocks")
   def runs=spans("a **bold** [web](url) `x`")
   assert(runs.len==6 && runs[1][0]=="bold" && runs[3][1]=="link" && runs[5][1]=="code","inline styles")
   assert(from_html("<pre><code class='language-ny'>fn demo()</code></pre>")=="```ny\nfn demo()\n```","paste language")
   assert(runs[1][2]==4 && runs[3][2]==12 && runs[5][2]==23,"source offsets")
   def nested=spans("**a *b*** and `` a ` b ``")
   assert(nested[0][0]=="a " && nested[0][1]=="strong" && int(nested[0][2])==2,"outer formatting offset")
   assert(nested[1][0]=="b" && nested[1][1]=="em" && int(nested[1][2])==5,"nested formatting offset")
   assert(nested[3][0]=="a ` b" && nested[3][1]=="code" && int(nested[3][2])==17,"code run and offset")
   def alias=spans("[[folder/Note|Alias]]")[0]
   assert(alias[0]=="Alias" && alias[3]=="folder/Note" && int(alias[2])==14,"wiki alias")
   assert(block("<img src=\"etc/assets/images/logo.svg\" alt=\"Nytrix\" width=\"150\">")[1]=="![Nytrix|150](etc/assets/images/logo.svg)","html img previews as image")
   assert(block("<img src='a.png'/>")[1]=="![](a.png)","bare html img")
   assert(block("<imgx src='a.png'>")[0]!="text" || block("<imgx src='a.png'>")[1]!="![](a.png)","not an img tag")
   def image_span=spans("![[local.png]]")[0]
   assert(image_span[1]=="image" && image_span[3]=="local.png","wiki embed")
   assert(from_html("<pre><code>```</code></pre>")=="````\n```\n````","safe HTML paste fence")
   print("EDITOR-MARKDOWN-OK")
}
