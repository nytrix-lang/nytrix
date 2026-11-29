/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[4160],b[2080],c[2048];for(long x=0;x<4160;x++)a[x]=(x+seed)&15;for(long x=0;x<2080;x++)b[x]=(x*3)&7;for(long x=0;x<2048;x++)c[x]=1;for(long i=0;i<64;i++)for(long j=0;j<32;j++)for(long t=0;t<65;t++)c[i*32+j]+=a[i*65+t]*b[j*65+t];long sum=0;for(long i=0;i<64;i++)for(long j=0;j<32;j++)sum+=(long)c[i*32+j]*(i+j+1);return sum;}
