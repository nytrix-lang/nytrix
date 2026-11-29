/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[9312],b[9215],c[9120];for(long x=0;x<9312;x++)a[x]=(x+seed)&15;for(long x=0;x<9215;x++)b[x]=(x*3)&7;for(long x=0;x<9120;x++)c[x]=1;for(long i=0;i<96;i++)for(long j=0;j<95;j++)for(long t=0;t<97;t++)c[i*95+j]+=a[i*97+t]*b[j*97+t];long sum=0;for(long i=0;i<96;i++)for(long j=0;j<95;j++)sum+=(long)c[i*95+j]*(i+j+1);return sum;}
