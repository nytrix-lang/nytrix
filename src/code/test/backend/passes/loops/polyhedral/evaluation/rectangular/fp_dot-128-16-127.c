/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[16256],b[2032],c[2048];for(long x=0;x<16256;x++)a[x]=(x+seed)&15;for(long x=0;x<2032;x++)b[x]=(x*3)&7;for(long x=0;x<2048;x++)c[x]=1;for(long i=0;i<128;i++)for(long j=0;j<16;j++)for(long t=0;t<127;t++)c[i*16+j]+=a[i*127+t]*b[j*127+t];long sum=0;for(long i=0;i<128;i++)for(long j=0;j<16;j++)sum+=(long)c[i*16+j]*(i+j+1);return sum;}
