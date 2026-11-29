/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[3969],b[3969],c[3969];for(long i=0;i<63;i++)for(long j=0;j<63;j++){a[i*63+j]=(i+j+seed)&15;b[i*63+j]=(i*3+j)&7;c[i*63+j]=0;}for(long i=0;i<63;i++)for(long j=0;j<63;j++)for(long k=0;k<63;k++)c[i*63+j]+=a[i*63+k]*b[j*63+k];long sum=0;for(long i=0;i<63;i++)for(long j=0;j<63;j++)sum+=(long)c[i*63+j]*(i+j+1);return sum;}
