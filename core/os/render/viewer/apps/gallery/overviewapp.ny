;; Small, live Application design previews for the gallery Overview.
module core.os.render.viewer.apps.gallery.overviewapp(draw)
use core
use core.math (min)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.flex as flex
use core.os.render.viewer.base.host.elm as elm
use core.os.render.viewer.interface.toolkit.icons as icons

fn _ink(str token) list {
   def list c=gui.theme_color(token)
   [int(float(c[0])*255.0+0.5),int(float(c[1])*255.0+0.5),
      int(float(c[2])*255.0+0.5),int(float(c[3])*255.0+0.5)]
}

fn _scale_tree(dict tree,f64 z) {
   for key in ["pad","gap","w","h","radius","font_size"] {
      def value=tree.get(key,nil)
      if is_int(value) || is_float(value) { tree[key]=float(value)*z }
   }
   def list children=tree.get("children",[])
   for child in children { _scale_tree(child,z) }
}

;; Cache solved command lists across identical frames; width, scale and
;; theme changes are included so the native preview follows the host card.
fn _cache_key(str value,f64 width,f64 height,f64 z) str {
   value+"|"+to_str(width)+"|"+to_str(height)+"|"+to_str(z)+"|"+to_str(gui.theme_revision())
}

fn _cache_commands(dict st,str key,dict tree,f64 width,f64 height,f64 z) {
   _scale_tree(tree,z)
   def result=flex.solve(tree,width,height,{"styled":gui.measure_flex_text})
   st["preview_commands"]=flex.render_commands(result)
   st["preview_key"]=key
}

fn _draw_commands(dict st,f64 height) list {
   gui.spacer_px(height)
   def list rect=gui.last_item_rect()
   gui.draw_flex_commands(st.get("preview_commands",[]),float(rect[0]),float(rect[1]))
}

fn _layout_tree(bool stacked) dict {
   def str tag=stacked ? "column" : "row"
   def str first_w=stacked ? "grow" : "35%"
   def str first_h=stacked ? "35%" : "grow"
   def str label=stacked ? "Make row" : "Stack row"
   def str source="<column id='root' w='grow' h='grow' gap='5'>"+
   "<"+tag+" id='tiles' w='grow' h='grow' gap='4' align='stretch'>"+
   "<box id='first' w='"+first_w+"' h='"+first_h+"' class='rounded-md bg-surface-muted'/>"+
   "<box id='second' w='grow' h='grow' class='rounded-md bg-accent'/>"+
   "</"+tag+"><button id='reflow' action='reflow' w='grow' h='28'>"+label+"</button></column>"
   def dict tree=flex.from_xml(source)
   def list tiles=tree["children"][0]["children"]
   tiles[0]["background"]=_ink("surface_active")
   tiles[1]["background"]=_ink("accent")
   tree
}

fn _draw_layout(dict st) {
   def f64 z=gui.scale(),width=min(gui.remaining_w(),340.0*z),height=78.0*z
   def bool stacked=st.get("stacked",false)
   def str key=_cache_key(stacked ? "layout_col" : "layout_row",width,height,z)
   if st.get("preview_key","")!=key {
      _cache_commands(st,key,_layout_tree(stacked),width,height,z)
   }
   def list actions=_draw_commands(st,height)
   for action in actions {
      if action.get("action","")=="reflow" { st["stacked"]=!stacked }
   }
}

;; The preview's buttons send actual Elm messages; the next view is computed
;; from the returned model, with the host application's revision updated.
fn _counter_update(any raw,any msg) any {
   def int count=int(raw.get("count",0))
   def str action=to_str(msg.get("action",""))
   if action=="add" { return {"count":count+1} }
   if action=="subtract" { return {"count":count-1} }
   raw
}

fn _counter_view(any raw) any {
   def str caption="Count: "+to_str(raw.get("count",0))
   def list children=[
      flex.text("counter",caption,{"font_size":18,"h":24.0,"w":"grow","color":_ink("text")}),
      flex.from_xml("<row w='grow' h='30' gap='4'><button id='minus' action='subtract' w='grow' h='grow'>-1</button><button id='plus' action='add' w='grow' h='grow'>+1</button></row>")
   ]
   flex.node({"id":"counter_view","dir":"col","gap":5.0,"w":"grow","h":"grow"},children)
}

fn _draw_elm(dict st) {
   if !st.contains("app") { st["app"]=elm.new({"count":0}) }
   def dict app=st["app"]
   def f64 z=gui.scale(),width=min(gui.remaining_w(),250.0*z),height=59.0*z
   def str key=_cache_key("elm:"+to_str(elm.revision(app)),width,height,z)
   if st.get("preview_key","")!=key {
      def dict tree=elm.view(app,_counter_view)
      _cache_commands(st,key,tree,width,height,z)
   }
   def list actions=_draw_commands(st,height)
   gui.text_colored("Revision "+to_str(elm.revision(app)),"text_dim")
   for action in actions { elm.dispatch(app,action,_counter_update) }
}

fn _local_style(bool warm) dict {
   def list bg=warm ? [0.12,0.08,0.04,1.0] : [0.06,0.08,0.17,1.0]
   def list surface=warm ? [0.30,0.16,0.07,1.0] : [0.13,0.23,0.38,1.0]
   def list accent=warm ? [0.93,0.59,0.22,1.0] : [0.32,0.68,0.96,1.0]
   def generated=gui.generate_palette(bg,surface,accent)
   def dict colors=is_dict(generated) ? generated : {}
   def ink=colors.get("text",[1.0,1.0,1.0,1.0])
   {"active":{"background":surface,"border":accent,"text":ink},
      "hovered":{"background":colors.get("surface_hover",surface),"border":accent,"text":ink},
      "pressed":{"background":colors.get("surface_active",surface),"border":accent,"text":ink}}
}

fn _draw_style(dict st) {
   def bool warm=st.get("warm",true)
   if !st.contains("scoped_style") || st.get("style_warm",false)!=warm {
      st["scoped_style"]=_local_style(warm)
      st["style_warm"]=warm
   }
   def f64 z=gui.scale(),width=min(gui.remaining_w(),250.0*z)
   def f64 h=28.0*z,gap=4.0*z
   def bool wide=width>=144.0*z
   gui.spacer_px(wide ? h : 2.0*h+gap)
   def list r=gui.last_item_rect()
   def f64 x=float(r[0]),y=float(r[1])
   def f64 cell=wide ? (width-gap)*0.5 : width
   if gui.button_at("reset","Default",[x,y,cell,h]) { st["warm"]=true }
   def list local_rect=wide ? [x+cell+gap,y,cell,h] : [x,y+h+gap,cell,h]
   if gui.button_at("local",warm ? "Amber" : "Blue",local_rect,st["scoped_style"]) { st["warm"]=!warm }
   gui.spacer_px(4.0*z)
   gui.text_colored("Local style only","text_dim")
}

def list _NAMES=["folder","play","code","check"]
def list _CAPTIONS=["Folder","Play","Code","Check"]

fn _draw_icons(dict st) {
   def f64 z=gui.scale(),width=min(gui.remaining_w(),180.0*z)
   def int pixels=icons.sprite_pixels(24.0,z)
   if int(st.get("icon_pixels",0))!=pixels {
      _=icons.warm_sprites(_NAMES,pixels)
      st["icon_pixels"]=pixels
   }
   def int columns=width>=132.0*z ? 4 : 2
   def int rows=4/columns
   def f64 gap=min(4.0*z,width*0.1),h=32.0*z
   gui.spacer_px(float(rows)*h+float(rows-1)*gap)
   def list rect=gui.last_item_rect()
   def f64 x=float(rect[0]),y=float(rect[1])
   def f64 cell=(width-float(columns-1)*gap)/float(columns)
   mut str selected=to_str(st.get("selected","folder"))
   for i in range(4) {
      def str name=_NAMES[i],caption=_CAPTIONS[i]
      def sprite=icons.icon_sprite(name,pixels)
      def bool available=is_dict(sprite) && int(sprite.get("tex",-1))>=0
      def list bounds=[x+float(i%columns)*(cell+gap),y+float(int(i/columns))*(h+gap),cell,h]
      if gui.icon_button_at("svg_"+name,sprite,available ? "" : caption,bounds,selected==name,nil,caption) {
         selected=name
         st["selected"]=name
      }
      gui.tooltip(name+".svg")
   }
   gui.spacer_px(4.0*z)
   gui.text_colored(selected+".svg","text_dim")
}

fn draw(str id,dict st) {
   gui.push_id("overviewapp")
   gui.push_id(id)
   match id {
      "layout" -> { _draw_layout(st) }
      "elm" -> { _draw_elm(st) }
      "style" -> { _draw_style(st) }
      "icons" -> { _draw_icons(st) }
      _ -> {}
   }
   gui.pop_id()
   gui.pop_id()
}
