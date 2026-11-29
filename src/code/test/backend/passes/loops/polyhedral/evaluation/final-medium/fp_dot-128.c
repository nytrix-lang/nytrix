/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[16384],b[16384],c[16384];for(long i=0;i<128;i++)for(long j=0;j<128;j++){a[i*128+j]=(i+j+seed)&15;b[i*128+j]=(i*3+j)&7;c[i*128+j]=0;}for(long i=0;i<128;i++)for(long j=0;j<128;j++)for(long k=0;k<128;k++)c[i*128+j]+=a[i*128+k]*b[j*128+k];long sum=0;for(long i=0;i<128;i++)for(long j=0;j<128;j++)sum+=(long)c[i*128+j]*(i+j+1);return sum;}
