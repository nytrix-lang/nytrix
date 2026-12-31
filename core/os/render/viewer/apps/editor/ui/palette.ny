;; Keywords: editor palette command search actions os ui render viewer text
;; Command palette filtering, ranking, and action dispatch helpers.
;; References:
;; - core.os.render.viewer.apps.editor.input.commands
module core.os.render.viewer.apps.editor.ui.palette(
   commands, matches, which_key,
   state, open, open_items, replace_results, items_mode, dismiss, is_open, query, index, set_index,
   scroll, visible, set_visible, scroll_by, visible_matches,
   state_matches, selected, handle_key, wants_choose, handle_char
)

use core
use core.str as str
use core.os.render.viewer.apps.editor.input.commands as cmd
use core.os.render.window
use core.os.render.window.consts as key

;; Returns the result of the `commands` operation.
fn commands() list {
   cmd.commands()
}

;; Returns the result of the `state` operation.
fn state() any {
   {"open": false, "query": "", "index": 0, "scroll": 0, "visible": 12, "cfg": cmd.config()}
}

;; The palette state is passed and returned as `any`. Declared `dict`, a state
;; that went through this module came back as an untagged handle: stored in
;; the caller's state table it no longer tested as a dict, and the palette
;; stayed closed the second time it was opened.
;; Opens the command palette.
fn open(any st) any {
   st["command_cache"] = nil
   st["open"] = true
   st["query"] = ""
   st["index"] = 0
   st["scroll"] = 0
   st["items"] = []
   st["results_ranked"] = false
   st["mode"] = ""
   st["choose"] = false
   return st
}

;; Opens the palette over an explicit item list instead of the commands.
;; Rows use the command shape [title, id, key, detail, tag]; `mode` names the
;; list (for example "buffers") so the caller knows how to apply a choice.
fn open_items(any st, list rows, str mode) any {
   st = open(st)
   st["items"] = rows
   st["mode"] = mode
   return st
}

;; Replaces an item source's query results without applying palette fuzzy matching.
fn replace_results(any st, list rows) any {
   st["items"] = rows
   st["results_ranked"] = true
   st["index"] = 0
   st["scroll"] = 0
   return st
}

;; Returns the active item-list mode, or "" for the command palette.
fn items_mode(any st) str { to_str(st.get("mode", "")) }

;; Hides the palette and returns the state. The name is deliberately unique:
;; as `close` the call `palette.close(state)` ran the OS file-descriptor
;; close, and as `hide` it collided with the window module's `hide`, which
;; also mis-bound the functions exported after it.
fn dismiss(any st) any {
   st["open"] = false
   st["choose"] = false
   return st
}

fn is_open(any st) bool { bool(st.get("open", false)) }

fn query(any st) str { to_str(st.get("query", "")) }

fn index(any st) int { int(st.get("index", 0)) }

fn scroll(any st) int { int(st.get("scroll", 0)) }

fn visible(any st) int { max(1, int(st.get("visible", 12))) }

fn _cfg(any st) dict { st.contains("cfg") ? st["cfg"] : cmd.config() }

fn _fuzzy(str q, str s) bool {
   if q.len <= 0 { return true }
   mut qi = 0
   mut si = 0
   while qi < q.len && si < s.len {
      if load8(q, qi) == load8(s, si) { qi += 1 }
      si += 1
   }
   qi == q.len
}

fn _match_level(str q, any row) int {
   if q.len <= 0 { return 0 }
   def title = str.lower(to_str(row.get(0, "")))
   def id = str.lower(to_str(row.get(1, "")))
   def key = str.lower(to_str(row.get(2, "")))
   def tag = str.lower(to_str(row.get(4, "")))
   if str.startswith(title, q) || str.startswith(id, q) || str.startswith(key, q) { return 0 }
   def detail = str.lower(to_str(row.get(3, "")))
   if str.str_contains(title,q) || str.str_contains(id,q) || str.str_contains(key,q) ||
   str.str_contains(tag,q) || str.str_contains(detail,q) { return 1 }
   _fuzzy(q,title+" "+id+" "+key+" "+tag+" "+detail) ? 2 : -1
}

;; Score once. Resolve command aliases in rank order so a direct shortcut
;; always wins over a fuzzy match earlier in the registry.
fn _rank(list rows,str q,bool commands_only,int limit) list {
   if limit<=0 { return [] }
   mut prefix=[]
   mut contains=[]
   mut fuzzy=[]
   for row in rows {
      def level=_match_level(q,row)
      if level==0 { prefix=prefix.append(row) }
      elif level==1 { contains=contains.append(row) }
      elif level==2 { fuzzy=fuzzy.append(row) }
   }
   mut out=[]
   def seen=dict(128)
   for group in [prefix,contains,fuzzy] {
      for row in group {
         if commands_only {
            def id=to_str(row.get(1,""))
            if id!="" {
               if seen.contains(id) { continue }
               seen[id]=true
            }
         }
         out=out.append(row)
         if out.len>=limit { return out }
      }
   }
   out
}

fn matches(str query, int limit=1000000) list {
   _rank(cmd.enabled(cmd.config()),str.lower(str.strip(query)),true,limit)
}

fn _limited(list rows,int limit) list {
   if rows.len<=limit { return rows }
   mut out=[]
   mut int i=0
   while i<limit {
      out=out.append(rows.get(i))
      i+=1
   }
   out
}

fn _same_filters(dict cfg,dict snapshot) bool {
   if cfg.len!=snapshot.len { return false }
   for key in cfg.keys() {
      if !snapshot.contains(key) || snapshot[key]!=cfg[key] { return false }
   }
   true
}

fn state_matches(any st, int limit=1000000) list {
   "Return ranked rows for the current query, shared by drawing, scrolling and selection."
   if limit<=0 { return [] }
   def q=str.lower(str.strip(query(st)))
   if items_mode(st).len>0 {
      def rows=st.get("items",[])
      if bool(st.get("results_ranked",false)) || q=="" { return _limited(rows,limit) }
      return _rank(rows,q,false,limit)
   }
   ;; The registry replaces its row list on rebind. Filter switches can
   ;; change in place, so retain their values separately from the live map.
   def cfg=_cfg(st)
   def source=cmd.all_commands()
   def cache=st.get("command_cache")
   if is_dict(cache) && cache["query"]==q && cache["source"]==source && _same_filters(cfg,cache["filters"]) {
      return _limited(cache["rows"],limit)
   }
   def snapshot=dict(16)
   for key in cfg.keys() { snapshot[key]=cfg[key] }
   def ranked=_rank(cmd.enabled(cfg),q,true,source.len)
   st["command_cache"]={"query":q,"source":source,"filters":snapshot,"rows":ranked}
   _limited(ranked,limit)
}

fn _clamp_scroll(int pos, int total, int view) int {
   min(max(0, pos), max(0, total - max(1, view)))
}

fn _clamp_state(any st, int total) any {
   def view = visible(st)
   def idx = min(max(0, index(st)), max(0, total - 1))
   mut scr = _clamp_scroll(scroll(st), total, view)
   if idx < scr { scr = idx }
   if idx >= scr + view { scr = idx - view + 1 }
   st["index"] = idx
   st["scroll"] = _clamp_scroll(scr, total, view)
   return st
}

;; Updates the visible and returns the resulting state.
fn set_visible(any st, int rows) any {
   st["visible"] = max(1, rows)
   _clamp_state(st, state_matches(st).len)
}

;; Updates the index and returns the resulting state.
fn set_index(any st, int idx) any {
   def opts = state_matches(st)
   st["index"] = min(max(0, idx), max(0, opts.len - 1))
   _clamp_state(st, opts.len)
}

;; Returns the result of the `scroll_by` operation.
fn scroll_by(any st, int delta) any {
   def opts = state_matches(st)
   def view = visible(st)
   st["scroll"] = _clamp_scroll(scroll(st) + delta, opts.len, view)
   def idx = index(st)
   if idx < scroll(st) { st["index"] = scroll(st) }
   elif idx >= scroll(st) + view { st["index"] = min(max(0, opts.len - 1), scroll(st) + view - 1) }
   _clamp_state(st, opts.len)
}

;; Returns the result of the `visible_matches` operation.
fn visible_matches(any st) list {
   def opts = state_matches(st)
   def start = _clamp_scroll(scroll(st), opts.len, visible(st))
   def stop = min(opts.len, start + visible(st))
   mut out = []
   mut i = start
   while i < stop {
      out = out.append(opts.get(i))
      i += 1
   }
   out
}

;; Returns the result of the `selected` operation.
fn selected(any st) list {
   def opts = state_matches(st)
   if opts.len <= 0 { return [] }
   mut int at = index(st)
   if at < 0 { at = 0 }
   if at >= opts.len { at = opts.len - 1 }
   opts.get(at)
}

;; Handles a key press and returns the resulting state; wants_choose(state)
;; tells whether Enter asked to apply the selection.
fn handle_key(any st, any data) any {
   mut picked = false
   def mods = int(data.get("mods", data.get("mod", 0)))
   def ctrl = (mods & (key.MOD_CONTROL | key.MOD_SUPER | key.MOD_META)) != 0
   if window.event_key_is(data, key.KEY_ESCAPE) { st = dismiss(st) }
   elif window.event_key_is(data, key.KEY_ENTER) { picked = true }
   elif ctrl && window.event_key_is(data,key.KEY_U) {
      st["query"]=""
      st["index"]=0
      st["scroll"]=0
   } elif window.event_key_is(data, key.KEY_BACKSPACE) {
      def q = query(st)
      if q.len > 0 {
         ;; A query is UTF-8. Never leave a partial trailing character.
         def any shorter = to_str(str.utf8_slice(q, 0, max(0,str.utf8_len(q)-1)))
         if ctrl {
            ;; ASCII separators cannot occur inside a UTF-8 code point.
            mut int end=q.len
            while end>0 && load8(q,end-1)==32 { end-=1 }
            while end>0 && load8(q,end-1)!=32 { end-=1 }
            st["query"]=to_str(str.str_slice(q,0,end))
         } else { st["query"] = shorter }
      }
      st["index"] = 0
      st["scroll"] = 0
   } else {
      if window.event_key_is(data, key.KEY_UP) || (ctrl && window.event_key_is(data, key.KEY_P)) { st = set_index(st, index(st) - 1) }
      elif window.event_key_is(data, key.KEY_TAB) && (mods & key.MOD_SHIFT)!=0 { st=set_index(st,index(st)-1) }
      elif window.event_key_is(data, key.KEY_DOWN) || window.event_key_is(data, key.KEY_TAB) || (ctrl && window.event_key_is(data, key.KEY_N)) { st = set_index(st, index(st) + 1) }
      elif window.event_key_is(data, key.KEY_PAGE_UP) { st = set_index(st, index(st) - visible(st)) }
      elif window.event_key_is(data, key.KEY_PAGE_DOWN) { st = set_index(st, index(st) + visible(st)) }
      elif window.event_key_is(data, key.KEY_HOME) { st = set_index(st, 0) }
      elif window.event_key_is(data, key.KEY_END) { st = set_index(st, state_matches(st).len - 1) }
   }
   ;; The state itself is returned, carrying the outcome in "choose". Nesting
   ;; it in a result dict lost it: the caller read the nested state back as a
   ;; non-dict and RET then ran the first command instead of the chosen row.
   ;; `return` is explicit and the flag is not called `choose`: with the
   ;; window module imported by the caller, a bare trailing `st` after that
   ;; assignment returned the flag instead of the state.
   st["choose"] = picked
   return st
}

;; Returns true when the last handle_key asked to apply the selected row.
fn wants_choose(any st) bool { bool(st.get("choose", false)) }

;; Handles the char operation and returns the resulting state.
fn handle_char(any st, any data) any {
   def mods = int(data.get("mods", data.get("mod", 0)))
   if (mods & (key.MOD_CONTROL | key.MOD_SUPER | key.MOD_META)) != 0 { return st }
   def cp = int(data.get("char", 0))
   if cp >= 32 && cp != 127 {
      ;; Built as an `any` value: the typed `str` sum stored straight into the
      ;; state read back as a number, so no typed filter ever matched.
      def any next_query = to_str(st.get("query", "")) + str.chr(cp)
      st["query"] = next_query
      st["index"] = 0
      st["scroll"] = 0
   }
   return st
}

;; Finds the key and returns the matching result.
fn which_key(str prefix) list {
   cmd.which_key(prefix)
}

#main {
   mut st = open(state())
   st = handle_char(st, {"char": 114})
   st = set_visible(st, 3)
   st = scroll_by(st, 2)
   assert(commands().len > 0 && selected(st).len > 0 && which_key("C-SPC").len > 0 && visible_matches(st).len <= 3, "editor palette")
   mut ids = dict(128)
   for row in matches("") {
      def id = to_str(row.get(1, ""))
      assert(!ids.contains(id), "command palette shows one row per action")
      ids[id] = true
   }
   assert(matches("C-SPC x b").len > 0 && to_str(matches("C-SPC x b").get(0).get(1, "")) == "switch-buffer", "aliases remain fuzzy-searchable")
   print("✓ viewer editor palette test passed")
}
