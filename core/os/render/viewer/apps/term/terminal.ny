;; Keywords: terminal vterm font metrics grid viewport viewer ui
;; Shared terminal font and cell-layout policy for standalone and embedded terminals.
module core.os.render.viewer.apps.term.terminal(
   default_override, font_filter_mode, default_font_filter, font_from_candidates,
   terminal_font_map, terminal_cell_size, terminal_grid_size
)

use core
use core.common as common
use core.os.path as ospath
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render
use core.os.render.viewer.apps.term.vterm as vterm
use core.str as str

fn default_override(any tag, any suffix) str {
   def key_tag = "NY_" + str.upper(to_str(tag)) + "_" + str.upper(to_str(suffix))
   def key_shared = "NY_UI_" + str.upper(to_str(suffix))
   def tag_value = common.env_trim(key_tag)
   if tag_value.len > 0 { return tag_value }
   common.env_trim(key_shared)
}

fn font_filter_mode(any mode, int fallback) int {
   match mode {
      "nearest", "point", "pixel" -> { return render.FONT_FILTER_NEAREST }
      "linear", "bilinear", "smooth" -> { return render.FONT_FILTER_LINEAR }
      _ -> fallback
   }
}

fn default_font_filter(any tag, int fallback=render.FONT_FILTER_DEFAULT, str suffix="FONT_FILTER") int {
   def raw = default_override(tag, suffix)
   raw.len == 0 ? fallback : font_filter_mode(str.lower(str.strip(raw)), fallback)
}

fn font_from_candidates(int size, list candidates=assets.MONO_FONT_CANDIDATES, int font_filter=-1) int {
   mut i = 0
   while i < candidates.len {
      def raw = candidates.get(i, "")
      def resolved = ospath.resolve_repo_asset(raw)
      def path = resolved.len > 0 ? resolved : raw
      def filter = str.find(str.lower(raw), "monocraft") >= 0 ? render.FONT_FILTER_NEAREST : font_filter
      def f = render.font_load(path, size, filter)
      if f { return f }
      i += 1
   }
   0
}

fn terminal_font_map(any size, int font_filter=render.FONT_FILTER_NEAREST, int emoji_filter=render.FONT_FILTER_LINEAR,
   str reg_path="", str bold_path="", str ital_path="", str emoji_path="", bool emoji_on=true,
   any fallback_font=0) dict {
   "Loads a consistent regular/bold/italic/emoji font map; an optional caller font is the first fallback."
   mut regular = 0
   def font_size = int(size)
   if reg_path.len > 0 { regular = render.font_load(reg_path, font_size, font_filter) }
   if !regular && fallback_font { regular = fallback_font }
   if !regular { regular = font_from_candidates(font_size, assets.TERM_FONT_CANDIDATES, font_filter) }
   if !regular { regular = render.font_load(assets.TERM_FONT_DEFAULT, font_size, font_filter) }
   mut bold = regular
   mut italic = regular
   mut emoji = regular
   if bold_path.len > 0 { bold = common.value_or(render.font_load(bold_path, font_size, font_filter), regular) }
   if ital_path.len > 0 { italic = common.value_or(render.font_load(ital_path, font_size, font_filter), regular) }
   if emoji_on {
      def ep = emoji_path.len > 0 ? emoji_path : "/usr/share/fonts/noto/NotoColorEmoji.ttf"
      emoji = common.value_or(render.font_load(ep, font_size, emoji_filter), regular)
   }
   {"regular": regular, "bold": bold, "italic": italic, "emoji": emoji}
}

fn terminal_cell_size(any font_id, any font_size) list {
   vterm.cell_size(int(font_id), float(font_size))
}

fn terminal_grid_size(any pixel_w, any pixel_h, any cell_w, any cell_h,
   int max_cols=320, int max_rows=160, int min_cols=0, int min_rows=0) list {
   vterm.grid_size(float(pixel_w), float(pixel_h), float(cell_w), float(cell_h), max_cols, max_rows, min_cols, min_rows)
}

#main {
   assert(font_filter_mode("nearest", render.FONT_FILTER_LINEAR) == render.FONT_FILTER_NEAREST, "terminal nearest font filter")
   assert(font_filter_mode("linear", render.FONT_FILTER_NEAREST) == render.FONT_FILTER_LINEAR, "terminal linear font filter")
   assert(terminal_cell_size(0, 16.0).len == 2 && terminal_grid_size(800.0, 480.0, 10.0, 20.0).get(0) == 80, "terminal shared metrics")
   assert(terminal_grid_size(4096.0, 2048.0, 8.0, 16.0).get(0) == 320, "terminal default grid cap")
   print("✓ core.os.render.viewer.apps.term.terminal self-test passed")
}
