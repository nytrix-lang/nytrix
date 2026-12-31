;; The searchable showcase navigator. Example bodies are provided by the
;; catalog; the shell owns navigation, per-example state, and responsive panes.
module core.os.render.viewer.apps.gallery.shell(create,select,filtered,visible_example,hide,draw,retire_example,take_retired)
use core
use core.str as str
use core.math (max,min,clamp)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.window as window

def shell_options={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":false}
def detail_options={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":true}
mut _wrapped_cache = dict(8)

fn _entry(list entries,str id) dict {
   for row in entries { if to_str(row.get("id",""))==id { return row } }
   return dict(0)
}

fn create(list entries,str initial="") dict {
   def first=to_str(entries.get(0,{}).get("id",""))
   def str requested=initial=="advanced" ? "everything" : initial
   {"selected":_entry(entries,requested).len>0 ? requested : first,
      "query":"","page":1,"examples":{},"revisions":{},"retired":[],"copied_snippet":"","reveal":true,"visible_example":""}
}

fn visible_example(dict st) str {
   "The example actually submitted in the previous draw (empty when navigation alone is visible)."
   to_str(st.get("visible_example",""))
}

fn select(dict st,list entries,str id) bool {
   ;; Preserve old direct-launch IDs without a second landing page.
   def str target=id=="advanced" ? "everything" : id
   if !_entry(entries,target).len { return false }
   if st.get("selected")!=target {
      st["selected"]=target
      st["reveal"]=true
      _=gui.reset_window_scroll("showcase_detail")
      gui.close_all_popups()
   }
   st["page"]=1
   true
}

fn filtered(list entries,str query) list {
   "Case-insensitive search across example titles, groups, API snippets and descriptions."
   def needle=to_str(str.lower(str.strip(query)))
   if needle.len==0 { return entries }
   mut out=[]
   for row in entries {
      def haystack=str.lower(to_str(row.get("id",""))+" "+to_str(row.get("title",""))+" "+
         to_str(row.get("category",""))+" "+to_str(row.get("section",""))+" "+
         to_str(row.get("description",""))+" "+to_str(row.get("keywords",""))+" "+to_str(row.get("snippet","")))
      if str.str_contains(haystack,needle) { out=out.append(row) }
   }
   out
}

fn _groups(list rows,str field) list {
   mut names=[]
   for row in rows {
      def name=to_str(row.get(field,""))
      if !names.contains(name) { names=names.append(name) }
   }
   names
}

fn _group_rows(list rows,str field,str value) list {
   mut out=[]
   for row in rows { if to_str(row.get(field,""))==value { out=out.append(row) } }
   out
}

fn _build_nav_groups(list rows) list {
   mut list cats=[]
   for raw in _groups(rows,"category") {
      def str cat=to_str(raw)
      cats=cats.append([cat,_group_rows(rows,"category",cat)])
   }
   cats
}

fn _build_nav_view(list groups) list {
   ;; Resolve ids, titles and icon sprites once per query instead of per frame.
   mut list out=[]
   for raw in groups {
      def list group=raw
      def list children=group[1]
      mut list view=[]
      for entry in children {
         def str id=to_str(entry.get("id",""))
         def str title=to_str(entry.get("title",id))
         view=view.append([id,title,_row_id(id),_sprite(to_str(entry.get("icon","")))])
      }
      out=out.append([to_str(group[0]),view])
   }
   out
}

mut dict _row_id_cache = dict(128)
mut dict _cat_id_cache = dict(32)

fn _row_id(str id) str {
   def any hit = _row_id_cache.get(id, 0)
   if is_str(hit) { return hit }
   def v = "example." + id
   if _row_id_cache.len < 1024 { _row_id_cache[id] = v }
   v
}

fn _cat_id(str cat) str {
   def any hit = _cat_id_cache.get(cat, 0)
   if is_str(hit) { return hit }
   def v = "category." + cat
   if _cat_id_cache.len < 256 { _cat_id_cache[cat] = v }
   v
}

mut float _sprite_scale = -1.0
mut dict _sprite_cache = dict(64)

fn _sprite(str name) any {
   if name.len==0 { return -1 }
   def z = gui.scale()
   if z != _sprite_scale {
      _sprite_scale = z
      _sprite_cache = dict(64)
   }
   def any hit = _sprite_cache.get(name, 0)
   if hit != 0 { return hit }
   def spr = icons.icon_sprite(name, icons.sprite_pixels(18.0, z))
   _sprite_cache[name] = spr
   spr
}

fn _button(str id,str name,str icon,f64 h=0.0) bool {
   def sprite=_sprite(icon)
   if gui._tex_ref_id(sprite)<0 { return gui.button(id,name,0.0,h) }
   gui.icon_button(id,sprite,name,0.0,h,false,nil,name)
}

fn _rows(dict st,list entries,list rows) {
   ;; rows are pre-resolved [id, title, widget_id, sprite] display records.
   def item_h=gui._item_h()
   def gap=gui.layout_gap()
   def clip=gui._current_clip()
   def clip_top=float(clip.get(1,0.0)), clip_bottom=clip_top+float(clip.get(3,0.0))
   def bool need_span=bool(st.get("reveal",false))
   mut selected_id=st.get("selected")
   mut i=0
   def n=rows.len
   while i<n {
      def list row=rows.get(i)
      def str id=to_str(row[0])
      def y=gui.layout_cursor_y()
      def row_y=gui._snap(y)
      def row_h=gui._snap(item_h)
      if row_y>=clip_bottom && !need_span {
         ;; Everything below the viewport can be skipped in a tight advance;
         ;; only the cursor height drives the scroll range.
         while i<n {
            def cy=gui.layout_cursor_y()
            gui.spacer_px(gui._snap(cy)+row_h+gap-cy)
            i+=1
         }
         break
      }
      if row_y+row_h<=clip_top || row_y>=clip_bottom {
         if need_span && selected_id==id {
            def top=row_y-gui._scroll_area_start_y
            st["selected_span"]=[top,top+row_h]
         }
         ;; Match the snapped row rectangle and trailing gap of _layout_rect.
         gui.spacer_px(row_y+row_h+gap-y)
         i+=1
         continue
      }
      def title=to_str(row[1])
      if gui.selectable(row[2],title,selected_id==id,0.0,item_h,"",row[3]) {
         _=select(st,entries,id)
         selected_id=st.get("selected")
      }
      if need_span && selected_id==id {
         def r=gui.last_item_rect()
         def top=float(r[1])-gui._scroll_area_start_y
         st["selected_span"]=[top,top+float(r[3])]
      }
      gui.tooltip(title)
      i+=1
   }
}

@noinline
@effects(all)
fn _tree(dict st,list entries,list groups,bool searching) {
   def f64 z=gui.scale()
   def selected=_entry(entries,to_str(st.get("selected","")))
   def str sel_cat=to_str(selected.get("category",""))
   def bool reveal=bool(st.get("reveal",false))
   for raw_group in groups {
      def str cat=to_str(raw_group[0])
      def list children=raw_group[1]
      if cat=="Start here" {
         _rows(st,entries,children)
         gui.spacer_px(4.0*z)
      } else {
         ;; One shallow tree; every category begins expanded. Search never
         ;; hides matches behind a disclosure or changes its saved state.
         mut bool opened=true
         if searching { gui.text_colored(cat,"text_dim") }
         else { opened=gui.collapsing_header(_cat_id(cat),cat,true,nil,cat==sel_cat && reveal) }
         if opened {
            gui.indent(6.0*z)
            _rows(st,entries,children)
            gui.unindent()
         }
         gui.spacer_px(3.0*z)
      }
   }
   if !searching { st["reveal"]=false }
}

fn _nav(dict st,list entries,list rect) {
   gui.show_window("showcase_nav",true)
   if gui.begin_window("showcase_nav","Examples",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),shell_options) {
      def z=gui.scale()
      gui.spacer_px(4.0*z)
      def bool internal=st.get("collection","widgets")=="tools"
      _heading(internal ? "Internal tools" : "Widgets")
      def old=to_str(st.get("query",""))
      st["query"]=gui.input_text("search","",old,internal ? "Search tools..." : "Search widgets...")
      if to_str(st.get("query","")).len>0 {
         if _button("clear_search","Clear search","close",gui._small_item_h()) { st["query"]="" }
      }
      if old!=st.get("query") {
         _=gui.set_scroll_area_content_hint("catalog_scroll",0.0)
         _=gui.scroll_area_ensure_visible("catalog_scroll",0.0,0.0,1.0)
         st["reveal"]=true
      }
      def query=to_str(st.get("query",""))
      if !st.contains("nav_query_cache") || st.get("nav_query_cache",nil)!=query || st.get("nav_collection_cache","")!=st.get("collection","widgets") || float(st.get("nav_scale_cache",-1.0))!=z {
         def built_rows=filtered(entries,query)
         st["nav_rows_cache"]=built_rows
         st["nav_query_cache"]=query
         st["nav_collection_cache"]=st.get("collection","widgets")
         st["nav_groups_cache"]=_build_nav_groups(built_rows)
         st["nav_view_groups_cache"]=_build_nav_view(st["nav_groups_cache"])
         st["nav_searching_cache"]=str.strip(query).len>0
         st["nav_scale_cache"]=z
         st["nav_count_text"]=to_str(built_rows.len)+" of "+to_str(entries.len)+" examples"
      }
      def rows=st.get("nav_rows_cache",[])
      gui.text_colored(to_str(st.get("nav_count_text","")),"text_dim")
      def reveal=bool(st.get("reveal",false))
      st["selected_span"]=[]
      mut f64 visible=0.0
      if gui.begin_scroll_area("catalog_scroll",gui.remaining_w(),max(1.0,gui.remaining_h())) {
         visible=gui.scroll_area_visible_h()
         if rows.len>0 { _tree(st,entries,st.get("nav_view_groups_cache",[]),bool(st.get("nav_searching_cache",false))) }
         else { gui.text_colored("No matching examples","text_dim") }
      }
      gui.end_scroll_area()
      def span=st.get("selected_span",[])
      if reveal && span.len==2 && visible>0.0 && str.strip(to_str(st.get("query","")))=="" {
         _=gui.scroll_area_ensure_visible("catalog_scroll",span[0],span[1],visible)
      }
   }
   gui.end_window()
}

fn _heading(str title,f64 h=0.0) {
   def z=gui.scale()
   def r=gui._layout_rect(gui.remaining_w(),max(h,max(22.0*z,gui._font_h_for(gui._font_title_id())+4.0*z)))
   if gui._rect_intersects(r,gui._current_clip()) {
      gui._draw_text_ui_title_clipped(title,float(r[0]),gui._text_center_y_for(gui._font_title_id(),float(r[1]),float(r[3])),gui.theme_color_u32("text"),float(r[2]),r)
   }
   gui.tooltip(title)
}

fn _wrapped(str content,str tone="text_dim",bool code=false) {
   ;; Wrap at word boundaries for prose. Preserve code indentation and
   ;; original source for Copy; only long individual tokens are split.
   def width=max(1.0,gui.remaining_w()-8.0*gui.scale())
   def fid=gui._font_body()
   def cache_key=content+"\n"+to_str(width)+"|"+to_str(fid)+"|"+to_str(gui.text_line_height())+"|"+(code ? "1" : "0")
   def any hit=_wrapped_cache.get(cache_key,nil)
   mut lines=is_list(hit) ? hit : []
   if !is_list(hit) {
      def adv=max(gui.text_line_height()*0.60,gui._text_fit_width(fid,"MMMMMMMMMM")/10.0)
      def cells=max(1,int(width/max(1.0,adv)))
      for raw in str.split(content,"\n") {
         def line=to_str(raw)
         def n=str.utf8_len(line)
         if n==0 { lines=lines.append(0) }
         mut first=0
         while first<n {
            mut end=min(n,first+cells)
            while end>first+1 && gui._text_fit_width(fid,str.utf8_slice(line,first,end))>width { end-=1 }
            if end<n && !code {
               mut split=end
               while split>first && str.utf8_slice(line,split-1,split)!=" " { split-=1 }
               if split>first { end=split }
            }
            lines=lines.append(code ? str.utf8_slice(line,first,end) : str.strip(str.utf8_slice(line,first,end)))
            first=end
            if !code {
               while first<n && str.utf8_slice(line,first,first+1)==" " { first+=1 }
            }
         }
      }
      if _wrapped_cache.len>64 { _wrapped_cache=dict(8) }
      _wrapped_cache[cache_key]=lines
   }
   for item in lines {
      if is_str(item) { gui.text_colored(item,tone) }
      else { gui.spacer_px(gui.text_line_height()) }
   }
}

fn _revision(dict st,str id) int { int(st.get("revisions",{}).get(id,0)) }

fn retire_example(dict st,str id) {
   def dict models=st.get("examples",{})
   def any prior=models.get(id,nil)
   if is_dict(prior) && prior.len>0 {
      def list retired=st.get("retired",[])
      st["retired"]=retired.append([id,prior])
   }
   models[id]={}
}

fn take_retired(dict st) list {
   def list retired=st.get("retired",[])
   st["retired"]=[]
   retired
}

fn _reset_example(dict st,str id) {
   retire_example(st,id)
   st.get("revisions")[id]=_revision(st,id)+1
   gui.close_all_popups()
   _=gui.reset_window_scroll("showcase_detail")
}

@effects(all)
fn _detail(dict st,list entries,fnptr draw_example,fnptr after_example,any win,list rect) {
   gui.show_window("showcase_detail",true)
   def id=to_str(st.get("selected",""))
   def entry=_entry(entries,id)
   if gui.begin_window("showcase_detail","Live example",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),detail_options) {
      def z=gui.scale()
      if entry.len>0 {
         if st.get("detail_cache_id","")!=id {
            def category=to_str(entry.get("category","")),section=to_str(entry.get("section",""))
            st["detail_cache_id"]=id
            st["detail_crumb"]=category+(section.len>0 && section!=category ? " / "+section : "")
            st["detail_usage"]="usage."+id
         }
         gui.spacer_px(4.0*z)
         def bool overview=id=="everything"
         if !overview { gui.text_colored(st.get("detail_crumb",""),"text_dim") }
         def snippet=overview ? "" : to_str(entry.get("snippet",""))
         if overview {
            gui.layout_row([0.0,82.0*z],6.0*z)
            _heading("Overview",24.0*z)
            if _button("reset_example","Reset","refresh",24.0*z) { _reset_example(st,id) }
            gui.finish_layout_row()
         } else {
            def wide=gui.remaining_w()>=510.0*z
            if wide { gui.layout_row([0.0,118.0*z,82.0*z],6.0*z) }
            _heading(to_str(entry.get("title",id)),24.0*z)
            if !wide && gui.remaining_w()>=204.0*z { gui.layout_row([118.0*z,82.0*z],4.0*z) }
            gui.begin_disabled(snippet.len==0)
            if _button("copy_usage","Copy usage","copy",24.0*z) {
               st["copied_snippet"]=snippet
               def native=window.get_win(win)
               if is_dict(native) && int(native.get("handle",0))!=0 {
                  window.set_clipboard(native,snippet)
                  gui.toast("Usage copy requested")
               } else { gui.toast("Raw usage ready; clipboard needs a native window") }
            }
            gui.end_disabled()
            if _button("reset_example","Reset","refresh",24.0*z) { _reset_example(st,id) }
            gui.finish_layout_row()
         }
         def description=to_str(entry.get("description",""))
         if description.len>0 { _wrapped(description) }
         gui.spacer_px(6.0*z)
         gui.separator()
         gui.spacer_px(3.0*z)
         def models=st.get("examples")
         if !models.contains(id) { models[id]={} }
         ;; A new generation also resets toolkit-local state (open headers,
         ;; focused editors, tab selection) without clearing another example.
         def rev = _revision(st,id)
         mut scope = to_str(st.get("detail_scope",""))
         if int(st.get("detail_scope_rev",-1)) != rev || st.get("detail_scope_id","") != id || scope.len == 0 {
            scope = "demo."+id+"."+to_str(rev)
            st["detail_scope"] = scope
            st["detail_scope_rev"] = rev
            st["detail_scope_id"] = id
         }
         gui.push_id(scope)
         draw_example(id,models[id],win)
         gui.pop_id()
         st["visible_example"]=id
         gui.spacer_px(6.0*z)
         if snippet.len>0 && gui.collapsing_header(st.get("detail_usage",""),"Usage (Nytrix)",false) {
            gui.indent(6.0*z)
            _wrapped(snippet,"text",true)
            gui.unindent()
         }
      } else { gui.text("Choose an example from the catalog.") }
   }
   gui.end_window()
   if entry.len>0 {
      def models_after=st.get("examples")
      def entry_models=models_after.get(id,nil)
      after_example(id,is_dict(entry_models) ? entry_models : {},win)
   }
}

fn hide(dict st) {
   st["visible_example"]=""
   for id in ["showcase_nav","showcase_detail","showcase_pages"] { gui.show_window(id,false) }
}

@effects(all)
fn draw(dict st,list entries,fnptr draw_example,fnptr after_example,any win,f64 sw,f64 sh,f64 top) {
   st["visible_example"]=""
   def z=gui.scale()
   def wide=sw>=650.0*z
   if wide {
      gui.show_window("showcase_pages",false)
      def rail=clamp(sw*0.29,220.0*z,300.0*z)
      def gap=max(1.0,2.0*z)
      _nav(st,entries,[0.0,top,rail,max(1.0,sh-top)])
      _detail(st,entries,draw_example,after_example,win,[rail+gap,top,max(1.0,sw-rail-gap),max(1.0,sh-top)])
   } else {
      gui.show_window("showcase_pages",true)
      def h=32.0*z
      if gui.begin_window("showcase_pages","",0.0,top,sw,h,shell_options) {
         st["page"]=gui.tab_strip("pages",["Examples","Demo"],int(st.get("page",1)),0.0,24.0*z,
            {"icons":["layout_list","sliders"],"compact":gui.remaining_w()<180.0*z})
      }
      gui.end_window()
      def body=[0.0,top+h,sw,max(1.0,sh-top-h)]
      if int(st.get("page",1))==0 {
         gui.show_window("showcase_detail",false)
         _nav(st,entries,body)
      } else {
         gui.show_window("showcase_nav",false)
         _detail(st,entries,draw_example,after_example,win,body)
      }
   }
}
