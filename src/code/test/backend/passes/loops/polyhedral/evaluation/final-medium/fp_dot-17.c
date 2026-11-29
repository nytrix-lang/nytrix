/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[289],b[289],c[289];for(long i=0;i<17;i++)for(long j=0;j<17;j++){a[i*17+j]=(i+j+seed)&15;b[i*17+j]=(i*3+j)&7;c[i*17+j]=0;}for(long i=0;i<17;i++)for(long j=0;j<17;j++)for(long k=0;k<17;k++)c[i*17+j]+=a[i*17+k]*b[j*17+k];long sum=0;for(long i=0;i<17;i++)for(long j=0;j<17;j++)sum+=(long)c[i*17+j]*(i+j+1);return sum;}
