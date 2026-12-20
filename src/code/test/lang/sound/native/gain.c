/*
 * Minimal independent CLAP 1.x gain fixture, no SDK required.
 * The plugin receives real planar audio, parameter events, and state streams.
 * State holds a double, including zeros (binary, not a C string).
 */
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <assert.h>

typedef struct { uint32_t major,minor,revision; } version_t;
typedef struct host host_t;
typedef struct plugin plugin_t;
typedef struct {
  version_t version;
  const char *id,*name,*vendor,*url,*manual,*support,*release,*description;
  const char *const *features;
} descriptor_t;
struct host {
  version_t version; void *data;
  const char *name,*vendor,*url,*release;
  const void *(*extension)(const host_t*,const char*);
  void (*restart)(const host_t*),(*process)(const host_t*),(*callback)(const host_t*);
};
typedef struct { uint32_t size,time; uint16_t space,type; uint32_t flags; } event_t;
typedef struct {
  event_t header; uint32_t id; void *cookie; int32_t note;
  int16_t port,channel,key; double value;
} param_event_t;
typedef struct input_events {
  void *ctx; uint32_t (*size)(const struct input_events*);
  const event_t *(*get)(const struct input_events*,uint32_t);
} input_events_t;
typedef struct output_events {
  void *ctx; bool (*push)(const struct output_events*,const event_t*);
} output_events_t;
typedef struct { float **data32; double **data64; uint32_t channels,latency; uint64_t constant_mask; } audio_t;
typedef struct {
  int64_t steady; uint32_t frames; const void *transport;
  const audio_t *inputs; audio_t *outputs; uint32_t input_count,output_count;
  const input_events_t *events; const output_events_t *out;
} process_t;
struct plugin {
  const descriptor_t *desc; void *data;
  bool (*init)(const plugin_t*);
  void (*destroy)(const plugin_t*);
  bool (*activate)(const plugin_t*,double,uint32_t,uint32_t);
  void (*deactivate)(const plugin_t*);
  bool (*start)(const plugin_t*);
  void (*stop)(const plugin_t*),(*reset)(const plugin_t*);
  int32_t (*process)(const plugin_t*,const process_t*);
  const void *(*extension)(const plugin_t*,const char*);
  void (*main_thread)(const plugin_t*);
};
typedef struct { uint32_t id; char name[256]; uint32_t flags,channels; const char *port_type; uint32_t pair; } port_info_t;
typedef struct { uint32_t id,flags; void *cookie; char name[256],module[1024]; double min,max,def; } param_info_t;
typedef struct istream { void *ctx; int64_t (*read)(const struct istream*,void*,uint64_t); } istream_t;
typedef struct ostream { void *ctx; int64_t (*write)(const struct ostream*,const void*,uint64_t); } ostream_t;
typedef struct {
  plugin_t plugin; const host_t *host; _Atomic double gain; int stage; int64_t next;
} gain_t;
static const descriptor_t desc={{1,2,0},"org.nytrix.gain","Native gain","Nytrix",0,0,0,"1",0,0};
static gain_t *g(const plugin_t *p){return p->data;}
static bool init(const plugin_t *p){assert(g(p)->stage==0);g(p)->stage=1;return true;}
static void destroy(const plugin_t *p){assert(g(p)->stage==1);free(g(p));}
static bool activate(const plugin_t *p,double rate,uint32_t min,uint32_t max){assert(g(p)->stage==1&&rate==48000&&min==1&&max==512);g(p)->stage=2;return true;}
static void deactivate(const plugin_t *p){assert(g(p)->stage==2);g(p)->stage=1;}
static bool start(const plugin_t *p){assert(g(p)->stage==2);g(p)->stage=3;return true;}
static void stop(const plugin_t *p){assert(g(p)->stage==3);g(p)->stage=2;}
static uint32_t ports(const plugin_t *p,bool input){(void)p;(void)input;return 1;}
static bool port(const plugin_t *p,uint32_t i,bool input,port_info_t *info){
  (void)p;(void)input;if(i)return false;*info=(port_info_t){.id=0,.name="Main",.flags=1,.channels=2,.port_type="stereo",.pair=UINT32_MAX};return true;
}
static uint32_t params(const plugin_t *p){(void)p;return 1;}
static bool param(const plugin_t *p,uint32_t i,param_info_t *info){
  (void)p;if(i)return false;*info=(param_info_t){.id=91,.name="Gain",.cookie=(void*)0x1234,.min=0,.max=1,.def=1};return true;
}
static bool value(const plugin_t *p,uint32_t id,double *out){if(id!=91)return false;*out=atomic_load(&g(p)->gain);return true;}
static bool save(const plugin_t *p,const ostream_t *s){double v=atomic_load(&g(p)->gain);return s->write(s,&v,8)==8;}
static bool load(const plugin_t *p,const istream_t *s){double v;uint8_t extra;if(s->read(s,&v,8)!=8||s->read(s,&extra,1)!=0||!(v>=0&&v<=1))return false;atomic_store(&g(p)->gain,v);return true;}
static const void *extension(const plugin_t *p,const char *id){
  (void)p;
  static const struct {uint32_t(*count)(const plugin_t*,bool);bool(*get)(const plugin_t*,uint32_t,bool,port_info_t*);} a={ports,port};
  static const struct {uint32_t(*count)(const plugin_t*);bool(*get)(const plugin_t*,uint32_t,param_info_t*);bool(*value)(const plugin_t*,uint32_t,double*);void *text,*parse,*flush;} q={params,param,value,0,0,0};
  static const struct {bool(*save)(const plugin_t*,const ostream_t*);bool(*load)(const plugin_t*,const istream_t*);} state={save,load};
  if(!strcmp(id,"clap.audio-ports"))return &a;
  if(!strcmp(id,"clap.params"))return &q;
  if(!strcmp(id,"clap.state"))return &state;
  return 0;
}
static int32_t process(const plugin_t *p,const process_t *proc){
  gain_t *x=g(p);
  assert(x->stage==3&&proc->steady==x->next&&proc->frames>0&&proc->frames<=512);
  assert(proc->input_count==1&&proc->output_count==1&&proc->inputs[0].channels==2&&proc->outputs[0].channels==2);
  for(uint32_t i=0;i<proc->events->size(proc->events);i++){
    const event_t *h=proc->events->get(proc->events,i);
    if(h->type==5){
      const param_event_t *e=(const void*)h;
      assert(h->size==sizeof(*e)&&e->id==91&&e->cookie==(void*)0x1234&&e->note==-1&&e->port==-1&&e->channel==-1&&e->key==-1);
      atomic_store(&x->gain,e->value);
    }
  }
  double v=atomic_load(&x->gain);
  for(uint32_t ch=0;ch<2;ch++)for(uint32_t i=0;i<proc->frames;i++)proc->outputs[0].data32[ch][i]=(float)(proc->inputs[0].data32[ch][i]*v);
  x->next+=proc->frames;return 1;
}
static uint32_t count(const void *f){(void)f;return 1;}
static const descriptor_t *get(const void *f,uint32_t i){(void)f;return i==0?&desc:0;}
static const plugin_t *create(const void *f,const host_t *host,const char *id){
  (void)f;if(strcmp(id,desc.id))return 0;gain_t *x=calloc(1,sizeof(*x));if(!x)return 0;
  x->host=host;atomic_init(&x->gain,1);
  x->plugin=(plugin_t){&desc,x,init,destroy,activate,deactivate,start,stop,0,process,extension,0};return &x->plugin;
}
static bool entry_init(const char *file){return file!=0;}
static void entry_deinit(void){}
static const void *factory(const char *id){
  static const struct {uint32_t(*count)(const void*);const descriptor_t *(*get)(const void*,uint32_t);const plugin_t *(*create)(const void*,const host_t*,const char*);} f={count,get,create};
  return strcmp(id,"clap.plugin-factory")?0:&f;
}
__attribute__((visibility("default"))) const struct {
  version_t version; bool(*init)(const char*);void(*deinit)(void);const void*(*factory)(const char*);
} clap_entry={{1,2,0},entry_init,entry_deinit,factory};
_Static_assert(sizeof(param_event_t)==56,"CLAP param ABI");
_Static_assert(sizeof(process_t)==64,"CLAP process ABI");
_Static_assert(sizeof(param_info_t)==1320,"CLAP param info ABI");
