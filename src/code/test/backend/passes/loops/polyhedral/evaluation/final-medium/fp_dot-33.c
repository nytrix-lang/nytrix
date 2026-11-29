/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[1089],b[1089],c[1089];for(long i=0;i<33;i++)for(long j=0;j<33;j++){a[i*33+j]=(i+j+seed)&15;b[i*33+j]=(i*3+j)&7;c[i*33+j]=0;}for(long i=0;i<33;i++)for(long j=0;j<33;j++)for(long k=0;k<33;k++)c[i*33+j]+=a[i*33+k]*b[j*33+k];long sum=0;for(long i=0;i<33;i++)for(long j=0;j<33;j++)sum+=(long)c[i*33+j]*(i+j+1);return sum;}
