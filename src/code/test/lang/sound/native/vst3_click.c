/*
 * Send a real XTest button press to the independent plug-in's child window.
 */
#include <X11/Xlib.h>
#include <X11/extensions/XTest.h>
#include <string.h>
#include <stdio.h>
static Window find(Display *d,Window w){char *n=NULL; if(XFetchName(d,w,&n)&&n){int yes=!strcmp(n,"Native gain button");XFree(n);if(yes)return w;}Window root,parent,*children=NULL;unsigned count=0;if(!XQueryTree(d,w,&root,&parent,&children,&count))return 0;Window found=0;for(unsigned i=0;i<count&&!found;i++)found=find(d,children[i]);if(children)XFree(children);return found;}
int main(void){Display *d=XOpenDisplay(NULL);if(!d)return 1;Window w=find(d,DefaultRootWindow(d));if(!w)return 2;int x,y;Window child;if(!XTranslateCoordinates(d,w,DefaultRootWindow(d),40,30,&x,&y,&child))return 3;XTestFakeMotionEvent(d,-1,x,y,0);XTestFakeButtonEvent(d,1,True,0);XTestFakeButtonEvent(d,1,False,0);XSync(d,False);XCloseDisplay(d);puts("XTEST-CLICK-SENT");return 0;}
