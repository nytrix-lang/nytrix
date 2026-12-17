/* Scope reusable, exactly validated CFGs to a single optimizer invocation.
 * Calls may nest; state is per thread and freed at the outermost exit. */
#ifndef NYR_CFG_CACHE_H
#define NYR_CFG_CACHE_H
void nyr_cfg_cache_begin(void);
void nyr_cfg_cache_end(void);
#endif
