/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[1961],b[1813],c[2597];for(long x=0;x<1961;x++)a[x]=(x+seed)&15;for(long x=0;x<1813;x++)b[x]=(x*3)&7;for(long x=0;x<2597;x++)c[x]=1;for(long i=0;i<53;i++)for(long j=0;j<49;j++)for(long t=0;t<37;t++)c[i*49+j]+=a[i*37+t]*b[j*37+t];long sum=0;for(long i=0;i<53;i++)for(long j=0;j<49;j++)sum+=(long)c[i*49+j]*(i+j+1);return sum;}
