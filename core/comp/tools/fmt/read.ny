;; Read-only formatter operations on byte strings.
module core.comp.tools.fmt.read(count_lines, texinfo, clone_groups)
use core
use core.str (str_replace, _substr)

fn count_lines(str source) int {
   "Counts lines whose first significant token is code, following ny-fmt's mixed C/Ny rules."
   mut block = false
   mut lines = 0
   mut i = 0
   while i < source.len {
      def c = load8(source,i)
      i += 1
      if block {
         if c == 42 && i < source.len && load8(source,i) == 47 {
            block = false
            i += 1
         }
         continue
      }
      if c == 10 || c == 13 || c == 9 || c == 32 { continue }
      if c == 47 && i < source.len && load8(source,i) == 42 {
         block = true
         i += 1
         continue
      }
      if c != 59 && !(c == 47 && i < source.len && load8(source,i) == 47) {
         lines += 1
      }
      while i < source.len && load8(source,i) != 10 { i += 1 }
   }
   lines
}

fn texinfo(str source, str name, str format, str section) str {
   "Converts the basic Texinfo subset accepted by ny fmt --conv."
   mut s = source
   for directive in ["@contents","@appendix","@printindex","@node","@menu","@dircategory","@direntry","@titlepage","\\input texinfo","@setfilename","@settitle"] {
      s = str_replace(s,directive,"")
   }
   def md = format == "md"
   def header = md ? "# " + name + "\n\n" : ".TH " + name + " " + section + " \"\" \"\" \"Nytrix\"\n"
   s = str_replace(s,"@chapter ",md ? "# " : ".SH ")
   s = str_replace(s,"@section ",md ? "## " : ".SH ")
   s = str_replace(s,"@subsection ",md ? "### " : ".SS ")
   s = str_replace(s,"@code{",md ? "`" : "\\fB")
   s = str_replace(s,"}",md ? "`" : "\\fP")
   _substr(header,0,md ? 255 : 511) + s
}

;; The rolling scanner supplies one bounded bucket in reverse source order.
;; Sort by unsigned fingerprint (fixed-width hex), then by source position.
;; Return the group leader with each index. A candidate still has to pass
;; token equality or the one-to-one identifier check before extension.
fn clone_groups(list keys) list {
   if keys.len<2 || keys.len>64 { return [] }
   mut order=[]
   for i in range(keys.len) {
      if keys[i].len!=16 { return [] }
      order=order.append(i)
      mut j=i
      while j>0 {
         def prev=order[j-1]
         mut k=0
         while k<16 && load8(keys[prev],k)==load8(keys[i],k) { k+=1 }
         if k<16 && load8(keys[prev],k)<load8(keys[i],k) { break }
         order[j]=prev
         j-=1
      }
      order[j]=i
   }
   mut leader=order[0]
   for i in range(order.len) {
      def id=order[i]
      if keys[id]!=keys[leader] { leader=id }
      order[i]=leader*64+id
   }
   order
}
