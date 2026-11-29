/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[24448],b[12224],c[8192];for(long x=0;x<24448;x++)a[x]=(x+seed)&15;for(long x=0;x<12224;x++)b[x]=(x*3)&7;for(long x=0;x<8192;x++)c[x]=1;for(long i=0;i<128;i++)for(long j=0;j<64;j++)for(long t=0;t<191;t++)c[i*64+j]+=a[i*191+t]*b[j*191+t];long sum=0;for(long i=0;i<128;i++)for(long j=0;j<64;j++)sum+=(long)c[i*64+j]*(i+j+1);return sum;}
