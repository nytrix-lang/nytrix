# Render allocation audit

Static audit of `core/os/render/**` hot paths, ordered by expected call
frequency. This ranks repeated call sites rather than measured allocation
counts; the repository has no allocation sampling hook for Ny objects yet.

| Rank | Path | Per-frame frequency | Allocation behavior |
| --- | --- | --- | --- |
| 1 | `viewer/host/batch.ny` packet actions and `queue_text_runs*` | One or more actions per draw command; text runs can contain many entries | Appends action lists and copies each flat run into a new list in the copying APIs. Highest broad-frequency source. |
| 2 | `viewer/toolkit/gui.ny::_queue_text_ui` | Every visible GUI text item, often many per frame | Appends text, position, and packed color into run storage; starts segments as needed. Segment reuse mitigates some churn. |
| 3 | `viewer/toolkit/gui.ny::_layout_rect` | Each laid out widget/item, commonly hundreds per frame | Builds a four-value rectangle list and stores it as the last item geometry. Returned/stored values make indiscriminate reuse unsafe. |
| 4 | `viewer/editor/runtime.ny::_prepare_visible_runs` and `_append_highlight_runs` | Visible source lines on cache misses, edits, or scrolling | Builds nested syntax run lists and sometimes slices/converts/concatenates strings. Bursty rather than every steady-state frame. |
| 5 | `viewer/editor/runtime.ny::_draw_find_visible` and `_draw_color_swatches_visible` | Visible matches/swatches while those features are active | Converts match positions/colors to strings and builds draw data conditionally. |
| 6 | `backend/vk/mod.ny::cull_extract_frustum_planes` | Once per culling pass | Creates six small plane lists; fixed low-frequency cost relative to per-widget and per-command paths. |

`map`, `filter`, and `clone` were not prominent in always-running render paths;
their occurrences were mostly setup, event, or conditional editor work. This
ranking is a source-level estimate, not a dynamic call-count profile.
