;; Master Nytrix benchmark runner & regression gate: micro + desktop VK/GL + WebGL2.
;;
;; Usage:
;;   ny etc/labs/tests/bench/perf_suite.ny --tag v2-baseline --profile-imports
;;   ny etc/labs/tests/bench/perf_suite.ny --tag wave1 --gate build/diagnostics/perf-opt/v2-baseline/summary.json
use core
use core.str as str
use core.math as math
use core.math.float as fl
use core.math.parse.data.json as json
use core.os (args,getcwd,file_read,file_write,file_exists,is_file,is_dir,monotonic_ns,msleep,file_remove,exit)
use core.os.path as ospath
use core.os.fs as fs
use core.comp.tools.project.files as files

fn _repo_root() str {
   mut str p=to_str(args()[0])
   if !ospath.is_abs(p) { p=getcwd()+"/"+p }
   mut str r=ospath.dirname(p)
   for i in range(4) { r=ospath.dirname(r) }
   r
}

fn _round(f64 v,int digits) f64 {
   mut f64 scale=1.0
   for i in range(digits) { scale=scale*10.0 }
   float(math.round(v*scale))/scale
}

fn _pct_delta(f64 base_v,f64 cur_v) f64 {
   if base_v==0.0 { return cur_v==0.0 ? 0.0 : 100.0 }
   ((cur_v-base_v)/math.abs(base_v))*100.0
}

fn _csv_escape(any v) str {
   def str s=to_str(v)
   mut bool need=false
   for i in range(s.len) {
      def int c=load8(s,i)
      if c==44 || c==34 || c==10 || c==13 { need=true break }
   }
   if !need { return s }
   "\""+str.str_replace(s,"\"","\"\"")+"\""
}

fn _write_rows_csv(str path,list fields,list rows) {
   def str nl=chr(10)
   mut str out=str.join(fields,",")+nl
   for row in rows {
      mut list cells=[]
      for f in fields {
         def str k=to_str(f)
         cells=cells.append(_csv_escape(row.get(k,"")))
      }
      out=out+str.join(cells,",")+nl
   }
   _=file_write(path,out)
}

fn _fmt_signed(f64 v,int digits) str {
   mut f64 scale=1.0
   for i in range(digits) { scale=scale*10.0 }
   mut str s=str.to_fixed(math.abs(v),digits)
   (v<0.0 ? "-" : "+")+s
}

fn _fmt_fixed(f64 v,int digits) str {
   str.to_fixed(v,digits)
}

fn _pad_right(str s,int width) str {
   mut str out=s
   while out.len<width { out=out+" " }
   out
}

fn _pad_left(str s,int width) str {
   mut str out=s
   while out.len<width { out=" "+out }
   out
}

fn _num_str(any v) str {
   if is_int(v) || is_float(v) { return json.json_encode(v) }
   to_str(v)
}

fn _samples(dict summary,str suite) list {
   if suite=="webgl" {
      def any w=summary.get("webgl",{})
      if is_dict(w) {
         def any sc=w.get("scenarios",[])
         if is_list(sc) { return sc }
      }
      return []
   }
   def any v=summary.get(suite,[])
   is_list(v) ? v : []
}

fn _fail_msg(str msg) {
   files.fail(msg)
}

@effects(all)
fn _validate_one_error(dict summary,str suite) str {
   mut dict seen={}
   def list rows=_samples(summary,suite)
   if rows.len==0 { return suite+": no samples" }
   if suite=="webgl" {
      def any w=summary.get("webgl",{})
      if is_dict(w) {
         def any ce=w.get("console_errors",[])
         if is_list(ce) && ce.len>0 { return "webgl: browser reported errors" }
      }
   }
   mut str prefix=""
   mut str unit="us"
   if suite=="desktop" { prefix="frame_" unit="ms" }
   elif suite=="webgl" { prefix="cpu_" unit="ms" }
   for row in rows {
      if !is_dict(row) { return suite+": invalid sample" }
      def str name=to_str(row.get("name",""))
      if name=="" || seen.contains(name) {
         return suite+": empty or duplicate scenario "+name
      }
      seen[name]=true
      def any nv=row.get(suite=="micro" ? "n" : "measured_frames",0)
      mut bool nok=is_int(nv) && int(nv)>0
      if !nok { return name+": unsuccessful run or no samples" }
      if suite=="desktop" && int(nv)<100 { return name+": need at least 100 measured frames for p99" }
      def any rcv=row.get("rc",0)
      if int(rcv)!=0 { return name+": unsuccessful run or no samples" }
      mut list timings=[]
      for q in [50,95,99] {
         def str key=prefix+"p"+to_str(q)+"_"+unit
         def any tv=row.get(key,nil)
         if tv==nil || !(is_int(tv) || is_float(tv)) { return name+": invalid percentiles" }
         def f64 fv=float(tv)
         if fl.is_nan(fv) || fl.is_inf(fv) || fv<=0.0 { return name+": invalid percentiles" }
         timings=timings.append(fv)
      }
      mut list sorted_t=[]
      for x in timings { sorted_t=sorted_t.append(float(x)) }
      sorted_t=sorted(sorted_t)
      mut int ti=0
      while ti<timings.len {
         if float(timings[ti])!=float(sorted_t[ti]) { return name+": invalid percentiles" }
         ti+=1
      }
      if suite=="micro" {
         def any ck=row.get("checksum",nil)
         if ck==nil || !(is_int(ck) || is_float(ck)) || fl.is_nan(float(ck)) || fl.is_inf(float(ck)) {
            return name+": missing or invalid checksum"
         }
      }
   }
   ""
}

@effects(all)
fn _validate_one(dict summary,str suite) {
   def str why=_validate_one_error(summary,suite)
   if why!="" { _fail_msg(why) }
}

@effects(all)
fn _validate_samples(dict summary,list suites) {
   for s in suites { _validate_one(summary,to_str(s)) }
}

@effects(all)
fn _gate_shape_error(dict cur,dict base,list suites) str {
   if suites.contains("webgl") {
      def any bw=base.get("webgl",{})
      def any cw=cur.get("webgl",{})
      if is_dict(bw) && is_dict(cw) {
         if bw.get("software",false)!=cw.get("software",false) {
            return "webgl: incompatible software and hardware runs"
         }
      }
   }
   for s in suites {
      def str sn=to_str(s)
      def list missing=_missing_names(base,_samples(cur,sn),sn)
      if missing.len>0 { return sn+": missing scenarios "+str.join(missing,", ") }
      def list extra=_missing_names(cur,_samples(base,sn),sn)
      if extra.len>0 { return sn+": no baseline for "+str.join(extra,", ") }
      if sn=="desktop" {
         def dict previous={}
         for r in _samples(base,sn) { previous[r["name"]]=r }
         for r in _samples(cur,sn) {
            def str name=to_str(r["name"])
            for field in ["backend","resolution","renderer"] {
               if previous[name].get(field,"")!=r.get(field,"") { return name+": incompatible "+field }
            }
         }
      }
   }
   ""
}

fn _check_metric(str suite,str name,str metric,f64 base_v,f64 cur_v,f64 max_reg_pct,f64 noise_floor,bool higher_is_better=false) dict {
   if base_v<=0.0 && cur_v<=0.0 { return {} }
   def f64 delta=_pct_delta(base_v,cur_v)
   mut f64 reg_pct=delta
   if higher_is_better { reg_pct=0.0-delta }
   def f64 abs_diff=math.abs(cur_v-base_v)
   mut f64 speedup=0.0
   if higher_is_better && base_v>0.0 { speedup=cur_v/base_v }
   elif cur_v>0.0 { speedup=base_v/cur_v }
   mut str status="ok"
   if reg_pct>max_reg_pct && abs_diff>noise_floor { status="REGRESSION" }
   elif reg_pct<0.0-max_reg_pct && abs_diff>noise_floor { status="improved" }
   {
      "suite":suite,
      "name":name,
      "metric":metric,
      "baseline":_round(base_v,3),
      "current":_round(cur_v,3),
      "delta_pct":_round(delta,2),
      "speedup_x":_round(speedup,3),
      "limit_pct":max_reg_pct,
      "status":status
   }
}

fn _missing_names(dict base,list actual,str suite) list {
   mut dict have={}
   for r in actual { if is_dict(r) { have[to_str(r.get("name",""))]=true } }
   mut list missing=[]
   for r in _samples(base,suite) {
      if is_dict(r) {
         def str n=to_str(r.get("name",""))
         if !have.contains(n) { missing=missing.append(n) }
      }
   }
   sorted(missing)
}

@effects(all)
fn _evaluate_diff_and_gate(dict cur,dict base,dict cfg) dict {
   mut list rows=[]
   mut list violations=[]
   mut list improvements=[]
   mut list temp_rows=[]
   ;; suites intersection
   mut list suites=[]
   for s in ["desktop","micro","webgl"] { if base.contains(s) { suites=suites.append(s) } }
   if suites.len==0 { _fail_msg("empty benchmark baseline") }
   _validate_samples(base,suites)
   _validate_samples(cur,suites)
   def str shape_error=_gate_shape_error(cur,base,suites)
   if shape_error!="" { _fail_msg(shape_error) }
   ;; 1. Micro
   mut dict b_micro={}
   for r in base.get("micro",[]) { if is_dict(r) { b_micro[to_str(r.get("name",""))]=r } }
   for r in cur.get("micro",[]) {
      if !is_dict(r) { continue }
      def str name=to_str(r.get("name",""))
      if !b_micro.contains(name) { continue }
      def dict b=b_micro[name]
      def f64 bp50=float(b.get("p50_us",0)),cp50=float(r.get("p50_us",0))
      def f64 bp95=float(b.get("p95_us",0)),cp95=float(r.get("p95_us",0))
      def f64 bp99=float(b.get("p99_us",0)),cp99=float(r.get("p99_us",0))
      temp_rows=temp_rows.append(_check_metric("micro",name,"p50_us",bp50,cp50,float(cfg["max_p50"]),float(cfg["noise_us"])))
      temp_rows=temp_rows.append(_check_metric("micro",name,"p95_us",bp95,cp95,float(cfg["max_p95"]),float(cfg["noise_us"])))
      temp_rows=temp_rows.append(_check_metric("micro",name,"p99_us",bp99,cp99,float(cfg["max_p99"]),float(cfg["noise_us"])))
      def f64 b_ck=float(b.get("checksum",0)),c_ck=float(r.get("checksum",0))
      def f64 limit=1e-3
      def f64 rel=math.abs(b_ck)*1e-4
      if rel>limit { limit=rel }
      if math.abs(c_ck-b_ck)>limit {
         temp_rows=temp_rows.append({
               "suite":"micro","name":name,"metric":"checksum","baseline":b_ck,"current":c_ck,
               "delta_pct":_round(_pct_delta(b_ck,c_ck),4),"speedup_x":1.0,"limit_pct":0.01,"status":"REGRESSION"
            })
      }
   }
   ;; 2. Desktop
   mut dict b_desk={}
   for r in base.get("desktop",[]) { if is_dict(r) { b_desk[to_str(r.get("name",""))]=r } }
   for r in cur.get("desktop",[]) {
      if !is_dict(r) { continue }
      def str name=to_str(r.get("name",""))
      if !b_desk.contains(name) { continue }
      def dict b=b_desk[name]
      temp_rows=temp_rows.append(_check_metric("desktop",name,"frame_p50_ms",float(b.get("frame_p50_ms",0)),float(r.get("frame_p50_ms",0)),float(cfg["max_p50"]),float(cfg["noise_ms"])))
      temp_rows=temp_rows.append(_check_metric("desktop",name,"frame_p95_ms",float(b.get("frame_p95_ms",0)),float(r.get("frame_p95_ms",0)),float(cfg["max_p95"]),float(cfg["noise_ms"])))
      temp_rows=temp_rows.append(_check_metric("desktop",name,"frame_p99_ms",float(b.get("frame_p99_ms",0)),float(r.get("frame_p99_ms",0)),float(cfg["max_p99"]),float(cfg["noise_ms"])))
      if float(b.get("draws_mean",0))>0.0 {
         temp_rows=temp_rows.append(_check_metric("desktop",name,"draws_mean",float(b.get("draws_mean",0)),float(r.get("draws_mean",0)),float(cfg["max_draw"]),1.0))
      }
      if float(b.get("rss_kb",-1))>0.0 && float(r.get("rss_kb",-1))>0.0 {
         temp_rows=temp_rows.append(_check_metric("desktop",name,"rss_kb",float(b.get("rss_kb",0)),float(r.get("rss_kb",0)),float(cfg["max_alloc"]),4096.0))
      }
   }
   ;; 3. WebGL
   mut dict b_web={}
   def any bwg=base.get("webgl",{})
   if is_dict(bwg) {
      for r in bwg.get("scenarios",[]) { if is_dict(r) { b_web[to_str(r.get("name",""))]=r } }
   }
   def any cwg=cur.get("webgl",{})
   mut list cur_web=[]
   if is_dict(cwg) {
      def any sc=cwg.get("scenarios",[])
      if is_list(sc) { cur_web=sc }
   }
   for r in cur_web {
      if !is_dict(r) { continue }
      def str name=to_str(r.get("name",""))
      if !b_web.contains(name) { continue }
      def dict b=b_web[name]
      temp_rows=temp_rows.append(_check_metric("webgl",name,"cpu_p50_ms",float(b.get("cpu_p50_ms",0)),float(r.get("cpu_p50_ms",0)),float(cfg["max_p50"]),float(cfg["noise_ms"])))
      temp_rows=temp_rows.append(_check_metric("webgl",name,"cpu_p95_ms",float(b.get("cpu_p95_ms",0)),float(r.get("cpu_p95_ms",0)),float(cfg["max_p95"]),float(cfg["noise_ms"])))
      temp_rows=temp_rows.append(_check_metric("webgl",name,"cpu_p99_ms",float(b.get("cpu_p99_ms",0)),float(r.get("cpu_p99_ms",0)),float(cfg["max_p99"]),float(cfg["noise_ms"])))
      if float(b.get("draws_mean",0))>0.0 {
         temp_rows=temp_rows.append(_check_metric("webgl",name,"draws_mean",float(b.get("draws_mean",0)),float(r.get("draws_mean",0)),float(cfg["max_draw"]),1.0))
      }
      if float(b.get("buffer_upload_kb_mean",0))>0.0 {
         temp_rows=temp_rows.append(_check_metric("webgl",name,"buffer_upload_kb_mean",float(b.get("buffer_upload_kb_mean",0)),float(r.get("buffer_upload_kb_mean",0)),float(cfg["max_alloc"]),16.0))
      }
      if float(b.get("wasm_heap_mb",0))>0.0 {
         temp_rows=temp_rows.append(_check_metric("webgl",name,"wasm_heap_mb",float(b.get("wasm_heap_mb",0)),float(r.get("wasm_heap_mb",0)),float(cfg["max_alloc"]),4.0))
      }
   }
   for rec in temp_rows {
      rows=rows.append(rec)
      def str st=to_str(rec.get("status",""))
      if st=="REGRESSION" { violations=violations.append(rec) }
      elif st=="improved" { improvements=improvements.append(rec) }
   }
   {
      "passed":violations.len==0,
      "baseline_tag":to_str(base.get("tag","baseline")),
      "current_tag":to_str(cur.get("tag","current")),
      "thresholds":cfg,
      "total_checks":rows.len,
      "violation_count":violations.len,
      "improvement_count":improvements.len,
      "violations":violations,
      "improvements":improvements,
      "rows":rows
   }
}

fn _cap(str s) str {
   if s.len==0 { return s }
   str.upper(str._substr(s,0,1))+str._substr(s,1,s.len)
}

fn _render_diff_markdown(dict diff) str {
   def bool passed=bool(diff.get("passed",false))
   mut str verdict="PASS"
   if !passed { verdict="FAIL ("+to_str(diff.get("violation_count",0))+" regressions)" }
   mut list lines=[]
   lines=lines.append("# Nytrix Benchmark Diff: `"+to_str(diff.get("baseline_tag",""))+"` -> `"+to_str(diff.get("current_tag",""))+"`")
   lines=lines.append("")
   lines=lines.append("**Gate Verdict:** `"+verdict+"` | Checks: "+to_str(diff.get("total_checks",0))+" | Improved: "+to_str(diff.get("improvement_count",0))+" | Regressions: "+to_str(diff.get("violation_count",0)))
   lines=lines.append("")
   def list violations=diff.get("violations",[])
   if violations.len>0 {
      lines=lines.append("## Regressions")
      lines=lines.append("")
      lines=lines.append("| Suite | Scenario | Metric | Baseline | Current | Delta | Limit |")
      lines=lines.append("|---|---|---|---:|---:|---:|---:|")
      for v in violations {
         if !is_dict(v) { continue }
         lines=lines.append("| "+to_str(v.get("suite",""))+" | `"+to_str(v.get("name",""))+"` | `"+to_str(v.get("metric",""))+"` | "+_num_str(v.get("baseline",0))+" | "+_num_str(v.get("current",0))+" | "+_fmt_signed(float(v.get("delta_pct",0)),2)+"% | +"+to_str(v.get("limit_pct",0))+"% |")
      }
      lines=lines.append("")
   }
   def list rows=diff.get("rows",[])
   for suite in ["micro","desktop","webgl"] {
      mut list srows=[]
      for r in rows { if is_dict(r) && to_str(r.get("suite",""))==suite { srows=srows.append(r) } }
      if srows.len==0 { continue }
      lines=lines.append("## "+_cap(suite))
      lines=lines.append("")
      lines=lines.append("| Scenario | Metric | Baseline | Current | Delta | Speedup | Status |")
      lines=lines.append("|---|---|---:|---:|---:|---:|---|")
      for r in srows {
         lines=lines.append("| `"+to_str(r.get("name",""))+"` | `"+to_str(r.get("metric",""))+"` | "+_num_str(r.get("baseline",0))+" | "+_num_str(r.get("current",0))+" | "+_fmt_signed(float(r.get("delta_pct",0)),2)+"% | "+_fmt_fixed(float(r.get("speedup_x",0)),2)+"x | "+to_str(r.get("status",""))+" |")
      }
      lines=lines.append("")
   }
   str.join(lines,"\n")
}

@effects(all)
fn _write_diff_reports(str out_dir,dict diff) {
   _=file_write(out_dir+"/diff.json",json.json_encode(diff))
   _=file_write(out_dir+"/diff.md",_render_diff_markdown(diff))
   def list fields=["suite","name","metric","baseline","current","delta_pct","speedup_x","limit_pct","status"]
   _write_rows_csv(out_dir+"/diff.csv",fields,diff.get("rows",[]))
   print("\n=== COMPARISON / REGRESSION GATE ===")
   for r in diff.get("rows",[]) {
      if !is_dict(r) { continue }
      def str metric=to_str(r.get("metric",""))
      def str status=to_str(r.get("status",""))
      if metric=="p50_us" || metric=="frame_p50_ms" || metric=="cpu_p50_ms" || metric=="draws_mean" || metric=="checksum" || status=="REGRESSION" {
         mut str mark="  "
         if status=="REGRESSION" { mark="!!" }
         elif status=="improved" { mark="++" }
         print("  "+mark+" ["+_pad_right(to_str(r.get("suite","")),7)+"] "+_pad_right(to_str(r.get("name","")),26)+" "+_pad_right(metric,18)+": "+
            _pad_left(_fmt_fixed(float(r.get("baseline",0)),2),9)+" -> "+_pad_left(_fmt_fixed(float(r.get("current",0)),2),9)+
            " ("+_fmt_signed(float(r.get("delta_pct",0)),2)+"%, "+_fmt_fixed(float(r.get("speedup_x",0)),2)+"x) ["+status+"]")
      }
   }
   mut str verdict="PASS"
   if !bool(diff.get("passed",false)) { verdict="FAIL ("+to_str(diff.get("violation_count",0))+" violations)" }
   print("[gate] "+verdict+" -> "+out_dir+"/diff.md | "+out_dir+"/diff.csv | "+out_dir+"/diff.json")
}

@effects(all)
fn _build_and_run_micro(str root,str out_dir,str micro_bin,str compiler,bool rebuild) list {
   files.make_dirs(ospath.dirname(micro_bin))
   if rebuild || !file_exists(micro_bin) {
      def list cmd=[compiler,"-O2","--native-only","--run=none","--no-progress","--warn=none","--output="+micro_bin,root+"/etc/labs/tests/bench/perf_micro.ny"]
      print("[micro] building: "+str.join(cmd," "))
      def dict r=files.run(cmd,300)
      if int(r.get("code",1))!=0 {
         def str said=to_str(r.get("stdout",""))
         def int cut=said.len>4000 ? said.len-4000 : 0
         eprint(str._substr(said,cut,said.len))
         _fail_msg("perf_micro build failed ("+to_str(r.get("code",1))+")")
      }
   }
   print("[micro] running ...")
   def list runcmd=["/bin/sh","-c","cd \"$1\" || exit 127; shift; exec \"$@\"","sh",root,"/usr/bin/env","NY_AUDIO_BACKEND=none","PULSE_SERVER=no-audio",micro_bin]
   def dict r=files.run(runcmd,180)
   def str out=to_str(r.get("stdout",""))
   _=file_write(out_dir+"/micro.log",out+"\n")
   mut list rows=[]
   def str nl=chr(10)
   for line in str.split(out,nl) {
      if str.startswith(line,"BENCH ") {
         def str payload=str._substr(line,6,line.len)
         def any row=json.json_decode(payload)
         if is_dict(row) { rows=rows.append(row) }
      }
   }
   if rows.len==0 { _fail_msg("no BENCH samples in micro.log") }
   _=file_write(out_dir+"/micro.json",json.json_encode(rows))
   def list fields=["name","n","unit","mean_us","min_us","p50_us","p95_us","p99_us","max_us","checksum","rss_kb"]
   _write_rows_csv(out_dir+"/micro.csv",fields,rows)
   for row in rows {
      if !is_dict(row) { continue }
      def str name=to_str(row.get("name",""))
      print("  [micro] "+_pad_right(name,28)+" mean="+_pad_left(_fmt_fixed(float(row.get("mean_us",0)),2),9)+" "+_pad_right(to_str(row.get("unit","us")),8)+" p50="+_pad_left(_fmt_fixed(float(row.get("p50_us",0)),2),9)+" p95="+_pad_left(_fmt_fixed(float(row.get("p95_us",0)),2),9)+" p99="+_pad_left(_fmt_fixed(float(row.get("p99_us",0)),2),9)+" rss="+_num_str(row.get("rss_kb",-1))+"KB ck="+_num_str(row.get("checksum",0)))
   }
   if int(r.get("code",1))!=0 { _fail_msg("perf_micro exited "+to_str(r.get("code",1))) }
   rows
}

@effects(all)
fn _copy_row(dict r) dict {
   mut dict out={}
   for k in r.keys() { out[k]=r.get(k,nil) }
   out
}

fn _sample_row() dict {
   {"name":"draw","n":120,"p50_us":10,"p95_us":11,"p99_us":12,"checksum":0}
}

fn _row_changed(dict sample,str key,any value) dict {
   mut dict r=_copy_row(sample)
   r[key]=value
   r
}

@effects(all)
fn _selftest_fail(str why) {
   files.fail("perf_suite selftest: "+why)
}

@effects(all)
fn _run_selftest() {
   def dict cfg={"max_p50":5.0,"max_p95":5.0,"max_p99":5.0,"max_draw":5.0,"max_alloc":5.0,"noise_us":2.0,"noise_ms":0.25}
   def dict sample=_sample_row()
   mut list bad_rows=[]
   bad_rows=bad_rows.append([])
   bad_rows=bad_rows.append([sample,sample])
   bad_rows=bad_rows.append([_row_changed(sample,"n",0)])
   bad_rows=bad_rows.append([_row_changed(sample,"rc",1)])
   bad_rows=bad_rows.append([_row_changed(sample,"p50_us",fl.nan_val())])
   bad_rows=bad_rows.append([_row_changed(sample,"p95_us",9)])
   bad_rows=bad_rows.append([_row_changed(sample,"checksum",nil)])
   bad_rows=bad_rows.append([_row_changed(sample,"p99_us",nil)])
   for rows in bad_rows {
      if _validate_one_error({"micro":rows},"micro")=="" { _selftest_fail("accepted bad micro rows") }
   }
   def dict audio=_row_changed(sample,"name","audio")
   def dict missing_base={"micro":[sample,audio]}
   def str missing_err=_gate_shape_error({"micro":[sample]},missing_base,["micro"])
   if !str.str_contains(missing_err,"audio") { _selftest_fail("missing scenario not reported") }
   def dict walk={"name":"walk","measured_frames":20,"cpu_p50_ms":5,"cpu_p95_ms":6,"cpu_p99_ms":7}
   mut dict web_base={"webgl":{"software":true,"scenarios":[walk]}}
   mut dict web_cur={"webgl":{"software":false,"scenarios":[walk]}}
   def str hw_err=_gate_shape_error(web_cur,web_base,["webgl"])
   if !str.str_contains(hw_err,"hardware") { _selftest_fail("webgl hardware mismatch not reported") }
   web_base["webgl"]["console_errors"]=["RuntimeError"]
   def str browser_err=_validate_one_error(web_base,"webgl")
   if !str.str_contains(browser_err,"browser") { _selftest_fail("webgl browser errors not reported") }
   def dict base_summary={"micro":[sample]}
   def dict same=_evaluate_diff_and_gate(base_summary,base_summary,cfg)
   if !bool(same.get("passed",false)) { _selftest_fail("identical summary failed gate") }
   def dict changed=_row_changed(sample,"checksum",1)
   changed["p99_us"]=30
   def dict diff=_evaluate_diff_and_gate({"micro":[changed]},base_summary,cfg)
   if bool(diff.get("passed",true)) { _selftest_fail("regression passed gate") }
   def str folder=files.scratch("/tmp")
   _write_diff_reports(folder,diff)
   def any report=json.json_decode(files.text(folder+"/diff.json"))
   if !is_dict(report) || int(report.get("violation_count",-1))!=2 {
      _selftest_fail("diff.json violation count")
   }
   mut list lines=str.split(str.strip(files.text(folder+"/diff.csv")),"\n")
   mut dict failed={}
   mut int li=1
   while li<lines.len {
      def list cells=str.split(to_str(lines[li]),",")
      if cells.len>=9 && to_str(cells[8])=="REGRESSION" { failed[to_str(cells[2])]=true }
      li+=1
   }
   if failed.len!=2 || !failed.contains("checksum") || !failed.contains("p99_us") {
      _selftest_fail("diff.csv regressions")
   }
   print("perf suite selftest passed")
   files.tidy()
}

def list words=files.arguments()
mut bool selftest=false
mut str tag="",only_arg="micro,desktop,webgl",desktop_only="",compare="",gate="",web_dir=""
mut bool include_audio=false,rebuild=false,rebuild_web=false,profile_imports=false,software=false
mut int webgl_frames=120
mut f64 max_p50=5.0,max_p95=5.0,max_p99=5.0,max_draw=5.0,max_alloc=5.0,noise_us=2.0,noise_ms=0.25
mut int i=0

fn _need(list words,int i,str name) str {
   if i+1>=words.len { files.fail(name+" needs a value") }
   to_str(words[i+1])
}

while i<words.len {
   def str w=to_str(words[i])
   if w=="--tag" || str.startswith(w,"--tag=") {
      if w=="--tag" { tag=_need(words,i,w) i+=1 } else { tag=str._substr(w,6,w.len) }
   } elif w=="--only" || str.startswith(w,"--only=") {
      if w=="--only" { only_arg=_need(words,i,w) i+=1 } else { only_arg=str._substr(w,7,w.len) }
   } elif w=="--desktop-only" || str.startswith(w,"--desktop-only=") {
      if w=="--desktop-only" { desktop_only=_need(words,i,w) i+=1 } else { desktop_only=str._substr(w,15,w.len) }
   } elif w=="--rebuild" { rebuild=true }
   elif w=="--include-audio" { include_audio=true }
   elif w=="--rebuild-web" { rebuild_web=true }
   elif w=="--compare" || str.startswith(w,"--compare=") {
      if w=="--compare" { compare=_need(words,i,w) i+=1 } else { compare=str._substr(w,10,w.len) }
   } elif w=="--gate" || str.startswith(w,"--gate=") {
      if w=="--gate" { gate=_need(words,i,w) i+=1 } else { gate=str._substr(w,7,w.len) }
   } elif w=="--web-dir" || str.startswith(w,"--web-dir=") {
      if w=="--web-dir" { web_dir=_need(words,i,w) i+=1 } else { web_dir=str._substr(w,9,w.len) }
   } elif w=="--profile-imports" { profile_imports=true }
   elif w=="--webgl-frames" || str.startswith(w,"--webgl-frames=") {
      if w=="--webgl-frames" { webgl_frames=atoi(_need(words,i,w)) i+=1 } else { webgl_frames=atoi(str._substr(w,15,w.len)) }
   } elif w=="--software" { software=true }
   elif w=="--max-p50-reg-pct" || str.startswith(w,"--max-p50-reg-pct=") {
      if w=="--max-p50-reg-pct" { max_p50=str.atof(_need(words,i,w)) i+=1 } else { max_p50=str.atof(str._substr(w,18,w.len)) }
   } elif w=="--max-p95-reg-pct" || str.startswith(w,"--max-p95-reg-pct=") {
      if w=="--max-p95-reg-pct" { max_p95=str.atof(_need(words,i,w)) i+=1 } else { max_p95=str.atof(str._substr(w,18,w.len)) }
   } elif w=="--max-p99-reg-pct" || str.startswith(w,"--max-p99-reg-pct=") {
      if w=="--max-p99-reg-pct" { max_p99=str.atof(_need(words,i,w)) i+=1 } else { max_p99=str.atof(str._substr(w,18,w.len)) }
   } elif w=="--max-draw-reg-pct" || str.startswith(w,"--max-draw-reg-pct=") {
      if w=="--max-draw-reg-pct" { max_draw=str.atof(_need(words,i,w)) i+=1 } else { max_draw=str.atof(str._substr(w,19,w.len)) }
   } elif w=="--max-alloc-reg-pct" || str.startswith(w,"--max-alloc-reg-pct=") {
      if w=="--max-alloc-reg-pct" { max_alloc=str.atof(_need(words,i,w)) i+=1 } else { max_alloc=str.atof(str._substr(w,20,w.len)) }
   } elif w=="--noise-floor-us" || str.startswith(w,"--noise-floor-us=") {
      if w=="--noise-floor-us" { noise_us=str.atof(_need(words,i,w)) i+=1 } else { noise_us=str.atof(str._substr(w,17,w.len)) }
   }    elif w=="--noise-floor-ms" || str.startswith(w,"--noise-floor-ms=") {
      if w=="--noise-floor-ms" { noise_ms=str.atof(_need(words,i,w)) i+=1 } else { noise_ms=str.atof(str._substr(w,17,w.len)) }
   } elif w=="--selftest" { selftest=true }
   elif str.startswith(w,"-") { files.fail("unrecognized argument: "+w) }
   else { files.fail("unexpected argument: "+w) }
   i+=1
}

if selftest {
   _run_selftest()
   exit(0)
}

if tag=="" { files.fail("usage: perf_suite.ny --tag NAME [options]") }
def str root=_repo_root()
def str out_root=root+"/build/diagnostics/perf-opt"
def str micro_bin=out_root+"/bin/perf_micro"
def str compiler=root+"/build/release/ny-full"
def str final_web=out_root+"/web-museum-final"
def str fallback_web=root+"/build/web/museum"

if web_dir=="" { web_dir=file_exists(final_web) ? final_web : fallback_web }
def str out_dir=out_root+"/"+tag
files.make_dirs(out_dir)
mut list selected=[]
for part in str.split(only_arg,",") {
   def str k=str.strip(to_str(part))
   if k!="" { selected=selected.append(k) }
}

if selected.len==0 {
   files.fail("--only must select micro, desktop or webgl")
}

for k in selected {
   if to_str(k)!="micro" && to_str(k)!="desktop" && to_str(k)!="webgl" {
      files.fail("--only must select micro, desktop or webgl")
   }
}

def str summary_path=out_dir+"/summary.json"
mut dict summary={}

if file_exists(summary_path) && selected.len!=3 {
   def any loaded=json.json_decode(files.text(summary_path))
   if is_dict(loaded) { summary=loaded }
}

summary["tag"]=tag
def dict tr=files.run(["date","+%Y-%m-%dT%H:%M:%S%z"],10)
summary["timestamp"]=str.strip(to_str(tr.get("stdout","")))

if selected.contains("micro") {
   summary["micro"]=_build_and_run_micro(root,out_dir,micro_bin,compiler,rebuild)
}

if selected.contains("desktop") {
   mut list cmd=[compiler,"--run=jit","--warn=none","-O1",root+"/etc/labs/tests/bench/perf_desktop.ny","--out",out_dir]
   if rebuild { cmd=cmd.append("--rebuild") }
   if include_audio { cmd=cmd.append("--include-audio") }
   if desktop_only!="" {
      cmd=cmd.append("--only")
      cmd=cmd.append(desktop_only)
   }
   def dict r=files.run(cmd,1200)
   def str said=to_str(r.get("stdout",""))
   if said.len>0 {
      def list lines=str.split(said,"\n")
      mut int count=0
      for line in lines {
         if count>=200 { break }
         print(line)
         count+=1
      }
   }
   if int(r.get("code",1))!=0 { _fail_msg("perf_desktop failed ("+to_str(r.get("code",1))+")") }
   def any dj=json.json_decode(files.text(out_dir+"/desktop.json"))
   if is_list(dj) { summary["desktop"]=dj }
}

if selected.contains("webgl") {
   mut list cmd=[compiler,"--run=jit","--warn=none","-O1",root+"/etc/labs/tests/bench/perf_webgl.ny","--app-dir",web_dir,"--out",out_dir,"--frames",to_str(webgl_frames)]
   if software { cmd=cmd.append("--software") }
   if rebuild_web { cmd=cmd.append("--rebuild") }
   if profile_imports { cmd=cmd.append("--profile-imports") }
   def dict r=files.run(cmd,1200)
   def str said=to_str(r.get("stdout",""))
   if said.len>0 { print(said) }
   if int(r.get("code",1))!=0 { _fail_msg("perf_webgl failed ("+to_str(r.get("code",1))+")") }
   def any wj=json.json_decode(files.text(out_dir+"/webgl.json"))
   if is_dict(wj) { summary["webgl"]=wj }
}

_validate_samples(summary,selected)
_=file_write(summary_path,json.json_encode(summary))
print("\n[suite] saved "+summary_path)
def str baseline_path=gate!="" ? gate : compare

if baseline_path!="" {
   def str bp=ospath.is_abs(baseline_path) ? baseline_path : root+"/"+baseline_path
   def any base_any=json.json_decode(files.text(bp))
   if !is_dict(base_any) { _fail_msg("invalid baseline JSON") }
   mut dict base=base_any
   def dict cfg={
      "max_p50":max_p50,
      "max_p95":max_p95,
      "max_p99":max_p99,
      "max_draw":max_draw,
      "max_alloc":max_alloc,
      "noise_us":noise_us,
      "noise_ms":noise_ms
   }
   ;; Never compare stale suites from an older run.
   mut dict kept={}
   for k in base.keys() {
      def str ks=to_str(k)
      if ks=="micro" || ks=="desktop" || ks=="webgl" {
         if selected.contains(ks) { kept[k]=base[k] }
      } else { kept[k]=base[k] }
   }
   base=kept
   if desktop_only!="" && base.contains("desktop") {
      mut dict wanted={}
      for part in str.split(desktop_only,",") {
         def str n=str.strip(to_str(part))
         if n!="" { wanted[n]=true }
      }
      mut list have=[]
      for r in base["desktop"] { if is_dict(r) { have=have.append(to_str(r.get("name",""))) } }
      mut list missing=[]
      for n in wanted.keys() {
         if !have.contains(to_str(n)) { missing=missing.append(to_str(n)) }
      }
      if missing.len>0 { _fail_msg("baseline lacks requested desktop scenarios "+str.join(sorted(missing),", ")) }
      mut list filtered=[]
      for r in base["desktop"] {
         if is_dict(r) && wanted.contains(to_str(r.get("name",""))) { filtered=filtered.append(r) }
      }
      base["desktop"]=filtered
   }
   mut list lacks=[]
   for k in selected { if !base.contains(to_str(k)) { lacks=lacks.append(to_str(k)) } }
   if lacks.len>0 { _fail_msg("baseline lacks suites "+str.join(sorted(lacks),", ")) }
   def dict diff=_evaluate_diff_and_gate(summary,base,cfg)
   _write_diff_reports(out_dir,diff)
   if gate!="" && !bool(diff.get("passed",false)) { exit(2) }
}
