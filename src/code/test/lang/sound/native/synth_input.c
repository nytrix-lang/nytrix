/*
 * XTest user actions against an isolated native app window.
 */
#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static Window find(Display *d,Window w){char *n=NULL; if(XFetchName(d,w,&n)&&n){const char *target=getenv("NY_WINDOW_NAME");int yes=!strcmp(n,target?target:"Nytrix Lush Synth");XFree(n);if(yes)return w;}Window root,parent,*children=NULL;unsigned count=0;if(!XQueryTree(d,w,&root,&parent,&children,&count))return 0;Window found=0;for(unsigned i=0;i<count&&!found;i++)found=find(d,children[i]);if(children)XFree(children);return found;}
int main(int argc,char **argv){if(argc<2)return 1;Display *d=XOpenDisplay(NULL);if(!d)return 1;Window w=find(d,DefaultRootWindow(d));if(!w)return 2;XSetInputFocus(d,w,RevertToParent,CurrentTime);if(!strcmp(argv[1],"close")){XEvent e={0};e.xclient.type=ClientMessage;e.xclient.window=w;e.xclient.message_type=XInternAtom(d,"WM_PROTOCOLS",False);e.xclient.format=32;e.xclient.data.l[0]=(long)XInternAtom(d,"WM_DELETE_WINDOW",False);e.xclient.data.l[1]=CurrentTime;XSendEvent(d,w,False,NoEventMask,&e);}else if(!strcmp(argv[1],"key")&&argc>=3){KeyCode k=XKeysymToKeycode(d,XStringToKeysym(argv[2]));if(!k)return 3;XTestFakeKeyEvent(d,k,True,0);XSync(d,False);usleep(argc>3?1000*atoi(argv[3]):150000);XTestFakeKeyEvent(d,k,False,0);}else if(!strcmp(argv[1],"click")&&argc==4){int x,y;Window child;if(!XTranslateCoordinates(d,w,DefaultRootWindow(d),atoi(argv[2]),atoi(argv[3]),&x,&y,&child))return 3;XTestFakeMotionEvent(d,-1,x,y,0);XTestFakeButtonEvent(d,1,True,0);XSync(d,False);usleep(150000);XTestFakeButtonEvent(d,1,False,0);}else return 3;XSync(d,False);XCloseDisplay(d);return 0;}
