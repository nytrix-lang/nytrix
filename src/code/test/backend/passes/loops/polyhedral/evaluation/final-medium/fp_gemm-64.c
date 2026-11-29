/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[4096],b[4096],c[4096];for(long i=0;i<64;i++)for(long j=0;j<64;j++){a[i*64+j]=(i+j+seed)&15;b[i*64+j]=(i*3+j)&7;c[i*64+j]=0;}for(long i=0;i<64;i++)for(long j=0;j<64;j++)for(long k=0;k<64;k++)c[i*64+j]+=a[i*64+k]*b[k*64+j];long sum=0;for(long i=0;i<64;i++)for(long j=0;j<64;j++)sum+=(long)c[i*64+j]*(i+j+1);return sum;}
