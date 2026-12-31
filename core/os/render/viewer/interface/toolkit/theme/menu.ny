;; Application menus use the same named variant catalog as the theme picker.
;; This adapter only returns a selection. The application owns persistence
;; and synchronization of any additional state (for example Engine's canvas).
module core.os.render.viewer.interface.toolkit.theme.menu(choose)
use core
use core.os.render.viewer.interface.toolkit.theme as appearance
use core.os.render.viewer.interface.toolkit.gui as gui

fn _variant(dict variant,int current) str {
   def id=to_str(variant.get("id",variant.get("name","")))
   def label=to_str(variant.get("label",variant.get("name",id)))
   def index=appearance.index(id)
   if index<0 { return "" }
   ;; Existing gallery palette rows are keyed by their visible names.
   if gui.menu_item("palette."+label,label,"",current==index) { return id }
   ""
}

fn _family(dict family,int current) str {
   def variants=family.get("variants",[])
   if variants.len==0 { return _variant(family,current) }
   mut str label=to_str(family.get("label",family.get("name","")))
   for variant in variants {
      if current>=0 && current==appearance.index(to_str(variant.get("id",""))) {
         label+=" / "+to_str(variant.get("label",""))
      }
   }
   if !gui.begin_menu("palette_group."+to_str(family.get("id","")),label) { return "" }
   mut str chosen=_variant(family,current)
   for variant in variants {
      def selected=_variant(variant,current)
      if selected!="" { chosen=selected }
   }
   gui.end_menu()
   chosen
}

fn _range(list parents,int current,int first,int end,int capacity) str {
   mut str chosen=""
   def count=end-first
   if count<=capacity {
      for i in range(first,end) {
         def selected=_family(parents.get(i,{}),current)
         if selected!="" { chosen=selected }
      }
      return chosen
   }
   ;; Partition both the rows and the number of range headings. On very
   ;; short windows another level keeps the complete catalog reachable.
   def span=int((count+capacity-1)/capacity)
   mut int at=first
   while at<end {
      def int next=min(at+span,end)
      def label=to_str(parents.get(at,{}).get("label",""))+" ... "+to_str(parents.get(next-1,{}).get("label",""))
      if gui.begin_menu("palette_range."+to_str(at)+"."+to_str(next),label) {
         def selected=_range(parents,current,at,next,capacity)
         gui.end_menu()
         if selected!="" { chosen=selected }
      }
      at=next
   }
   chosen
}

fn choose() str {
   "Submit family/variant menu rows inside an open menu; return the selected canonical ID."
   def active=gui.theme()
   def current=gui._theme_custom ? -1 : appearance.index(active)
   def parents=appearance.catalog()
   ;; A catalog with dozens of palettes must also fit a short window.
   ;; Keep the normal menu flat apart from actual variants; only split the
   ;; parent catalog into bounded ranges when the framebuffer needs it.
   def capacity=max(4,gui.menu_capacity(gui._fb_h-64.0*gui.scale())-3)
   _range(parents,current,0,parents.len,capacity)
}
