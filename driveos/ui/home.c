#include <linux/fb.h>
#include <linux/input.h>
#include <linux/kd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <poll.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#define W 800
#define H 480
static unsigned char art[W*H*3],*fb;
static struct fb_var_screeninfo v;
static struct fb_fix_screeninfo f;
static int cx=400,cy=240,focus=0,pointer=0;
static int clamp(int n,int hi){return n<0?0:n>=hi?hi-1:n;}
static unsigned channel(unsigned val,struct fb_bitfield c){return c.length?((val*((1u<<c.length)-1)+127)/255)<<c.offset:0;}
static int card(int x,int y){if(x<32||x>=768||y<122||y>=400||(x>=391&&x<409)||(y>=251&&y<268))return -1;return (y>=268)*2+(x>=409);}
static void draw(void){
 int b=v.bits_per_pixel/8;
 for(unsigned y=0;y<v.yres;y++){
  int sy=(long)y*H/v.yres;
  unsigned char *out=fb+(y+v.yoffset)*f.line_length+v.xoffset*b;
  for(unsigned x=0;x<v.xres;x++,out+=b){
   int sx=(long)x*W/v.xres, i=(sy*W+sx)*3;
   int left=focus%2?409:32,top=focus/2?268:122;
   int edge=sx>=left&&sx<left+359&&sy>=top&&sy<top+129&&(sx<left+3||sx>=left+356||sy<top+3||sy>=top+126);
   int cursor=pointer&&sx>=cx&&sx<cx+12&&sy>=cy&&sy<cy+15&&sx-cx<=(sy-cy)/2;
   unsigned pixel;
   if(cursor)pixel=channel(255,v.red)|channel(255,v.green)|channel(255,v.blue);
   else if(edge)pixel=channel(67,v.red)|channel(221,v.green)|channel(191,v.blue);
   else pixel=channel(art[i],v.red)|channel(art[i+1],v.green)|channel(art[i+2],v.blue);
   memcpy(out,&pixel,b);
  }
 }
}
static int scaled(int fd,int axis,int raw,int span){
 struct input_absinfo a;
 if(ioctl(fd,EVIOCGABS(axis),&a)||a.maximum<=a.minimum)return 0;
 return clamp((long long)(raw-a.minimum)*span/(a.maximum-a.minimum),span);
}
int main(void){
 int fd=open("/dev/fb0",O_RDWR); if(fd<0||ioctl(fd,FBIOGET_VSCREENINFO,&v)||ioctl(fd,FBIOGET_FSCREENINFO,&f))return 20;
 if((v.bits_per_pixel!=16&&v.bits_per_pixel!=24&&v.bits_per_pixel!=32)||((uint64_t)v.yoffset+v.yres)*f.line_length>f.smem_len)return 20;
 fb=mmap(0,f.smem_len,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);if(fb==MAP_FAILED)return 20;
 FILE *im=fopen("/etc/home.rgb","rb");if(!im||fread(art,1,sizeof art,im)!=sizeof art)return 20;fclose(im);
 struct termios old,raw;if(tcgetattr(0,&old))return 20;raw=old;cfmakeraw(&raw);tcsetattr(0,TCSANOW,&raw);
 ioctl(0,KDSETMODE,KD_GRAPHICS);
 struct pollfd p[65]={{.fd=0,.events=POLLIN}};int n=1,choice=0;
 for(int i=0;i<64;i++){char path[64];snprintf(path,sizeof path,"/dev/input/event%d",i);int e=open(path,O_RDONLY|O_NONBLOCK);if(e>=0)p[n++]=(struct pollfd){.fd=e,.events=POLLIN};}
 draw();FILE *log=fopen("/dev/ttyS0","w");if(log){fputs("DRIVEOS_GUI_READY\n",log);fclose(log);}
 while(!choice && poll(p,n,-1)>0){
  int changed=0,click=0;
  if(p[0].revents&POLLIN){char c;if(read(0,&c,1)==1&&c>='1'&&c<='4')choice=c-'0';}
  for(int i=1;i<n;i++)if(p[i].revents&POLLIN){
   struct input_event e;
   while(read(p[i].fd,&e,sizeof e)==sizeof e){
    if(e.type==EV_REL&&(e.code==REL_X||e.code==REL_Y)){if(e.code==REL_X)cx=clamp(cx+e.value,W);else cy=clamp(cy+e.value,H);pointer=changed=1;}
    if(e.type==EV_ABS){if(e.code==ABS_X||e.code==ABS_MT_POSITION_X)cx=scaled(p[i].fd,e.code,e.value,W);else if(e.code==ABS_Y||e.code==ABS_MT_POSITION_Y)cy=scaled(p[i].fd,e.code,e.value,H);else continue;pointer=changed=1;}
    if(e.type==EV_KEY&&e.value==1){
     if(e.code==BTN_LEFT||e.code==BTN_TOUCH)click=1;
     if(e.code==KEY_ENTER)choice=focus+1;
     if(e.code==KEY_LEFT||e.code==KEY_RIGHT){focus^=1;changed=1;}
     if(e.code==KEY_UP||e.code==KEY_DOWN){focus^=2;changed=1;}
    }
   }
  }
  if(click&&card(cx,cy)>=0)choice=card(cx,cy)+1;
  if(changed&&!choice)draw();
 }
 ioctl(0,KDSETMODE,KD_TEXT);tcsetattr(0,TCSAFLUSH,&old);return choice?choice:20;
}
