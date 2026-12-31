;; Pure line helpers for the fuzz test-case reducer.
;; Compiler launches, process limits and case files stay native.
module core.comp.fuzz.reduce(split_lines, join_lines, temp_prefix, deletions, trial)
use core
use core.str (_substr)

fn split_lines(str text) list {
   "Split text on newlines without adding an empty trailing line."
   mut list lines = []
   mut int i = 0
   while i < text.len {
      mut int end = i
      while end < text.len && load8(text,end) != 10 { end += 1 }
      lines = lines.append(_substr(text,i,end))
      if end < text.len { i = end + 1 } else { i = end }
   }
   lines
}

fn join_lines(list lines, int skip_from, int skip_len, int replace_at,
   str replacement) str {
   "Join lines with trailing newlines, skipping a range and replacing one line."
   mut list parts = []
   mut int i = 0
   while i < lines.len {
      mut bool skip = false
      if skip_from >= 0 && i >= skip_from && i < skip_from + skip_len {
         skip = true
      }
      if !skip {
         mut str line = to_str(lines[i])
         if replace_at >= 0 && i == replace_at { line = replacement }
         parts = parts.append(line)
      }
      i += 1
   }
   if parts.len == 0 { return "" }
   str.join(parts,"\n") + "\n"
}

fn temp_prefix(str line) str {
   "Return the initialiser prefix of a generated temporary line, or empty."
   if line.len < 12 { return "" }
   def str head = "  uint64_t e"
   mut int i = 0
   while i < 12 {
      if load8(line,i) != load8(head,i) { return "" }
      i += 1
   }
   mut int eq = -1
   mut int j = 0
   while j + 2 < line.len {
      if load8(line,j) == 32 && load8(line,j + 1) == 61 &&
      load8(line,j + 2) == 32 {
         eq = j
         break
      }
      j += 1
   }
   if eq < 0 { return "" }
   if load8(line,line.len - 1) != 59 { return "" }
   _substr(line,0,eq + 3)
}

fn deletions(int count,int chunk) list {
   "Try disjoint chunks from the end so accepted deletions preserve earlier indices."
   if count<1 || count>100000 || chunk<1 || chunk>count { return [] }
   mut list offsets=[]
   mut i=count-chunk
   while i>=0 {
      offsets=offsets.append(i)
      i-=chunk
   }
   offsets
}

fn trial(ptr buf,int size) int {
   "Compare raw output or find a rejection diagnostic. Preserve embedded zeroes in output."
   if size<6 { return 2 }
   def kind=load8(buf,0)
   def status=load8(buf,1)
   def n=load8(buf,2)+256*load8(buf,3)+65536*load8(buf,4)+16777216*load8(buf,5)
   if kind>1 || n>size-6 { return 2 }
   if status==124 || status==127 { return 0 }
   def m=size-6-n
   if kind==0 {
      if status!=0 || n!=m { return 1 }
      mut i=0
      while i<n {
         if load8(buf,6+i)!=load8(buf,6+n+i) { return 1 }
         i+=1
      }
      return 0
   }
   if status==0 { return 0 }
   if n>0 && m>16777216/n { return 2 }
   mut start=0
   while start+n<=m {
      mut j=0
      while j<n && load8(buf,6+j)==load8(buf,6+n+start+j) { j+=1 }
      if j==n { return 1 }
      start+=1
   }
   0
}
