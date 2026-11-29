/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[24448],b[16256],c[24257];for(long x=0;x<24448;x++)a[x]=(x+seed)&15;for(long x=0;x<16256;x++)b[x]=(x*3)&7;for(long x=0;x<24257;x++)c[x]=1;for(long i=0;i<191;i++)for(long j=0;j<127;j++)for(long t=0;t<128;t++)c[i*127+j]+=a[i*128+t]*b[j*128+t];long sum=0;for(long i=0;i<191;i++)for(long j=0;j<127;j++)sum+=(long)c[i*127+j]*(i+j+1);return sum;}
