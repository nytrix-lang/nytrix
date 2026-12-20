/*
 * Independent 64-bit VST3 C-ABI audio fixture. No SDK or GUI dependency.
 * Tests class IDs, the host query, lifecycle and the parameter queue.
 */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#define EXPORT __declspec(dllexport)
#define UID(a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p) {d,c,b,a,f,e,h,g,i,j,k,l,m,n,o,p}
#define NO_INTERFACE ((int32_t)0x80004002u)
#else
#define EXPORT __attribute__((visibility("default")))
#define UID(a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p) {a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p}
#define NO_INTERFACE (-1)
#endif
static const uint8_t cid[16]=UID(0x2a,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff);
static const uint8_t component_id[16]=UID(0xe8,0x31,0xff,0x31,0xf2,0xd5,0x43,0x01,0x92,0x8e,0xbb,0xee,0x25,0x69,0x78,0x02);
static const uint8_t processor_id[16]=UID(0x42,0x04,0x3f,0x99,0xb7,0xda,0x45,0x3c,0xa5,0x69,0xe7,0x9d,0x9a,0xae,0xc3,0x3d);
static const uint8_t host_id[16]=UID(0x58,0xe5,0x95,0xcc,0xdb,0x2d,0x49,0x69,0x8b,0x6a,0xaf,0x8c,0x36,0xa6,0x64,0xe5);
typedef struct State State;
typedef struct { void **vt; State *state; } Object;
struct State { Object component,processor; int stage; unsigned refs; double gain; };
typedef struct { int32_t channels; uint64_t silence; float **audio; } Bus;
typedef struct { int32_t mode,size,frames,ni,no; Bus *in,*out; void *params,*params_out,*events,*events_out,*context; } Process;
#define M(o,i,T) ((T)(*(void***)(o))[i])
static void put32(void *p,size_t off,uint32_t v){memcpy((char*)p+off,&v,4);}
static unsigned module_depth,live_objects;
static uint32_t ref(Object *o){return ++o->state->refs;}
static uint32_t release(Object *o){State *s=o->state;unsigned n=--s->refs;if(!n){assert(!s->stage);--live_objects;free(s);}return n;}
static int32_t query(Object *o,const void *iid,void **out){*out=NULL;if(!memcmp(iid,processor_id,16))*out=&o->state->processor;else if(!memcmp(iid,component_id,16))*out=&o->state->component;if(!*out)return NO_INTERFACE;ref(o);return 0;}
static int32_t init(Object *o,void *host){void *h=NULL;uint16_t name[128]={0};assert(o->state->stage==0);assert(host&&M(host,0,int32_t(*)(void*,const void*,void**))(host,host_id,&h)==0&&h);assert(M(h,3,int32_t(*)(void*,uint16_t*))(h,name)==0&&name[0]=='N');M(h,2,uint32_t(*)(void*))(h);o->state->stage=1;return 0;}
static int32_t terminate(Object *o){assert(o->state->stage==1);o->state->stage=0;return 0;}
static int32_t bus_count(Object *o,int32_t media,int32_t dir){(void)o;return media==0&&(dir==0||dir==1);}
static int32_t bus_info(Object *o,int32_t media,int32_t dir,int32_t idx,void *p){(void)o;if(media||dir<0||dir>1||idx)return 2;memset(p,0,276);put32(p,4,dir);put32(p,8,2);put32(p,272,1);return 0;}
static int32_t bus_active(Object *o,int32_t media,int32_t dir,int32_t idx,bool active){(void)o;return media||dir<0||dir>1||idx||!active?2:0;}
static int32_t active(Object *o,bool b){assert(o->state->stage==(b?1:2));o->state->stage=b?2:1;return 0;}
static int32_t arrange(Object *o,const uint64_t *in,int32_t ni,const uint64_t *out,int32_t no){(void)o;return ni==1&&no==1&&*in==3&&*out==3?0:2;}
static int32_t sample_size(Object *o,int32_t size){(void)o;return size==0?0:2;}
static uint32_t latency(Object *o){(void)o;return 73;}
static int32_t setup(Object *o,const void *p){(void)o;double rate;uint32_t frames;memcpy(&frames,(const char*)p+8,4);memcpy(&rate,(const char*)p+16,8);return rate==48000&&frames==512?0:2;}
static int32_t running(Object *o,bool b){assert(o->state->stage==(b?2:3));o->state->stage=b?3:2;return 0;}
static int32_t process(Object *o,Process *p){State *s=o->state;assert(s->stage==3);if(p->ni!=1||p->no!=1||p->frames<1||p->frames>512||p->in->channels!=2||p->out->channels!=2)return 2;
 if(p->params){assert(M(p->params,3,int32_t(*)(void*))(p->params)==1);void *q=M(p->params,4,void*(*)(void*,int32_t))(p->params,0);assert(q&&M(q,3,uint32_t(*)(void*))(q)==91&&M(q,4,int32_t(*)(void*))(q)==1);int32_t offset=-1;double value=-1;assert(M(q,5,int32_t(*)(void*,int32_t,int32_t*,double*))(q,0,&offset,&value)==0&&offset==0&&value>=0&&value<=1);s->gain=value;}
 for(int c=0;c<2;c++)for(int i=0;i<p->frames;i++)p->out->audio[c][i]=(float)(p->in->audio[c][i]*s->gain);return 0;}
static void *component_vt[]={query,ref,release,init,terminate,NULL,NULL,bus_count,bus_info,NULL,bus_active,active};
static void *processor_vt[]={query,ref,release,arrange,NULL,sample_size,latency,setup,running,process};
static int32_t factory_create(void *f,const uint8_t *id,const uint8_t *iid,void **out){(void)f;*out=NULL;if(memcmp(id,cid,16)||memcmp(iid,component_id,16))return NO_INTERFACE;State *s=calloc(1,sizeof(*s));if(!s)return 2;s->refs=1;s->gain=0.5;s->component=(Object){component_vt,s};s->processor=(Object){processor_vt,s};++live_objects;*out=&s->component;return 0;}
static uint32_t fac_ref(void *f){(void)f;return 1;}
static int32_t fac_count(void *f){(void)f;return 1;}
static int32_t fac_info(void *f,int32_t i,void *out){(void)f;if(i!=0)return 2;memset(out,0,116);memcpy(out,cid,16);put32(out,16,1);memcpy((char*)out+20,"Audio Module Class",19);memcpy((char*)out+52,"Portable VST3 gain",22);return 0;}
static void *factory_vt[]={NULL,fac_ref,fac_ref,NULL,fac_count,fac_info,factory_create};
static void **factory=factory_vt;
static bool enter(void){++module_depth;return true;}
static bool leave(void){assert(module_depth&&!live_objects);--module_depth;return true;}
#if defined(_WIN32)
EXPORT bool InitDll(void){return enter();}
EXPORT bool ExitDll(void){return leave();}
#elif defined(__APPLE__)
EXPORT bool bundleEntry(void *bundle){return bundle&&enter();}
EXPORT bool bundleExit(void){return leave();}
#else
EXPORT bool ModuleEntry(void *handle){return handle&&enter();}
EXPORT bool ModuleExit(void){return leave();}
#endif
EXPORT void *GetPluginFactory(void){assert(module_depth);return &factory;}
