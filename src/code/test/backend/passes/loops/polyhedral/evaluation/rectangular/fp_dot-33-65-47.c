/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[1551],b[3055],c[2145];for(long x=0;x<1551;x++)a[x]=(x+seed)&15;for(long x=0;x<3055;x++)b[x]=(x*3)&7;for(long x=0;x<2145;x++)c[x]=1;for(long i=0;i<33;i++)for(long j=0;j<65;j++)for(long t=0;t<47;t++)c[i*65+j]+=a[i*47+t]*b[j*47+t];long sum=0;for(long i=0;i<33;i++)for(long j=0;j<65;j++)sum+=(long)c[i*65+j]*(i+j+1);return sum;}
