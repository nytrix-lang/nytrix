/*
 * Independent minimal VST3 C-ABI effect + genuine X11 editor for host testing.
 * No Steinberg SDK or proprietary code. The child window responds to X input,
 * and sends a normalized edit through the host's component handler.
 */
#include <X11/Xlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <assert.h>
#include <stdio.h>
typedef struct Object Object;
typedef struct State State;
struct Object { void **vt; State *state; };
struct State { Object component,processor,controller,view,timer; _Atomic unsigned refs; _Atomic double gain; double controller_gain; void *handler,*frame,*loop; Display *dpy; Window child; int ticks; uint32_t editor_state; };
static const unsigned char cid[16]={0x2a,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff};
static const unsigned char iid_component[16]={0xe8,0x31,0xff,0x31,0xf2,0xd5,0x43,0x01,0x92,0x8e,0xbb,0xee,0x25,0x69,0x78,0x02};
static const unsigned char iid_processor[16]={0x42,0x04,0x3f,0x99,0xb7,0xda,0x45,0x3c,0xa5,0x69,0xe7,0x9d,0x9a,0xae,0xc3,0x3d};
static const unsigned char iid_controller[16]={0xdc,0xd7,0xbb,0xe3,0x77,0x42,0x44,0x8d,0xa8,0x74,0xaa,0xcc,0x97,0x9c,0x75,0x9e};
static const unsigned char iid_loop[16]={0x18,0xc3,0x53,0x66,0x97,0x76,0x4f,0x1a,0x9c,0x5b,0x83,0x85,0x7a,0x87,0x13,0x89};
static const unsigned char iid_unknown[16]={0,0,0,0,0,0,0,0,0xc0,0,0,0,0,0,0,0x46};
#define M(o,i,T) ((T)(*(void***)(o))[i])
static void put32(void *p,size_t off,uint32_t v){memcpy((char*)p+off,&v,4);}
static void put64(void *p,size_t off,double v){memcpy((char*)p+off,&v,8);}
static void *component_vt[14],*processor_vt[12],*controller_vt[18],*view_vt[13],*timer_vt[4];
static uint32_t ref(Object *o){return ++o->state->refs;}
static uint32_t unref(Object *o){State *s=o->state; unsigned r=--s->refs; if(!r)free(s); return r;}
static int32_t query(Object *o,const void *iid,void **out){State *s=o->state; *out=NULL;
 if(!memcmp(iid,iid_component,16)||!memcmp(iid,iid_unknown,16))*out=&s->component;
 else if(!memcmp(iid,iid_processor,16))*out=&s->processor;
 else if(!memcmp(iid,iid_controller,16))*out=&s->controller;
 if(*out){ref(o);return 0;}return -1;}
static int32_t ok(Object *o){(void)o;return 0;}
static int32_t init(Object *o,void *host){(void)o;return host?0:2;}
static int32_t bus_count(Object *o,int32_t media,int32_t dir){(void)o;return media==0&&(dir==0||dir==1);}
static int32_t bus_info(Object *o,int32_t media,int32_t dir,int32_t idx,void *p){(void)o;if(media||dir<0||dir>1||idx)return 2;memset(p,0,276);put32(p,0,media);put32(p,4,dir);put32(p,8,2);put32(p,272,1);return 0;}
static int32_t bus_active(Object *o,int32_t media,int32_t dir,int32_t idx,bool active){(void)o;(void)active;return media||dir<0||dir>1||idx?2:0;}
static int32_t active(Object *o,bool b){(void)o;(void)b;return 0;}
static int32_t arrange(Object *o,const uint64_t *in,int32_t ni,const uint64_t *out,int32_t no){(void)o;return ni==1&&no==1&&*in==3&&*out==3?0:2;}
static int32_t sample_size(Object *o,int32_t size){(void)o;return size==0?0:2;}
static int32_t setup(Object *o,const void *p){(void)o;double rate;memcpy(&rate,(const char*)p+16,8);return rate==48000?0:2;}
typedef struct {int32_t channels; uint64_t silence; float **audio;} Bus;
typedef struct {int32_t mode,size,frames,ni,no; Bus *in,*out;void *params,*params_out,*events,*events_out,*context;} Process;
static int32_t process(Object *o,Process *p){State *s=o->state;
 if(p->ni!=1||p->no!=1||p->frames<1||p->frames>512||p->in->channels!=2||p->out->channels!=2)return 2;
 if(p->params){int n=M(p->params,3,int(*)(void*))(p->params);for(int i=0;i<n;i++){void *q=M(p->params,4,void*(*)(void*,int))(p->params,i); if(q&&M(q,3,unsigned(*)(void*))(q)==91){int k=M(q,4,int(*)(void*))(q);for(int j=0;j<k;j++){int32_t off;double v;if(!M(q,5,int(*)(void*,int,int32_t*,double*))(q,j,&off,&v)){s->gain=v;fprintf(stderr,"VST3 param value %.17g offset %d\n",v,off);}}}}}
 double v=s->gain;for(int c=0;c<2;c++)for(int i=0;i<p->frames;i++)p->out->audio[c][i]=(float)(p->in->audio[c][i]*v);return 0;}
/*
 * Exercise real IBStream vtable, seek/tell and embedded zero bytes.
 */
static const unsigned char iid_stream[16]={0xc3,0xbf,0x6e,0xa2,0x30,0x99,0x47,0x52,0x9b,0x6b,0xf9,0x90,0x1e,0xe3,0x3e,0x9b};
static int stream_write(void *st,const void *p,int n){int32_t done=-1;return M(st,4,int(*)(void*,const void*,int32_t,int32_t*))(st,p,n,&done)==0&&done==n;}
static int stream_read(void *st,void *p,int n){int32_t done=-1;return M(st,3,int(*)(void*,void*,int32_t,int32_t*))(st,p,n,&done)==0&&done==n;}
static int stream_seek(void *st,int64_t p,int mode,int64_t want){int64_t got=-1,at=-1;return M(st,5,int(*)(void*,int64_t,int32_t,int64_t*))(st,p,mode,&got)==0&&got==want&&M(st,6,int(*)(void*,int64_t*))(st,&at)==0&&at==want;}
static int32_t component_get_state(Object *o,void *st){
 void *q=NULL; unsigned char magic[4]={'M',0,'7',1}; double gain=o->state->gain;
 if(M(st,0,int(*)(void*,const void*,void**))(st,iid_stream,&q)||q!=st)return 2;
 M(q,2,unsigned(*)(void*))(q);
 if(!stream_write(st,magic,4)||!stream_seek(st,12,0,12)||!stream_write(st,&gain,8)||!stream_seek(st,4,0,4)||!stream_write(st,"ABCD",4)||!stream_seek(st,0,2,20))return 2;
 fprintf(stderr,"VST3-COMPONENT-SAVED %.17g\n",gain);return 0;
}
static int32_t component_set_state(Object *o,void *st){
 unsigned char magic[12];double gain;const unsigned char expected[12]={'M',0,'7',1,'A','B','C','D',0,0,0,0};
 if(!stream_read(st,magic,12)||memcmp(magic,expected,12)||!stream_read(st,&gain,8)||!(gain>=0.&&gain<=1.))return 2;
 if(!stream_seek(st,-8,2,12)||!stream_read(st,&gain,8))return 2;
 o->state->gain=gain;fprintf(stderr,"VST3-COMPONENT-RESTORED %.17g\n",gain);return 0;
}
static int32_t controller_component_state(Object *o,void *st){
 unsigned char m[4]; double gain;if(!stream_read(st,m,4)||m[0]!='M'||m[1]!=0||!stream_seek(st,12,0,12)||!stream_read(st,&gain,8))return 2; o->state->controller_gain=gain;
 fprintf(stderr,"VST3-CONTROLLER-COMPONENT-STATE\n");return 0;
}
static int32_t controller_get_state(Object *o,void *st){
 uint32_t v=o->state->editor_state;
 fprintf(stderr,"VST3-CONTROLLER-SAVED %u\n",v);return stream_write(st,&v,4)?0:2;
}
static int32_t controller_set_state(Object *o,void *st){
 uint32_t v=0;if(!stream_read(st,&v,4)||v!=0x27182818)return 2;
 o->state->editor_state=v;fprintf(stderr,"VST3-CONTROLLER-RESTORED %u\n",v);return 0;
}
static int32_t parameter_count(Object *o){(void)o;return 1;}
static int32_t parameter_info(Object *o,int32_t idx,void *p){(void)o;if(idx)return 2;memset(p,0,792);put32(p,0,91);uint16_t name[]={71,97,105,110,0};memcpy((char*)p+4,name,sizeof(name));put64(p,776,1.0);put32(p,788,1);return 0;}
static int32_t handler(Object *o,void *h){o->state->handler=h;return 0;}
static double get_param(Object *o,uint32_t id){return id==91?o->state->controller_gain:0.;}
static int32_t set_param(Object *o,uint32_t id,double value){if(id!=91)return 2; o->state->controller_gain=value;return 0;}
static int32_t view_support(Object *o,const char *type){(void)o;return strcmp(type,"X11EmbedWindowID")?2:0;}
static int32_t view_size(Object *o,int32_t *r){(void)o;r[0]=r[1]=0;r[2]=180;r[3]=90;return 0;}
static int32_t view_resize(Object *o,int32_t *r){State *s=o->state;if(s->child)XResizeWindow(s->dpy,s->child,(unsigned)(r[2]-r[0]),(unsigned)(r[3]-r[1]));return 0;}
static int32_t frame(Object *o,void *f){o->state->frame=f;return 0;}
static void timer(Object *o){State *s=o->state; s->ticks++;while(s->dpy&&XPending(s->dpy)){XEvent e;XNextEvent(s->dpy,&e);if(e.type==ButtonPress&&s->handler){void *h=s->handler;M(h,3,int(*)(void*,uint32_t))(h,91);int rc=M(h,4,int(*)(void*,uint32_t,double))(h,91,0.0);M(h,5,int(*)(void*,uint32_t))(h,91);if(!rc){s->controller_gain=0.;s->editor_state=0x27182818;fprintf(stderr,"VST3-EDITOR-NATIVE-CLICK-OK\n");fflush(stderr);}}}}
static int32_t attached(Object *o,void *parent,const char *type){State *s=o->state;if(view_support(o,type)||!s->frame)return 2;s->dpy=XOpenDisplay(NULL);if(!s->dpy)return 2;s->child=XCreateSimpleWindow(s->dpy,(Window)(uintptr_t)parent,0,0,180,90,0,0,0x40a0f0);XStoreName(s->dpy,s->child,"Native gain button");XSelectInput(s->dpy,s->child,ButtonPressMask);XMapWindow(s->dpy,s->child);XSync(s->dpy,False);
 if(M(s->frame,0,int(*)(void*,const void*,void**))(s->frame,iid_loop,&s->loop))return 2;
 if(M(s->loop,5,int(*)(void*,void*,uint64_t))(s->loop,&s->timer,10))return 2;
 fprintf(stderr,"VST3-X11-ATTACHED\n");fflush(stderr);return 0;}
static int32_t removed(Object *o){State *s=o->state;if(s->loop){M(s->loop,6,int(*)(void*,void*))(s->loop,&s->timer);s->loop=NULL;}if(s->dpy){XDestroyWindow(s->dpy,s->child);XCloseDisplay(s->dpy);s->dpy=NULL;s->child=0;}fprintf(stderr,"VST3-X11-DETACHED ticks=%d\n",s->ticks);return 0;}
static Object *create_view(Object *o,const char *name){if(strcmp(name,"editor"))return NULL;ref(o);return &o->state->view;}
static void **vts_init(void){
 void *c[]={query,ref,unref,init,ok,NULL,NULL,bus_count,bus_info,NULL,bus_active,active,component_set_state,component_get_state};memcpy(component_vt,c,sizeof(c));
 void *p[]={query,ref,unref,arrange,NULL,sample_size,ok,setup,active,process};memcpy(processor_vt,p,sizeof(p));
 void *k[]={query,ref,unref,init,ok,controller_component_state,controller_set_state,controller_get_state,parameter_count,parameter_info,NULL,NULL,NULL,NULL,get_param,set_param,handler,create_view};memcpy(controller_vt,k,sizeof(k));
 void *v[]={query,ref,unref,view_support,attached,removed,NULL,NULL,NULL,view_size,view_resize,active,frame};memcpy(view_vt,v,sizeof(v));
 void *t[]={query,ref,unref,timer};memcpy(timer_vt,t,sizeof(t));return component_vt;}
static int32_t factory_create(void *f,const unsigned char *class_id,const unsigned char *iid,void **out){(void)f;*out=NULL;if(memcmp(class_id,cid,16)||memcmp(iid,iid_component,16))return 2;State *s=calloc(1,sizeof(*s));if(!s)return 3;atomic_init(&s->refs,1);atomic_init(&s->gain,1.0);s->controller_gain=1.0;s->component=(Object){vts_init(),s};s->processor=(Object){processor_vt,s};s->controller=(Object){controller_vt,s};s->view=(Object){view_vt,s};s->timer=(Object){timer_vt,s};*out=&s->component;return 0;}
static uint32_t fac_ref(void *f){(void)f;return 1;}
static void *factory_vt[]={NULL,fac_ref,fac_ref,NULL,NULL,NULL,factory_create};static void **factory=factory_vt;
__attribute__((visibility("default"))) bool ModuleEntry(void *h){return h!=NULL;}
__attribute__((visibility("default"))) bool ModuleExit(void){return true;}
__attribute__((visibility("default"))) void *GetPluginFactory(void){return &factory;}
