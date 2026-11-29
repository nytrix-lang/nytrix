/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[323],b[627],c[561];for(long x=0;x<323;x++)a[x]=(x+seed)&15;for(long x=0;x<627;x++)b[x]=(x*3)&7;for(long x=0;x<561;x++)c[x]=1;for(long i=0;i<17;i++)for(long j=0;j<33;j++)for(long t=0;t<19;t++)c[i*33+j]+=a[i*19+t]*b[j*19+t];long sum=0;for(long i=0;i<17;i++)for(long j=0;j<33;j++)sum+=(long)c[i*33+j]*(i+j+1);return sum;}
